package cc.ninevibe.android.browser

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.ChevronLeft
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Lan
import androidx.compose.material.icons.filled.PanTool
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsLoader
import cc.ninevibe.android.design.ToolsLoaderSize
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.monospaced
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.design.toolsBox
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.MenuItem
import cc.ninevibe.android.ui.MenuSection
import cc.ninevibe.android.ui.MenuSpec
import cc.ninevibe.android.ui.VibeMenuSheet
import cc.ninevibe.transport.PortPageModel
import kotlinx.coroutines.launch

// The system colours `.green`, `.red` and `.orange`, in the look the app is in.
private val Green: Color @Composable get() = VibeSystemColors.green.of(Hub.colors.isLight)
private val Red: Color @Composable get() = VibeSystemColors.red.of(Hub.colors.isLight)
private val Orange: Color @Composable get() = VibeSystemColors.orange.of(Hub.colors.isLight)

/** Subscribes the composable that calls it to every change of the model (the models are single-threaded, not observable state). */
@Composable
private fun PortPageModel.observed(): PortPageModel {
    var revision by remember(this) { mutableIntStateOf(0) }
    DisposableEffect(this) { onChange = { revision++ }; onDispose { onChange = null } }
    @Suppress("UNUSED_EXPRESSION") revision
    return this
}

/**
 * A forwarded HTTP preview page of the computer (`127.0.0.1:<port>`): the iPhone's `PortPageView` in a canvas block. A top bar
 * with the port picker, the path bar and back, forward and reload; the page itself in a locked-down web view whose requests all
 * ride the encrypted connection ([PortWebView]); and, with no page open, the setup page with the allow-list, the dev servers the
 * computer found and the common ports. [onChange] saves the open port and path into the block.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PortPage(session: ComputerSession, port: Int?, path: String?, onChange: (port: Int?, path: String?) -> Unit) {
    val c = Hub.colors
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val latest by rememberUpdatedState(onChange)
    val model = remember(session) { PortPageModel(session.ports, port, path) { p, q -> latest(p, q) } }.observed()
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    var canGoBack by remember { mutableStateOf(false) }
    var canGoForward by remember { mutableStateOf(false) }
    var pageLoading by remember { mutableStateOf(false) }
    var navAction by remember { mutableStateOf<NavAction?>(null) }
    val computerName = session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) }

    LaunchedEffect(model) { model.refreshPorts() }
    LaunchedEffect(model.showsPage) { if (!model.showsPage) { canGoBack = false; canGoForward = false; pageLoading = false } }

    val listeningTint = Green
    fun openPicker() {
        val sections = ArrayList<MenuSection>()
        if (model.allowedStatuses.isNotEmpty()) sections += MenuSection(
            "allowed",
            model.allowedStatuses.map { item ->
                MenuItem("port-allowed-${item.port}", ":${item.port} " + if (item.listening) "●" else "○", icon = Icons.Default.Lan,
                    tint = if (item.listening) listeningTint else c.muted, selected = item.port == model.activePort) { model.selectPort(item.port) }
            },
            title = ctx.getString(R.string.br_allowed_ports),
        )
        if (model.extraSites.isNotEmpty()) sections += MenuSection(
            "detected",
            model.extraSites.map { site ->
                MenuItem("port-site-${site.port}", "${site.name} (:${site.port})", icon = Icons.Default.Bolt) { scope.launch { model.allowAndOpen(site.port) } }
            },
            title = ctx.getString(R.string.br_detected_servers),
        )
        val actions = ArrayList<MenuItem>()
        model.activePort?.let { active ->
            actions += MenuItem("port-remove", ctx.getString(R.string.br_remove_port, active), icon = Icons.Default.Delete, destructive = true) { scope.launch { model.disallowPort(active) } }
            actions += MenuItem("port-manage", ctx.getString(R.string.br_manage_ports), icon = Icons.Default.Tune) { model.managePorts() }
        }
        actions += MenuItem("port-refresh", ctx.getString(R.string.br_refresh_ports), icon = Icons.Default.Refresh) { scope.launch { model.refreshPorts() } }
        sections += MenuSection("actions", actions)
        menu = MenuSpec(ctx.getString(R.string.br_select_port), sections, icon = Icons.Default.Lan)
    }

    Column(Modifier.fillMaxSize().background(c.background)) {
        TopBar(model, canGoBack, canGoForward, pageLoading, onPicker = ::openPicker,
            onBack = { navAction = NavAction.Back }, onForward = { navAction = NavAction.Forward },
            onReload = { if (!model.reloadPage()) scope.launch { model.refreshPorts() } })
        model.blockedBanner?.let { Banner(it) { model.dismissBanner() } }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val active = model.activePort
            if (model.showsPage && active != null) {
                PortWebView(
                    ports = session.ports, port = active, path = model.loadPath, reloadToken = model.reloadToken,
                    navAction = navAction, onNavActionDone = { navAction = null },
                    onState = { back, forward, loading -> canGoBack = back; canGoForward = forward; pageLoading = loading },
                    onPathChanged = { p, q -> model.pathChanged(p, q) },
                    onBlocked = { model.blocked(it) },
                    modifier = Modifier.fillMaxSize(),
                )
            } else SetupPage(model, computerName)
        }
    }
    menu?.let { VibeMenuSheet(it) { menu = null } }
}

@Composable
private fun TopBar(
    model: PortPageModel, canGoBack: Boolean, canGoForward: Boolean, pageLoading: Boolean,
    onPicker: () -> Unit, onBack: () -> Unit, onForward: () -> Unit, onReload: () -> Unit,
) {
    val c = Hub.colors
    val active = model.activePort
    Column(Modifier.fillMaxWidth().background(c.surface)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            // Port switcher
            Row(
                Modifier.height(30.dp).clip(ContinuousShape(VibeRadius.control)).background(if (active != null) c.accent else c.elevated).plainClick(onClick = onPicker).padding(horizontal = 9.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                val fg = if (active != null) Color.White else c.foreground
                SfIcon("network", 11f, fg)
                Text(active?.let { ":$it" } ?: stringResource(R.string.br_port), style = VibeType.system(12.5f, FontWeight.SemiBold, mono = true), color = fg, maxLines = 1)
                SfIcon("chevron.down", 9f, fg)
            }
            // Path bar
            Row(
                Modifier.weight(1f).height(30.dp).toolsBox(c.elevated, c.border, VibeRadius.control, 0.7.dp).padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                    if (model.pathText.isEmpty()) Text("/", style = VibeType.system(13f, mono = true), color = ToolsSystem.tertiaryLabel(c.isLight))
                    BasicTextField(
                        value = model.pathText, onValueChange = model::editPath, singleLine = true,
                        textStyle = VibeType.system(13f, mono = true).copy(color = c.foreground), cursorBrush = SolidColor(c.accent),
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { model.submitPath() }),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                if (pageLoading) ToolsLoader(ToolsLoaderSize.mini)
            }
            BarButton("chevron.left", stringResource(R.string.br_back), 26.dp, enabled = canGoBack, onClick = onBack)
            BarButton("chevron.right", stringResource(R.string.br_forward), 26.dp, enabled = canGoForward, onClick = onForward)
            BarButton("arrow.clockwise", stringResource(R.string.br_reload), 28.dp, enabled = true, onClick = onReload)
        }
        Box(Modifier.fillMaxWidth().height(VibeStroke.hairline).background(c.border))
    }
}

/** A 13 semibold symbol in a [width] by 30 box: the foreground colour, or the muted one at 0.45 when it cannot be used. */
@Composable
private fun BarButton(symbol: String, label: String, width: Dp, enabled: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.size(width = width, height = 30.dp).plainClick(enabled = enabled, label = label, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(symbol, 13f, if (enabled) c.foreground else c.muted.copy(alpha = 0.45f))
    }
}

/** Why a request or a navigation was refused. */
@Composable
private fun Banner(text: String, onDismiss: () -> Unit) {
    val orange = Orange
    Row(
        Modifier.fillMaxWidth().background(orange.copy(alpha = 0.14f)).padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        SfIcon("hand.raised.fill", 12f, orange)
        Text(text, Modifier.weight(1f), style = VibeType.caption, color = orange, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Box(Modifier.plainClick(label = stringResource(R.string.close), onClick = onDismiss)) { SfIcon("xmark", 11f, orange) }
    }
}

/** What shows with no page open: the number field, the dev servers the computer found, the common ports and the allow-list. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SetupPage(model: PortPageModel, computerName: String) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val mono = FontFamily.Monospace
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(stringResource(R.string.br_port_preview), style = VibeType.headline, color = c.foreground)
            Text(stringResource(R.string.br_port_intro, computerName), style = VibeType.caption, color = c.muted)
        }

        model.errorMessage?.let {
            // `RoundedRectangle(cornerRadius: 8)` here is the plain circular corner, not the continuous one.
            Text(it, Modifier.fillMaxWidth().clip(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)).background(Red.copy(alpha = 0.12f)).padding(10.dp), style = VibeType.caption, color = Red)
        }

        // Add and open
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).height(38.dp).toolsBox(c.elevated, c.border, VibeRadius.field, VibeStroke.thin).padding(horizontal = 12.dp), contentAlignment = Alignment.CenterStart) {
                if (model.newPortInput.isEmpty()) Text(stringResource(R.string.br_port_hint), style = VibeType.system(14f, mono = true), color = ToolsSystem.tertiaryLabel(c.isLight))
                BasicTextField(
                    value = model.newPortInput, onValueChange = { model.newPortInput = it }, singleLine = true,
                    textStyle = VibeType.system(14f, mono = true).copy(color = c.foreground), cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { scope.launch { model.allowAndOpenInput() } }),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            AccentButton(stringResource(R.string.br_open), height = 38.dp, radius = 10.dp, style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), horizontal = 16.dp) { scope.launch { model.allowAndOpenInput() } }
        }

        // Dev servers the computer found
        if (model.discoveredSites.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.br_detected_on, computerName), Modifier.weight(1f), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = c.muted)
                    if (model.scanningSites) ToolsLoader(ToolsLoaderSize.mini)
                }
                model.discoveredSites.forEach { site ->
                    Card {
                        Box(Modifier.size(8.dp).clip(CircleShape).background(Green))
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text(site.name, style = VibeType.subheadline, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text("${site.protocolName}://127.0.0.1:${site.port}", style = VibeType.caption2.monospaced(), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        AccentButton(stringResource(R.string.br_open), height = 28.dp, radius = 14.dp, style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), horizontal = 12.dp) { scope.launch { model.allowAndOpen(site.port) } }
                    }
                }
            }
        } else if (model.scanningSites) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                ToolsLoader(ToolsLoaderSize.mini)
                Text(stringResource(R.string.br_scanning), style = VibeType.caption, color = c.muted)
            }
        }

        // The usual dev ports
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.br_common_ports), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = c.muted)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                PortPageModel.QUICK_PORTS.forEach { p ->
                    Text(
                        ":$p", style = VibeType.caption.monospaced(), fontWeight = FontWeight.Medium, color = c.foreground,
                        modifier = Modifier.clip(CircleShape).background(c.elevated).border(VibeStroke.thin, c.border, CircleShape)
                            .plainClick { scope.launch { model.allowAndOpen(p) } }.padding(horizontal = 10.dp, vertical = 6.dp),
                    )
                }
            }
        }

        // The allow-list
        if (model.allowedStatuses.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.br_allowed_ports), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = c.muted)
                model.allowedStatuses.forEach { item ->
                    Card {
                        Box(Modifier.size(8.dp).clip(CircleShape).background(if (item.listening) Green else c.muted.copy(alpha = 0.45f)))
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text("http://127.0.0.1:${item.port}", style = VibeType.subheadline.monospaced(), fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(stringResource(if (item.listening) R.string.br_listening else R.string.br_not_listening), style = VibeType.caption2, color = if (item.listening) Green else c.muted)
                        }
                        AccentButton(stringResource(R.string.br_open), height = 28.dp, radius = 14.dp, style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), horizontal = 12.dp) { model.selectPort(item.port) }
                        Box(Modifier.size(28.dp).plainClick(label = stringResource(R.string.br_remove_port, item.port)) { scope.launch { model.disallowPort(item.port) } }, contentAlignment = Alignment.Center) {
                            SfIcon("trash", 12f, c.muted)
                        }
                    }
                }
            }
        } else if (model.loadingList) {
            Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.regular) }
        }
    }
}

/** A row on the setup page: a rounded card with a border (padding 10, radius 10, 0.8 border). */
@Composable
private fun Card(content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().toolsBox(c.elevated, c.border, VibeRadius.field, VibeStroke.thin).padding(10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp), content = content,
    )
}

@Composable
private fun AccentButton(text: String, height: Dp, radius: Dp, style: TextStyle, horizontal: Dp, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.height(height).clip(ContinuousShape(radius)).background(c.accent).plainClick(onClick = onClick).padding(horizontal = horizontal), contentAlignment = Alignment.Center) {
        Text(text, style = style, color = Color.White, maxLines = 1)
    }
}
