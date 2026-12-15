package cc.ninevibe.android.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Brush
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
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
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.R
import cc.ninevibe.android.account.LegalDocument
import cc.ninevibe.android.account.LegalSheet
import cc.ninevibe.android.look.AppLanguages
import cc.ninevibe.android.look.LookSettings
import cc.ninevibe.android.look.TerminalTheme
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.Hub

internal fun argb(rgb: Int): Color = Color(rgb or 0xFF000000.toInt())

/** Settings, Language (the iPhone's language pane): "System" follows the phone, a pick applies at once. Each language is named in itself. */
@Composable
internal fun LanguagePane(model: AppModel) {
    val language = model.language
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 44.dp)) {
        SettingsSection {
            LanguageOption(language.choice == null, { language.pick(null) }) {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(stringResource(R.string.st_system), fontSize = 16.sp, color = Hub.colors.foreground)
                    language.systemName?.let { Text(it, fontSize = 13.sp, color = Hub.colors.muted) }
                }
            }
            AppLanguages.all.forEach { item ->
                SettingsDivider(16.dp)
                LanguageOption(language.choice == item.id, { language.pick(item.id) }) { Text(item.name, fontSize = 16.sp, color = Hub.colors.foreground) }
            }
        }
    }
}

@Composable
private fun LanguageOption(selected: Boolean, onClick: () -> Unit, label: @Composable () -> Unit) {
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().defaultMinSize(minHeight = 52.dp).clickable(onClick = onClick).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.weight(1f)) { label() }
        if (selected) Icon(Icons.Default.Check, null, tint = c.accent, modifier = Modifier.size(18.dp))
    }
}

/** Settings, Terminal font: a live preview, then the size with minus, slider, plus and the quick sizes. */
@Composable
internal fun FontPane(look: LookSettings) {
    val c = Hub.colors
    val term = look.activeTheme
    val keep = look.preserveNativeCliColors
    val fg = argb(term.effectiveForeground(keep))
    fun ansi(i: Int) = argb(term.previewColor(i, keep))
    val haptics = LocalHapticFeedback.current
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 44.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).border(0.8.dp, c.border.copy(alpha = 0.65f), RoundedCornerShape(24.dp))) {
            Row(Modifier.fillMaxWidth().background(argb(term.surface)).padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                listOf(1, 3, 2).forEach { Box(Modifier.size(9.dp).clip(CircleShape).background(ansi(it))) }
                Box(Modifier.weight(1f))
                Text("${term.name} · ${look.fontSize} pt", fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = argb(term.muted))
            }
            val size = look.fontSize.sp
            Column(Modifier.fillMaxWidth().defaultMinSize(minHeight = 168.dp).background(argb(term.background)).padding(14.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                fun line(vararg parts: Pair<String, Color>): AnnotatedString = buildAnnotatedString { parts.forEach { (t, col) -> withStyle(SpanStyle(color = col)) { append(t) } } }
                val mono = FontFamily.Monospace
                Text(line("~/remotecoding " to ansi(6), "$ " to ansi(2), "git status -sb" to fg), fontSize = size, fontFamily = mono)
                Text(line("## " to argb(term.muted), "main...origin/main" to ansi(4)), fontSize = size, fontFamily = mono)
                Text(line(" M " to ansi(3), "TerminalHost.kt" to fg), fontSize = size, fontFamily = mono)
                Text(line("fun " to ansi(5), "render" to ansi(4), "(size: " to fg, "${look.fontSize}" to ansi(3), ")" to fg), fontSize = size, fontFamily = mono)
                Text(line("✓ " to ansi(2), "中文与 English 等宽预览 123456" to fg), fontSize = size, fontFamily = mono)
            }
        }
        SettingsSection(title = stringResource(R.string.st_font_size_section)) {
            Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.st_terminal_font_size), Modifier.weight(1f), fontSize = 16.sp, color = c.foreground)
                    Text("${look.fontSize} pt", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = c.accent)
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    val canLess = look.fontSize > LookSettings.MIN_FONT_SIZE
                    val canMore = look.fontSize < LookSettings.MAX_FONT_SIZE
                    Icon(Icons.Default.Remove, null, tint = if (canLess) c.foreground else c.muted, modifier = Modifier.size(28.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).clickable(enabled = canLess) { look.chooseFontSize(look.fontSize - 1) }.padding(4.dp))
                    Slider(
                        look.fontSize.toFloat(), { look.chooseFontSize(Math.round(it)) }, Modifier.weight(1f),
                        valueRange = LookSettings.MIN_FONT_SIZE.toFloat()..LookSettings.MAX_FONT_SIZE.toFloat(), steps = LookSettings.MAX_FONT_SIZE - LookSettings.MIN_FONT_SIZE - 1,
                        colors = SliderDefaults.colors(thumbColor = c.accent, activeTrackColor = c.accent),
                    )
                    Icon(Icons.Default.Add, null, tint = if (canMore) c.foreground else c.muted, modifier = Modifier.size(28.dp).clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).clickable(enabled = canMore) { look.chooseFontSize(look.fontSize + 1) }.padding(4.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LookSettings.FONT_PRESETS.forEach { preset ->
                        val active = look.fontSize == preset
                        Box(
                            Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(if (active) c.accent else c.background)
                                .clickable { haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove); look.chooseFontSize(preset) }.padding(vertical = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) { Text("$preset", fontSize = 12.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium, color = if (active) Color.White else c.foreground) }
                    }
                }
            }
        }
    }
}

/** Settings, About: the name, the version, the terminal themes and the legal texts. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AboutPane(look: LookSettings) {
    val c = Hub.colors
    var legal by remember { mutableStateOf<LegalDocument?>(null) }
    var licences by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 44.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        Column(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.app_name), fontSize = 30.sp, fontWeight = FontWeight.Bold, color = c.foreground)
            Text(stringResource(R.string.ab_tagline), fontSize = 13.sp, fontWeight = FontWeight.Medium, color = c.muted)
        }
        SettingsSection(title = stringResource(R.string.ab_app)) {
            SettingsRow(Icons.Default.Info, stringResource(R.string.ab_version), detail = BuildConfig.VERSION_NAME, showChevron = false)
            SettingsDivider()
            SettingsRow(Icons.Default.Brush, stringResource(R.string.ab_terminal_themes), detail = "${look.activeTheme.name} (${TerminalTheme.catalog.size})", showChevron = false)
            SettingsDivider()
            SettingsRow(Icons.Default.TextFields, stringResource(R.string.ap_font_size), detail = "${look.fontSize} pt", showChevron = false)
        }
        SettingsSection(title = stringResource(R.string.ab_legal)) {
            SettingsRow(Icons.Default.Description, stringResource(R.string.ac_terms), onClick = { legal = LegalDocument.Terms })
            SettingsDivider()
            SettingsRow(Icons.Default.Lock, stringResource(R.string.ac_privacy), onClick = { legal = LegalDocument.Privacy })
            SettingsDivider()
            SettingsRow(Icons.Default.Code, stringResource(R.string.ab_licenses), onClick = { licences = true })
        }
    }
    legal?.let { doc -> ModalBottomSheet(onDismissRequest = { legal = null }, containerColor = c.background) { LegalSheet(doc, c) { legal = null } } }
    if (licences) ModalBottomSheet(onDismissRequest = { licences = false }, containerColor = c.background) { LicensesSheet { licences = false } }
}

/** The text of every bundled library's licence (`assets/licenses/NOTICE.txt`, from docs/legal.md section 4), in blocks so a long text scrolls without laying it all out at once. */
@Composable
private fun LicensesSheet(close: () -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    var blocks by remember { mutableStateOf<List<String>>(emptyList()) }
    LaunchedEffect(Unit) {
        blocks = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            context.assets.open("licenses/NOTICE.txt").bufferedReader().use { it.readText() }.split("\n\n").filter { it.isNotBlank() }
        }
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(bottom = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.ab_licenses), Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
            Text(stringResource(R.string.ac_done), fontSize = 15.sp, fontWeight = FontWeight.Medium, color = c.accent, modifier = Modifier.clickable(onClick = close).padding(8.dp))
        }
        LazyColumn(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(blocks) { Text(it, fontSize = 10.sp, lineHeight = 14.sp, fontFamily = FontFamily.Monospace, color = c.muted) }
        }
    }
}
