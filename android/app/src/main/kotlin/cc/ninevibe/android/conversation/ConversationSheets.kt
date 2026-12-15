package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoFixHigh
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.FavoriteBorder
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.R
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.conversation.RemoteSkill
import cc.ninevibe.conversation.agentBrand
import cc.ninevibe.conversation.isFavoriteModel
import cc.ninevibe.conversation.toggleFavoriteModel
import cc.ninevibe.transport.RemoteAI



/** A sheet with a title, a close button and a body (the shape every sheet of the conversation shares). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ConvSheet(title: String, onDismiss: () -> Unit, trailing: @Composable () -> Unit = {}, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    val c = Hub.colors
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.background, contentColor = c.foreground) {
        Column(Modifier.navigationBarsPadding().fillMaxHeight(0.92f)) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                trailing()
                Spacer(Modifier.width(8.dp))
                Box(Modifier.size(30.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                    Icon(Icons.Default.Close, stringResource(R.string.close), tint = c.muted, modifier = Modifier.size(16.dp))
                }
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
            content()
        }
    }
}

/**
 * A sheet that holds an iOS `NavigationStack`: the drag indicator, an inline 17 pt semibold title between a leading and a trailing
 * toolbar button, then the content on the app's background. [medium] is `.presentationDetents([.medium])` (half the screen, sized by its
 * content), otherwise the sheet takes the height of its content up to the full screen.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun NavSheet(
    title: String?, onDismiss: () -> Unit, leading: @Composable () -> Unit = {}, trailing: @Composable () -> Unit = {},
    skipPartial: Boolean = false, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit,
) {
    val c = Hub.colors
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = skipPartial), containerColor = c.background, contentColor = c.foreground,
    ) {
        Column(Modifier.navigationBarsPadding().fillMaxWidth()) {
            // toolbar: 44 pt, the buttons are 17 pt text in the accent colour
            Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 16.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.align(Alignment.CenterStart)) { leading() }
                if (title != null) Text(title, style = VibeType.headline, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(horizontal = 72.dp))
                Box(Modifier.align(Alignment.CenterEnd)) { trailing() }
            }
            content()
        }
    }
}

/** A toolbar text button (`Button("Done")`): 17 pt in the accent colour, semibold when it is the main action. */
@Composable
internal fun ToolbarTextButton(label: String, bold: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Hub.colors
    Text(
        label, style = VibeType.body.copy(fontWeight = if (bold) FontWeight.SemiBold else FontWeight.Normal), color = c.accent.copy(alpha = if (enabled) 1f else 0.4f),
        modifier = Modifier.clickable(enabled = enabled, onClick = onClick).padding(vertical = 8.dp),
    )
}

@Composable
fun CitationEditorSheet(quote: String, initialComment: String, onDismiss: () -> Unit, isEditing: Boolean = false, onSave: (String, String) -> Unit) {
    val c = Hub.colors
    var quoteText by remember { mutableStateOf(quote) }
    var comment by remember { mutableStateOf(initialComment) }
    val field = ContinuousShape(10.dp)
    NavSheet(
        stringResource(if (isEditing) R.string.cvp_edit_annotation else R.string.cvp_add_citation), onDismiss,
        leading = { ToolbarTextButton(stringResource(R.string.cvp_cancel), onClick = onDismiss) },
        trailing = { ToolbarTextButton(stringResource(if (isEditing) R.string.cvp_save else R.string.cvp_add_citation), bold = true) { onSave(quoteText, comment) } },
    ) {
        Column(Modifier.padding(16.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    SfIcon("quote.opening", 12f, c.muted)
                    Text(stringResource(R.string.cvp_quoted_text), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = c.muted)
                }
                // TextEditor: caption font, 82 pt high, 6 pt inset, disabled while editing an annotation
                Box(Modifier.fillMaxWidth().height(82.dp + 12.dp).clip(field).background(c.elevated).border(0.8.dp, c.border, field).padding(6.dp)) {
                    BasicTextField(quoteText, { quoteText = it }, enabled = !isEditing, textStyle = VibeType.caption.copy(color = c.foreground), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxSize())
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(R.string.cvp_annotation), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = c.muted)
                Box(Modifier.fillMaxWidth().clip(field).background(c.elevated).border(0.8.dp, c.border, field).padding(10.dp)) {
                    if (comment.isEmpty()) Text(stringResource(R.string.cvp_annotation_hint), style = VibeType.subheadline, color = if (c.isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5))
                    BasicTextField(comment, { comment = it }, textStyle = VibeType.subheadline.copy(color = c.foreground), cursorBrush = SolidColor(c.accent), minLines = 3, maxLines = 6, modifier = Modifier.fillMaxWidth())
                }
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

@Composable
fun SkillPreviewSheet(name: String, skill: RemoteSkill?, onDismiss: () -> Unit, onViewInstructions: (String) -> Unit) {
    val c = Hub.colors
    NavSheet(null, onDismiss, trailing = { ToolbarTextButton(stringResource(R.string.cvp_done), onClick = onDismiss) }) {
        Column(Modifier.fillMaxWidth().heightIn(min = 216.dp).padding(18.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SfIcon("wand.and.stars", 16f, ConvColors.purple)
                Text(skill?.name ?: name, style = VibeType.headline, color = c.foreground, modifier = Modifier.weight(1f))
                val source = skill?.source?.label
                if (!source.isNullOrEmpty()) Text(source, style = VibeType.caption2.copy(fontWeight = FontWeight.SemiBold), color = c.muted, modifier = Modifier.clip(CircleShape).background(c.elevated).padding(horizontal = 8.dp, vertical = 3.dp))
            }
            val description = skill?.description?.trim().orEmpty()
            Text(description.ifEmpty { stringResource(R.string.cvp_no_description) }, style = VibeType.subheadline, color = c.muted)
            val path = skill?.path
            if (!path.isNullOrEmpty()) {
                // .borderedProminent, full width, tint accent
                Row(
                    Modifier.fillMaxWidth().height(44.dp).clip(CircleShape).background(c.accent).clickable { onViewInstructions(path) },
                    horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
                ) {
                    SfIcon("doc.text", 15f, Color.White)
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(R.string.cvp_view_instructions), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
                }
            }
        }
    }
}

/** `IOSExpandedImageLightbox`: black at 0.92 over everything, the picture fitted with a 16 pt margin, pinch up to 4x, double tap 2.2x, a 34 pt close circle. */
@Composable
fun ImageLightbox(bitmap: Bitmap, name: String? = null, onDismiss: () -> Unit) {
    var scale by remember { mutableStateOf(1f) }
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.92f)).clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null, onClick = onDismiss), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Image(
                    bitmap.asImageBitmap(), null,
                    Modifier.weight(1f, fill = false).padding(16.dp).graphicsLayer { scaleX = scale; scaleY = scale }
                        .pointerInput(Unit) { detectTransformGestures { _, _, zoom, _ -> scale = (scale * zoom).coerceIn(1f, 4f) } }
                        .pointerInput(Unit) { detectTapGestures(onTap = { onDismiss() }, onDoubleTap = { scale = if (scale > 1.2f) 1f else 2.2f }) },
                    contentScale = ContentScale.Fit,
                )
                if (name != null) Text(name, style = VibeType.caption, color = Color.White.copy(alpha = 0.85f))
            }
            Box(Modifier.align(Alignment.TopEnd).padding(16.dp).size(34.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.18f)).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
                SfIcon("xmark", 14f, Color.White, description = stringResource(R.string.close))
            }
        }
    }
}

private class ProviderSection(
    val engine: String, val brand: AgentBrand, val label: String, val available: Boolean, val status: String, val authLabel: String,
    val unavailableReason: String?, val models: List<DisplayModel>,
)

private class PickerRow(val section: ProviderSection, val model: DisplayModel, val isFavorite: Boolean)

/** T3 Code's dividers inside the picker: black 0.08 in the day look, white 0.09 at night. */
private val Color_isLight_divider: (Boolean) -> Color = { light -> if (light) Color.Black.copy(alpha = 0.08f) else Color.White.copy(alpha = 0.09f) }
private val AmberStar = Color(0xFFF59E0B)

/**
 * The model picker (the iPhone's `IOSModelPickerSheet`, T3 Code's `ProviderModelPicker`): a 48 pt rail of favourites and providers on
 * the left, the search field and the models of one provider beside it, the reasoning level of the model as a row of buttons below,
 * and a footer with Quick Keys, refresh and Done. The sheet stays open while a model or a level is picked.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ModelPickerSheet(
    conv: ConversationModel, brand: AgentBrand, showQuickKeys: Boolean, onToggleQuickKeys: () -> Unit, onRefresh: () -> Unit, onDismiss: () -> Unit,
    onApplyModel: (DisplayModel) -> Unit, onApplyEffort: (String) -> Unit, onApplyCustom: (String, String) -> Unit, isTurnRunning: Boolean = false,
) {
    val c = Hub.colors
    @Suppress("UNUSED_EXPRESSION") conv.favoriteModels
    val activeEngine = activeEngineOf(conv, brand)
    val available = availableModelsOf(conv, brand)
    val favKeys = conv.favoriteModels.map { it.compositeKey }.toSet()
    val sections = remember(conv.availableProviders, conv.modelOptions, activeEngine, favKeys) {
        val out = ArrayList<ProviderSection>()
        val seen = HashSet<String>()
        for (p in conv.availableProviders) {
            val eng = p.engine.lowercase()
            if (eng.isEmpty() || !seen.add(eng)) continue
            val kind = AgentBrand.from(eng)
            val models = when {
                p.modelOptions.isNotEmpty() -> p.modelOptions.map { o ->
                    DisplayModel(eng, o.id, displayLabel(o), o.provider?.takeIf { it != "openai" && it != "claude" }, o.desc, o.efforts, o.defaultEffort.ifEmpty { if (o.efforts.isEmpty()) "" else p.defaultEffort })
                }
                eng == activeEngine -> available
                else -> emptyList()
            }
            if (models.isEmpty() && p.available) continue
            out.add(ProviderSection(eng, kind, p.label, p.available, p.status, p.authLabel, p.unavailableReason, models))
        }
        if (activeEngine !in seen && available.isNotEmpty()) out.add(0, ProviderSection(activeEngine, brand, brand.displayName, true, "ready", "", null, available))
        RemoteAI.prioritizeProviders(out, activeEngine, { it.engine }, { it.available }).map { sec ->
            ProviderSection(sec.engine, sec.brand, sec.label, sec.available, sec.status, sec.authLabel, sec.unavailableReason,
                RemoteAI.prioritizeModelsWithFavorites(sec.models) { favKeys.contains(RemoteAI.FavoriteModel(sec.engine, it.id).compositeKey) })
        }
    }
    val hasPickableFavorite = sections.any { s -> s.available && s.models.any { favKeys.contains(RemoteAI.FavoriteModel(s.engine, it.id).compositeKey) } }
    var selected by remember { mutableStateOf(if (hasPickableFavorite) "*" else activeEngine) } // an engine id, or "*" for the favourites
    var query by remember { mutableStateOf("") }
    var searchFocused by remember { mutableStateOf(false) }
    val current = currentModelOf(conv, brand)
    val efforts = supportedEffortsOf(conv, brand)
    val effort = effectiveEffortOf(conv, brand)
    val section = sections.firstOrNull { it.engine == selected }
    val isSearching = query.isNotBlank()
    fun isFav(s: ProviderSection, m: DisplayModel) = favKeys.contains(RemoteAI.FavoriteModel(s.engine, m.id).compositeKey)
    // Searching looks through every provider; otherwise the favourites or the one provider
    val rows: List<PickerRow> = (if (isSearching || selected == "*") sections else listOfNotNull(section)).flatMap { s ->
        s.models.filter { m ->
            (isSearching || selected != "*" || isFav(s, m)) && (!isSearching || m.name.contains(query.trim(), true) || m.id.contains(query.trim(), true))
        }.map { PickerRow(s, it, isFav(s, it)) }
    }
    val slug = query.trim()
    val customTarget = if (selected == "*") activeEngine else selected
    fun rowDisabled(r: PickerRow) = !r.section.available || (isTurnRunning && !r.section.engine.equals(activeEngine, true))
    val customAllowed = run {
        val sec = sections.firstOrNull { it.engine.equals(customTarget, true) }
        !(sec != null && !sec.available) && !(isTurnRunning && !customTarget.equals(activeEngine, true))
    }
    val showCustom = slug.isNotEmpty() && rows.none { it.model.id.equals(slug, true) } && customAllowed
    val divider = Color_isLight_divider(c.isLight)
    val blue = ConvColors.primaryBlue
    val selectedName = current?.name ?: brand.displayName
    val screenHeight = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.dp

    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.background, contentColor = c.foreground,
    ) {
        // .presentationDetents([.medium, .large]): the sheet is laid out in the medium height here
        Column(Modifier.navigationBarsPadding().fillMaxWidth().height(screenHeight * 0.62f)) {
            Row(Modifier.weight(1f).fillMaxWidth()) {
                if (!isSearching) {
                    // Pane 1: the favourites and provider rail, 48 pt wide
                    Column(
                        Modifier.width(48.dp).fillMaxHeight().background(c.foreground.copy(alpha = if (c.isLight) 0.025f else 0.03f)).verticalScroll(rememberScrollState()).padding(horizontal = 4.dp, vertical = 10.dp),
                        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        RailButton(selected == "*", blue, { selected = "*" }) {
                            SfIcon("star.fill", 17f, if (selected == "*") c.foreground else c.foreground.copy(alpha = 0.72f), description = stringResource(R.string.cv_favourites))
                        }
                        Box(Modifier.padding(horizontal = 6.dp, vertical = 2.dp).fillMaxWidth().height(1.dp).background(divider))
                        sections.forEach { s ->
                            RailButton(selected == s.engine, blue, { selected = s.engine }) {
                                Box {
                                    Box(Modifier.alpha(if (s.available) 1f else 0.4f)) { AgentIcon(s.brand, 20.dp) }
                                    if (!s.available) Box(Modifier.align(Alignment.TopEnd).offset(x = 3.dp, y = (-2).dp).size(6.dp).clip(CircleShape).background(ConvColors.red.copy(alpha = 0.85f)))
                                }
                            }
                        }
                    }
                    Box(Modifier.width(1.dp).fillMaxHeight().background(divider))
                }
                // Pane 2: the search field and the models
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    Column(Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp)) {
                        Row(Modifier.fillMaxWidth().height(40.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            SfIcon("magnifyingglass", 14f, c.muted.copy(alpha = 0.7f))
                            Box(Modifier.weight(1f)) {
                                if (query.isEmpty()) Text(stringResource(R.string.cvp_search_models), style = sysFont(15f), color = if (c.isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5))
                                BasicTextField(
                                    query, { query = it }, singleLine = true, textStyle = sysFont(15f).copy(color = c.foreground), cursorBrush = SolidColor(c.accent),
                                    modifier = Modifier.fillMaxWidth().onFocusChanged { searchFocused = it.isFocused },
                                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                                    keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = {
                                        rows.firstOrNull { !rowDisabled(it) }?.let { onApplyModel(it.model) } ?: if (customAllowed && slug.isNotEmpty()) onApplyCustom(slug, customTarget) else Unit
                                    }),
                                )
                            }
                            if (query.isNotEmpty()) Box(Modifier.clickable { query = "" }) { SfIcon("xmark.circle.fill", 15f, c.muted) }
                        }
                        Box(Modifier.fillMaxWidth().height(if (searchFocused) 1.5.dp else 1.dp).background(if (searchFocused) blue else divider))
                    }
                    if (isTurnRunning && sections.size > 1) Row(Modifier.padding(horizontal = 12.dp).padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                        SfIcon("info.circle", 11f, c.muted)
                        Text(stringResource(R.string.cvp_stop_first), style = VibeType.caption2, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    if (!isSearching && selected != "*" && section != null && !section.available) {
                        val reason = section.unavailableReason ?: stringResource(R.string.cvp_not_authenticated, section.label)
                        Row(
                            Modifier.padding(horizontal = 10.dp).padding(top = 8.dp).fillMaxWidth().clip(ContinuousShape(8.dp)).background(ConvColors.orange.copy(alpha = 0.10f)).padding(horizontal = 10.dp, vertical = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top,
                        ) {
                            Box(Modifier.padding(top = 2.dp)) { SfIcon("exclamationmark.triangle.fill", 12f, ConvColors.orange) }
                            Text(stringResource(R.string.cvp_unavailable, section.label, reason), style = VibeType.caption, color = c.muted)
                        }
                    }
                    LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        if (rows.isEmpty()) item(key = "none") {
                            val favTab = selected == "*" && !isSearching
                            Column(Modifier.fillMaxWidth().padding(vertical = 42.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                SfIcon(if (favTab) "star" else "magnifyingglass", 22f, c.muted.copy(alpha = 0.6f))
                                Text(stringResource(if (favTab) R.string.cvp_no_favorites else R.string.cvp_no_match), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.muted)
                                if (favTab) Text(stringResource(R.string.cvp_star_hint), style = VibeType.caption, color = c.muted.copy(alpha = 0.75f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            }
                        } else {
                            val showFavDivider = !isSearching && selected != "*" && rows.any { it.isFavorite } && rows.any { !it.isFavorite }
                            val firstNonFav = if (showFavDivider) rows.indexOfFirst { !it.isFavorite } else -1
                            itemsIndexed(rows, key = { _, r -> "${r.section.engine}/${r.model.id}" }) { idx, r ->
                                if (idx == firstNonFav) Box(Modifier.padding(horizontal = 8.dp, vertical = 4.dp).fillMaxWidth().height(1.dp).background(divider))
                                val isOther = !r.section.engine.equals(activeEngine, true)
                                val isCurrent = !isOther && current?.id.equals(r.model.id, true)
                                val disabled = rowDisabled(r)
                                Row(
                                    Modifier.fillMaxWidth().alpha(if (disabled) 0.42f else 1f).clip(ContinuousShape(8.dp)).background(if (isCurrent) c.foreground.copy(alpha = 0.06f) else Color.Transparent).padding(horizontal = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    Row(
                                        Modifier.weight(1f).heightIn(min = 40.dp).clickable(enabled = !disabled) { onApplyModel(r.model) },
                                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    ) {
                                        AgentIcon(r.section.brand, 17.dp)
                                        Text(r.model.name, style = sysFont(15f, if (isCurrent) FontWeight.Medium else FontWeight.Normal), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                        if (isCurrent) SfIcon("checkmark", 13f, blue)
                                    }
                                    Box(Modifier.size(34.dp).clickable { conv.toggleFavoriteModel(r.section.engine, r.model.id) }, contentAlignment = Alignment.Center) {
                                        SfIcon(if (r.isFavorite) "star.fill" else "star", 14f, if (r.isFavorite) AmberStar else c.muted.copy(alpha = 0.5f), description = stringResource(if (r.isFavorite) R.string.cvp_unfav else R.string.cvp_fav))
                                    }
                                }
                            }
                        }
                        if (showCustom) item(key = "custom") {
                            Column {
                                Box(Modifier.padding(vertical = 4.dp).fillMaxWidth().height(1.dp).background(divider))
                                Row(Modifier.fillMaxWidth().clickable { onApplyCustom(slug, customTarget) }.padding(horizontal = 10.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                    SfIcon("arrow.right.circle", 15f, c.foreground)
                                    Text(stringResource(R.string.cvp_switch_to, slug), style = VibeType.subheadline, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                }
                            }
                        }
                    }
                }
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(divider))
            // Pane 3, stacked on the phone: the reasoning level
            Column(Modifier.fillMaxWidth().background(c.foreground.copy(alpha = if (c.isLight) 0.02f else 0.025f)).padding(horizontal = 14.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(RemoteAI.effortColumnTitle(activeEngine), style = sysFont(13f, FontWeight.Medium), color = c.muted, modifier = Modifier.weight(1f))
                    Text(RemoteAI.shortModelName(selectedName), style = sysFont(12f), color = c.muted.copy(alpha = 0.8f), maxLines = 1)
                }
                if (efforts.isEmpty()) Text(stringResource(R.string.cvp_no_effort), style = VibeType.caption, color = c.muted.copy(alpha = 0.8f))
                else Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    efforts.forEach { e ->
                        val on = e.equals(effort, true)
                        val button = ContinuousShape(8.dp)
                        Row(
                            Modifier.weight(1f).height(34.dp).clip(button).background(if (on) blue else c.elevated).then(if (on) Modifier else Modifier.border(0.8.dp, divider, button)).clickable { onApplyEffort(e) },
                            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(RemoteAI.effortDisplayLabel(e, activeEngine), style = sysFont(13f, if (on) FontWeight.SemiBold else FontWeight.Normal), color = if (on) Color.White else c.foreground, maxLines = 1)
                            if (on) SfIcon("checkmark", 11f, Color.White)
                        }
                    }
                }
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(divider))
            // Footer
            Row(Modifier.fillMaxWidth().background(c.elevated.copy(alpha = 0.55f)).padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(
                    Modifier.clip(ContinuousShape(7.dp)).background(if (showQuickKeys) blue.copy(alpha = 0.12f) else c.foreground.copy(alpha = 0.05f)).clickable(onClick = onToggleQuickKeys).padding(horizontal = 8.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    SfIcon("keyboard", 12.5f, if (showQuickKeys) blue else c.muted)
                    Text(stringResource(R.string.cvp_quick_keys), style = sysFont(12.5f, FontWeight.Medium), color = if (showQuickKeys) blue else c.muted)
                }
                Box(Modifier.size(30.dp).clickable(onClick = onRefresh), contentAlignment = Alignment.Center) { SfIcon("arrow.clockwise", 13.5f, c.muted, description = stringResource(R.string.cv_refresh)) }
                Spacer(Modifier.weight(1f))
                Text(stringResource(R.string.cvp_done), style = sysFont(14f, FontWeight.SemiBold), color = blue, modifier = Modifier.clickable(onClick = onDismiss).padding(horizontal = 10.dp, vertical = 5.dp))
            }
        }
    }
}

@Composable
private fun RailButton(selected: Boolean, blue: Color, onClick: () -> Unit, content: @Composable () -> Unit) {
    // 40 x 40, with a 3 x 22 capsule of the primary blue on its trailing edge, 2 pt outside it, when selected
    Box(Modifier.size(40.dp).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        content()
        if (selected) Box(Modifier.align(Alignment.CenterEnd).offset(x = 2.dp).size(width = 3.dp, height = 22.dp).clip(CircleShape).background(blue))
    }
}
