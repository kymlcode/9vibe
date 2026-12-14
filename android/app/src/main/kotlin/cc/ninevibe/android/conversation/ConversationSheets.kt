package cc.ninevibe.android.conversation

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
import androidx.compose.foundation.shape.RoundedCornerShape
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

@Composable
fun CitationEditorSheet(quote: String, initialComment: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    val c = Hub.colors
    var comment by remember { mutableStateOf(initialComment) }
    ConvSheet(stringResource(R.string.cv_cite_title), onDismiss) {
        Column(Modifier.padding(16.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.elevated).padding(12.dp)) {
                Box(Modifier.width(3.dp).height(36.dp).background(c.accent))
                Spacer(Modifier.width(10.dp))
                Text(quote, fontSize = 14.sp, color = c.foreground, maxLines = 12, overflow = TextOverflow.Ellipsis)
            }
            Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.elevated).border(0.8.dp, c.border, RoundedCornerShape(10.dp)).padding(12.dp)) {
                if (comment.isEmpty()) Text(stringResource(R.string.cv_cite_comment), fontSize = 15.sp, color = c.muted.copy(alpha = 0.7f))
                BasicTextField(comment, { comment = it }, textStyle = TextStyle(color = c.foreground, fontSize = 15.sp), cursorBrush = SolidColor(c.accent), minLines = 2, maxLines = 6, modifier = Modifier.fillMaxWidth())
            }
            Text(stringResource(R.string.cv_cite_add), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = Color.White, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.accent).clickable { onSave(comment) }.padding(vertical = 12.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        }
    }
}

@Composable
fun SkillPreviewSheet(name: String, skill: RemoteSkill?, onDismiss: () -> Unit, onViewInstructions: (String) -> Unit) {
    val c = Hub.colors
    ConvSheet("#${skill?.name ?: name}", onDismiss) {
        Column(Modifier.padding(16.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (skill == null) Text(stringResource(R.string.cv_skill_not_found), fontSize = 14.sp, color = c.muted)
            else {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Default.AutoFixHigh, null, tint = Color(0xFFAF52DE), modifier = Modifier.size(18.dp))
                    Text(skill.name, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, modifier = Modifier.weight(1f))
                    if (skill.source.label.isNotEmpty()) Text(skill.source.label, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.clip(CircleShape).background(c.elevated).padding(horizontal = 8.dp, vertical = 3.dp))
                }
                Text(skill.description.trim().ifEmpty { stringResource(R.string.cv_skill_no_description) }, fontSize = 14.sp, color = c.muted)
                if (skill.path.isNotEmpty()) Row(
                    Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(c.accent).clickable { onViewInstructions(skill.path) }.padding(vertical = 12.dp),
                    horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Default.Description, null, tint = Color.White, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.cv_skill_view_instructions), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
                }
            }
        }
    }
}

@Composable
fun ImageLightbox(bitmap: Bitmap, onDismiss: () -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.92f)).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) {
            Image(bitmap.asImageBitmap(), null, Modifier.fillMaxSize().padding(12.dp), contentScale = ContentScale.Fit)
            Box(Modifier.align(Alignment.TopEnd).padding(16.dp).size(36.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.15f)), contentAlignment = Alignment.Center) {
                Icon(Icons.Default.Close, stringResource(R.string.close), tint = Color.White)
            }
        }
    }
}

private class ProviderSection(
    val engine: String, val brand: AgentBrand, val label: String, val available: Boolean, val status: String, val authLabel: String,
    val unavailableReason: String?, val models: List<DisplayModel>,
)

/**
 * The model picker: favourites and providers on the left, the models of one provider in the middle (search, star, a custom model
 * id), and the reasoning level of the current model below (the iPhone's `IOSModelPickerSheet`).
 */
@Composable
internal fun ModelPickerSheet(
    conv: ConversationModel, brand: AgentBrand, showQuickKeys: Boolean, onToggleQuickKeys: () -> Unit, onRefresh: () -> Unit, onDismiss: () -> Unit,
    onApplyModel: (DisplayModel) -> Unit, onApplyEffort: (String) -> Unit, onApplyCustom: (String, String) -> Unit,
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
    var selected by remember { mutableStateOf(activeEngine) } // an engine id, or "*" for the favourites
    var query by remember { mutableStateOf("") }
    val current = currentModelOf(conv, brand)
    val efforts = supportedEffortsOf(conv, brand)
    val effort = effectiveEffortOf(conv, brand)
    val section = sections.firstOrNull { it.engine == selected }
    val shown: List<Pair<ProviderSection, DisplayModel>> = (if (selected == "*") sections else listOfNotNull(section)).flatMap { s ->
        s.models.filter { m -> (selected != "*" || favKeys.contains(RemoteAI.FavoriteModel(s.engine, m.id).compositeKey)) && (query.isBlank() || m.name.contains(query, true) || m.id.contains(query, true)) }.map { s to it }
    }
    val slug = query.trim()
    val customTarget = if (selected == "*") activeEngine else selected
    val showCustom = slug.isNotEmpty() && !slug.contains(' ') && shown.none { it.second.id.equals(slug, true) }
    ConvSheet(
        stringResource(R.string.cv_model_title), onDismiss,
        trailing = {
            Icon(Icons.Default.Keyboard, stringResource(R.string.cv_quick_keys), tint = if (showQuickKeys) c.accent else c.muted, modifier = Modifier.size(32.dp).clip(CircleShape).clickable(onClick = onToggleQuickKeys).padding(6.dp))
            Icon(Icons.Default.Refresh, stringResource(R.string.cv_refresh), tint = c.muted, modifier = Modifier.size(32.dp).clip(CircleShape).clickable(onClick = onRefresh).padding(6.dp))
        },
    ) {
        Row(Modifier.weight(1f).fillMaxWidth()) {
            Column(Modifier.width(56.dp).fillMaxHeight().background(c.surface).verticalScroll(rememberScrollState()).padding(vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                RailButton(selected == "*", { selected = "*" }) { Icon(Icons.Default.Star, stringResource(R.string.cv_favourites), tint = Color(0xFFFFCC00), modifier = Modifier.size(20.dp)) }
                sections.forEach { s -> RailButton(selected == s.engine, { selected = s.engine }, dim = !s.available) { AgentIcon(s.brand, 22.dp) } }
            }
            Column(Modifier.weight(1f).fillMaxHeight()) {
                Box(Modifier.fillMaxWidth().padding(10.dp).clip(RoundedCornerShape(10.dp)).background(c.elevated).padding(horizontal = 12.dp, vertical = 9.dp)) {
                    if (query.isEmpty()) Text(stringResource(R.string.cv_search_models), fontSize = 14.sp, color = c.muted.copy(alpha = 0.7f))
                    BasicTextField(query, { query = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
                }
                if (selected != "*" && section != null && !section.available) Text(section.unavailableReason ?: stringResource(R.string.cv_provider_unavailable, section.label), fontSize = 12.sp, color = Color(0xFFFF9500), modifier = Modifier.padding(horizontal = 14.dp, vertical = 4.dp))
                LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 8.dp)) {
                    if (showCustom) item(key = "custom") {
                        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).clickable { onApplyCustom(slug, customTarget); onDismiss() }.padding(horizontal = 10.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(stringResource(R.string.cv_switch_to, slug), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.accent, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (shown.isEmpty() && !showCustom) item(key = "none") { Text(stringResource(R.string.cv_no_models), fontSize = 13.sp, color = c.muted, modifier = Modifier.padding(16.dp)) }
                    items(shown, key = { "${it.first.engine}/${it.second.id}" }) { (sec, m) ->
                        val isCurrent = m.engine.equals(activeEngine, true) && current?.id.equals(m.id, true)
                        val fav = conv.isFavoriteModel(sec.engine, m.id)
                        Row(
                            Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(if (isCurrent) c.accent.copy(alpha = 0.12f) else Color.Transparent)
                                .clickable(enabled = sec.available) { onApplyModel(m); onDismiss() }.padding(horizontal = 10.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            if (selected == "*") { AgentIcon(sec.brand, 16.dp); Spacer(Modifier.width(8.dp)) }
                            Column(Modifier.weight(1f)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(m.name, fontSize = 14.sp, fontWeight = FontWeight.Medium, color = if (sec.available) c.foreground else c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                    m.badge?.let { Text(it, fontSize = 9.5.sp, color = c.muted, modifier = Modifier.padding(start = 6.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).padding(horizontal = 6.dp, vertical = 1.dp)) }
                                }
                                if (m.description.isNotEmpty()) Text(m.description, fontSize = 11.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            if (isCurrent) Icon(Icons.Default.Check, null, tint = c.accent, modifier = Modifier.size(16.dp))
                            Icon(if (fav) Icons.Default.Star else Icons.Default.StarBorder, stringResource(R.string.cv_favourite), tint = if (fav) Color(0xFFFFCC00) else c.muted, modifier = Modifier.size(32.dp).clip(CircleShape).clickable { conv.toggleFavoriteModel(sec.engine, m.id) }.padding(6.dp))
                        }
                    }
                }
                if (efforts.isNotEmpty()) Column(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 12.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(RemoteAI.effortColumnTitle(activeEngine), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = c.muted)
                    Row(Modifier.horizontalScrollCompat(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        efforts.forEach { e ->
                            val on = e.equals(effort, true)
                            Text(RemoteAI.effortDisplayLabel(e, activeEngine), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = if (on) Color.White else c.foreground,
                                modifier = Modifier.clip(CircleShape).background(if (on) c.accent else c.elevated).clickable { onApplyEffort(e) }.padding(horizontal = 12.dp, vertical = 6.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Modifier.horizontalScrollCompat(): Modifier = this.then(Modifier.horizontalScroll(rememberScrollState()))

@Composable
private fun RailButton(selected: Boolean, onClick: () -> Unit, dim: Boolean = false, content: @Composable () -> Unit) {
    val c = Hub.colors
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(if (selected) c.accent.copy(alpha = 0.18f) else Color.Transparent)
            .border(if (selected) 1.dp else 0.dp, if (selected) c.accent.copy(alpha = 0.5f) else Color.Transparent, RoundedCornerShape(10.dp)).clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) { Box(Modifier.then(if (dim) Modifier.background(Color.Transparent) else Modifier)) { content() } }
}
