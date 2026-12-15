package cc.ninevibe.android.files

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.SfButton
import cc.ninevibe.android.ui.SfIcon
import cc.ninevibe.android.ui.secondaryLabel
import cc.ninevibe.android.ui.tertiaryLabel
import cc.ninevibe.android.ui.ts
import cc.ninevibe.android.ui.with
import cc.ninevibe.transport.RemoteFiles
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Pick a real folder on the computer to make a workspace of (the iPhone's `DirectoryPickerSheet`): breadcrumbs with Up and
 * Home, a search and path-jump field, the folders of the recent workspaces, and a "Choose" button at the bottom. Like the iPhone's
 * it is always dark (`preferredColorScheme(.dark)`, background 22/22/26, terracotta button), whatever look the app has.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DirectoryPickerSheet(session: ComputerSession, onDismiss: () -> Unit, onChoose: suspend (name: String, path: String) -> Unit) {
    val sheetBg = Color(22 / 255f, 22 / 255f, 26 / 255f)
    val accent = Color(217 / 255f, 119 / 255f, 87 / 255f)
    val white = Color.White
    val sec = secondaryLabel(false)
    val scope = rememberCoroutineScope()
    var currentPath by remember { mutableStateOf("") }
    var parentPath by remember { mutableStateOf<String?>(null) }
    var folders by remember { mutableStateOf<List<RemoteFiles.Entry>>(emptyList()) }
    var query by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }

    suspend fun load(path: String?) {
        loading = true
        error = null
        try {
            val listing = session.files.list(path, showHidden = false)
            currentPath = listing.path
            parentPath = if (listing.isTop) null else listing.parent
            folders = listing.entries.filter { it.kind == RemoteFiles.Kind.Folder }
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            error = e.message ?: e.toString()
        }
        loading = false
    }
    LaunchedEffect(Unit) { load(null) }

    val currentName = leafOf(currentPath).ifEmpty { currentPath }
    val q = query.trim()
    val shown = if (q.isEmpty() || q.startsWith("/") || q.startsWith("~")) folders else folders.filter { it.name.contains(q, ignoreCase = true) }
    val recent = session.folders.filter { !it.path.isNullOrEmpty() }

    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = sheetBg, contentColor = white, shape = androidx.compose.foundation.shape.RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
    ) {
        Column(Modifier.navigationBarsPadding().fillMaxHeight(0.92f)) {
            // Header: headline, close, a hairline of white 8 percent.
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.fl_new_workspace_folder), style = VibeType.headline.with(white), modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                SfButton("xmark", 15f, sec, 32f, 32f, stringResource(R.string.close), onClick = onDismiss)
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(white.copy(alpha = 0.08f)))
            // Breadcrumbs: Up, Home, the path.
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val up = parentPath
                Box(Modifier.size(28.dp).clip(CircleShape).clickable(enabled = up != null) { up?.let { scope.launch { load(it) } } }, contentAlignment = Alignment.Center) {
                    SfIcon("arrow.up", 14f, if (up != null) white.copy(alpha = 0.85f) else sec.copy(alpha = 0.4f), description = stringResource(R.string.fl_parent_folder))
                }
                Box(Modifier.size(28.dp).clip(CircleShape).clickable { scope.launch { load(null) } }, contentAlignment = Alignment.Center) {
                    SfIcon("house", 14f, white.copy(alpha = 0.85f), description = stringResource(R.string.fl_home_folder))
                }
                val crumbs = remember(currentPath) { breadcrumbs(currentPath) }
                val scroll = rememberScrollState()
                LaunchedEffect(currentPath) { scroll.scrollTo(scroll.maxValue) }
                Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    crumbs.forEachIndexed { i, (label, path) ->
                        if (i > 0) SfIcon("chevron.right", 9f, sec)
                        val last = i == crumbs.lastIndex
                        Text(label, style = VibeType.caption.with(if (last) white else sec, if (last) FontWeight.SemiBold else FontWeight.Normal), maxLines = 1,
                            modifier = Modifier.clickable { scope.launch { load(path) } })
                    }
                }
            }
            // Search or jump to a path.
            val fieldShape = ContinuousShape(8.dp)
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp).padding(bottom = 10.dp).height(36.dp).clip(fieldShape).background(white.copy(alpha = 0.06f))
                    .border(1.dp, white.copy(alpha = 0.1f), fieldShape).padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                SfIcon("magnifyingglass", 15f, sec)
                Box(Modifier.weight(1f)) {
                    if (query.isEmpty()) Text(stringResource(R.string.fl_picker_search), style = VibeType.subheadline.with(sec), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    BasicTextField(
                        query, { query = it }, singleLine = true, textStyle = VibeType.subheadline.with(white), cursorBrush = SolidColor(white),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go, autoCorrectEnabled = false),
                        keyboardActions = KeyboardActions(onGo = { if (q.startsWith("/") || q.startsWith("~")) scope.launch { load(q) } }), modifier = Modifier.fillMaxWidth(),
                    )
                }
                if (query.isNotEmpty()) Box(Modifier.clip(CircleShape).clickable { query = "" }) { SfIcon("xmark.circle.fill", 15f, sec, description = stringResource(R.string.fl_clear)) }
            }
            // The folders of the recent workspaces.
            if (recent.isNotEmpty()) Column(Modifier.padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.fl_recent), style = ts(10.5f, sec, FontWeight.SemiBold), modifier = Modifier.padding(horizontal = 16.dp))
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    recent.forEach { ws ->
                        val path = ws.path ?: return@forEach
                        Row(
                            Modifier.widthIn(max = 170.dp).clip(fieldShape).background(white.copy(alpha = 0.05f)).border(1.dp, white.copy(alpha = 0.1f), fieldShape)
                                .clickable { scope.launch { load(path) } }.padding(horizontal = 10.dp, vertical = 7.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            SfIcon("folder", 12f, sec)
                            Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                Text(ws.name, style = VibeType.caption.with(white, FontWeight.Medium), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(path, style = ts(10f, sec, mono = true), maxLines = 1, overflow = TextOverflow.StartEllipsis)
                            }
                        }
                    }
                }
            }
            error?.let { Text(it, style = VibeType.caption.with(Color(0xFFFF453A)), modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 6.dp)) }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when {
                    loading && folders.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(17.dp, white.copy(alpha = 0.88f)) }
                    shown.isEmpty() -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically), horizontalAlignment = Alignment.CenterHorizontally) {
                        SfIcon("folder", 22f, sec)
                        Text(stringResource(R.string.fl_no_subfolders), style = VibeType.subheadline.with(sec))
                    }
                    else -> LazyColumn(Modifier.fillMaxSize()) {
                        items(shown, key = { it.path }) { entry ->
                            Row(
                                Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable { query = ""; scope.launch { load(entry.path) } }.padding(horizontal = 16.dp, vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                SfIcon("folder", 17f, sec)
                                Text(entry.name, style = VibeType.body.with(white.copy(alpha = 0.92f)), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                                SfIcon("chevron.right", 11f, tertiaryLabel(false))
                            }
                        }
                    }
                }
            }
            // The Choose button.
            Column(Modifier.fillMaxWidth().background(Color.Black.copy(alpha = 0.24f)), verticalArrangement = Arrangement.spacedBy(0.dp)) {
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(white.copy(alpha = 0.08f)))
                Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (currentPath.isNotEmpty()) Text(currentPath, style = ts(11f, sec, mono = true), maxLines = 1, overflow = TextOverflow.StartEllipsis)
                    val enabled = !creating && currentPath.isNotEmpty()
                    Box(
                        Modifier.fillMaxWidth().height(44.dp).clip(ContinuousShape(10.dp)).background(accent.copy(alpha = if (currentPath.isEmpty()) 0.4f else 1f))
                            .clickable(enabled = enabled) {
                                if (currentPath.isEmpty()) return@clickable
                                creating = true
                                error = null
                                scope.launch {
                                    try { onChoose(currentName, currentPath); onDismiss() } catch (e: CancellationException) { throw e } catch (e: Exception) {
                                        error = e.message ?: e.toString()
                                        creating = false
                                    }
                                }
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        if (creating) GeometricLoader(13.dp, white)
                        else Text(stringResource(R.string.fl_choose, currentName), style = VibeType.subheadline.with(white, FontWeight.SemiBold))
                    }
                }
            }
        }
    }
}
