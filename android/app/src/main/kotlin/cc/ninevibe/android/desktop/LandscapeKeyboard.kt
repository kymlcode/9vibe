package cc.ninevibe.android.desktop

import cc.ninevibe.android.design.ContinuousShape
import android.content.ClipboardManager
import android.content.Context
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.HubColors
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.unit.Dp
import cc.ninevibe.transport.DesktopControls
import cc.ninevibe.transport.Modifier as Key
import kotlinx.coroutines.delay

private enum class Page { Letters, Numbers, Symbols }
private enum class ShiftState { Off, Once, Caps }

private val letterRows = listOf("qwertyuiop", "asdfghjkl", "zxcvbnm").map { r -> r.map { it.toString() } }
private val numberRows = listOf(
    listOf("1", "2", "3", "4", "5", "6", "7", "8", "9", "0"),
    listOf("-", "/", ":", ";", "(", ")", "$", "&", "@", "\""),
    listOf(".", ",", "?", "!", "'", "_", "="))
private val symbolRows = listOf(
    listOf("[", "]", "{", "}", "#", "%", "^", "*", "+", "="),
    listOf("_", "\\", "|", "~", "<", ">", "`", "·", "/", ":"),
    listOf(".", ",", "?", "!", "'", "-", ";"))

/** The colour of an input mode (`activeModeColor`): the accent for pinyin, a gray for English, purple for kana, green for the computer's own method. */
@Composable
private fun modeColor(mode: LandscapeInputMode, c: HubColors) = when (mode) {
    LandscapeInputMode.Pinyin -> c.accent
    LandscapeInputMode.English -> if (c.isLight) Color(0.42f, 0.46f, 0.54f) else Color.White.copy(alpha = 0.28f)
    LandscapeInputMode.Japanese -> VibeSystemColors.purple.of(c.isLight)
    LandscapeInputMode.HostIme -> HostGreen
}

/** Typing through the session's key rules: armed modifiers turn the first character into a shortcut. */
private fun RemoteDesktopModel.typeThrough(text: String, refused: (String) -> Unit) {
    val now = android.os.SystemClock.uptimeMillis() / 1000.0
    for (step in controls.steps(text, now)) when (step) {
        is DesktopControls.Step.Text -> input { typeText(step.text) }
        is DesktopControls.Step.Key -> input { press(step.name) }
        is DesktopControls.Step.Chord -> input { press(step.chord.key, step.chord.modifiers) }
        is DesktopControls.Step.Refused -> refused(step.label)
    }
}

private fun RemoteDesktopModel.pressThrough(name: String, extra: List<Key> = emptyList(), refused: (String) -> Unit) {
    when (val r = controls.resolve(name, extra, android.os.SystemClock.uptimeMillis() / 1000.0)) {
        is DesktopControls.Resolution.Send -> input { press(r.chord.key, r.chord.modifiers) }
        is DesktopControls.Resolution.Refused -> refused(r.label)
        DesktopControls.Resolution.Blocked -> {}
    }
}

/**
 * The keyboard at the side of the picture in landscape, as on the iPhone: no system keyboard, a built-in pinyin and
 * romaji input method, a draft box to edit before sending, quick keys, and a mode that sends raw keys to the
 * computer's own input method.
 */
@Composable
fun LandscapeKeyboard(model: RemoteDesktopModel, modifier: Modifier, onClose: () -> Unit) {
    val context = LocalContext.current
    val view = LocalView.current
    val c = Hub.colors
    val light = c.isLight
    // `specialKeyBackground` and `letterKeyBackground` of the day and night looks.
    val special = if (light) Color(0.82f, 0.84f, 0.88f) else Color.White.copy(alpha = 0.18f)
    val letter = if (light) c.elevated else Color.White.copy(alpha = 0.14f)
    val prefs = remember { context.getSharedPreferences("settings", 0) }
    var mode by remember {
        mutableStateOf(LandscapeInputMode.entries.firstOrNull { it.wire == prefs.getString("landscapeKeyboardInputMode", null) } ?: LandscapeInputMode.Pinyin)
    }
    fun setMode(m: LandscapeInputMode) { mode = m; prefs.edit().putString("landscapeKeyboardInputMode", m.wire).apply() }
    var picker by remember { mutableStateOf(false) }
    var page by remember { mutableStateOf(Page.Letters) }
    var shift by remember { mutableStateOf(ShiftState.Off) }
    var composing by remember { mutableStateOf("") }
    var draft by remember { mutableStateOf("") }
    var editing by remember { mutableStateOf(false) }
    var armed by remember { mutableStateOf(emptyList<Key>()) }
    var pulse by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { while (true) { armed = model.controls.armed(android.os.SystemClock.uptimeMillis() / 1000.0); delay(200) } }
    LaunchedEffect(pulse) { if (pulse) { delay(550); pulse = false } }
    DisposableEffect(Unit) { onDispose { composing = ""; model.controls.handle(DesktopControls.Event.KeyboardHidden) } }
    val zh = LocalConfiguration.current.locales[0].language == "zh"
    val refused: (String) -> Unit = { model.showToast(context.getString(R.string.desktop_not_sent, it)) }
    fun haptic() = view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
    val uppercased = shift != ShiftState.Off || Key.Shift in armed
    val candidates = when {
        composing.isEmpty() -> emptyList()
        mode == LandscapeInputMode.Pinyin -> PinyinIme.candidates(composing, 32)
        mode == LandscapeInputMode.Japanese -> PinyinIme.japaneseCandidates(composing)
        else -> emptyList()
    }
    fun commit(text: String) {
        if (text.isEmpty()) return
        if (editing) draft += text else model.typeThrough(text, refused)
    }
    fun choose(c: PinyinIme.Candidate) {
        commit(c.text)
        composing = composing.drop(minOf(c.consumedChars, composing.length))
    }
    fun flushComposing() {
        if (composing.isEmpty()) return
        commit(candidates.firstOrNull()?.text ?: composing)
        composing = ""
    }
    fun sendDraft(withReturn: Boolean) {
        flushComposing()
        val text = draft
        draft = ""; editing = false
        if (text.isNotEmpty()) model.typeThrough(text, refused)
        if (withReturn) model.pressThrough("enter", refused = refused)
    }
    fun charTap(raw: String) {
        haptic()
        val display = if (page == Page.Letters && uppercased) raw.uppercase() else raw
        try {
            if (armed.isNotEmpty()) { composing = ""; model.typeThrough(display, refused); return }
            if (mode == LandscapeInputMode.HostIme) {
                val c = raw.singleOrNull()
                if (c != null && c.code < 128 && c.isLetterOrDigit()) model.input { press(raw, if (uppercased) listOf(Key.Shift) else emptyList(), raw = true) }
                else model.typeThrough(display, refused)
                return
            }
            if ((mode == LandscapeInputMode.Pinyin || mode == LandscapeInputMode.Japanese) && page == Page.Letters && !uppercased) {
                composing += raw.lowercase(); return
            }
            flushComposing()
            commit(if (mode == LandscapeInputMode.Pinyin && page != Page.Letters) PinyinIme.chinesePunctuation(display) else display)
        } finally {
            if (shift == ShiftState.Once) shift = ShiftState.Off
        }
    }
    fun backspace() {
        haptic()
        when {
            composing.isNotEmpty() -> composing = composing.dropLast(1)
            editing && draft.isNotEmpty() -> draft = draft.dropLast(1)
            else -> if (model.controls.plainBackspace()) model.input { press("backspace") }
        }
    }
    fun space() {
        haptic()
        when {
            composing.isNotEmpty() -> flushComposing()
            mode == LandscapeInputMode.HostIme -> model.input { press("space", raw = true) }
            editing -> draft += " "
            else -> model.typeThrough(" ", refused)
        }
    }
    fun enter() {
        haptic()
        when {
            composing.isNotEmpty() -> { commit(composing); composing = "" }
            draft.isNotEmpty() && mode != LandscapeInputMode.HostIme -> sendDraft(withReturn = true)
            else -> model.pressThrough("enter", refused = refused)
        }
    }
    fun toggle(m: Key) { haptic(); model.controls.toggle(m, android.os.SystemClock.uptimeMillis() / 1000.0); armed = model.controls.armed(android.os.SystemClock.uptimeMillis() / 1000.0) }
    val accent = modeColor(mode, c)
    val keys = KeyColors(special = special, letter = letter, light = light)

    Column(modifier.fillMaxHeight().background(c.surface)
        .drawBehind { drawRect(c.border, Offset.Zero, Size(0.8.dp.toPx(), size.height)) }.testTag("desktop-landscape-keyboard")) {
        // (a) header
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            val pinyin = mode == LandscapeInputMode.Pinyin
            Row(Modifier.background(if (pinyin) c.accent else special, CircleShape)
                .plainClick(label = "Chinese or English") { haptic(); picker = false; flushComposing(); setMode(if (pinyin) LandscapeInputMode.English else LandscapeInputMode.Pinyin) }
                .padding(horizontal = 9.dp, vertical = 4.dp).testTag("landscape-kb-mac-ime"),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Box(Modifier.size(6.dp).background(if (pinyin) Color.White else c.muted, CircleShape))
                Text(if (pinyin) "中文" else "EN", color = if (pinyin) Color.White else c.foreground, style = VibeType.system(11f, FontWeight.Bold))
            }
            val lit = picker || mode != LandscapeInputMode.English
            Row(Modifier.background(if (lit) accent else special, CircleShape)
                .plainClick(label = "Switch input method") { haptic(); picker = !picker }.padding(horizontal = 8.dp, vertical = 4.dp)
                .testTag("landscape-kb-system-ime"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                val ink = if (lit) Color.White else c.foreground
                SfIcon("globe", 11f, ink)
                Text(mode.shortBadge, color = ink, style = VibeType.system(10.5f, FontWeight.Bold))
                SfIcon(if (picker) "chevron.up" else "chevron.down", 8.5f, ink)
            }
            Spacer(Modifier.weight(1f))
            Box(Modifier.size(24.dp).background(special, CircleShape).plainClick(label = "Hide keyboard") { haptic(); composing = ""; onClose() }
                .testTag("landscape-kb-close"), contentAlignment = Alignment.Center) {
                SfIcon("xmark", 11.5f, c.foreground.copy(alpha = 0.85f))
            }
        }
        // (b) inline mode picker
        if (picker) {
            Rule(c)
            Row(Modifier.fillMaxWidth().background(c.elevated.copy(alpha = 0.7f)).padding(horizontal = 8.dp, vertical = 6.dp)
                .testTag("landscape-kb-mode-picker"), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                for ((m, label) in listOf(LandscapeInputMode.Pinyin to "中·拼音", LandscapeInputMode.English to "English",
                    LandscapeInputMode.Japanese to "日·かな", LandscapeInputMode.HostIme to (if (zh) "电脑输入法" else "Computer's input method"))) {
                    val sel = m == mode
                    // The chip of the English mode takes the secondary label colour when chosen (`Color.secondary`).
                    val chip = if (m == LandscapeInputMode.English) ToolsSystem.secondaryLabel(light) else modeColor(m, c)
                    Box(Modifier.weight(1f).background(if (sel) chip else special, ContinuousShape(6.dp))
                        .plainClick { haptic(); flushComposing(); setMode(m); picker = false }.padding(vertical = 5.dp).testTag("landscape-kb-mode-${m.wire}"),
                        contentAlignment = Alignment.Center) {
                        Text(label, color = if (sel) Color.White else c.foreground, style = VibeType.system(10.5f, if (sel) FontWeight.Bold else FontWeight.Medium), maxLines = 1)
                    }
                }
            }
        }
        Rule(c)
        // (c) draft card: it takes the height the strip and the keys leave
        Column(Modifier.fillMaxWidth().weight(1f).padding(horizontal = 8.dp, vertical = 5.dp)) {
            val shape = ContinuousShape(10.dp)
            Column(Modifier.fillMaxWidth().weight(1f).clip(shape).background(c.elevated, shape)
                .border(if (editing) 1.4.dp else 0.9.dp, if (editing) accent.copy(alpha = 0.92f) else c.border, shape)) {
                Box(Modifier.fillMaxWidth().weight(1f).plainClick { editing = true }.verticalScroll(rememberScrollState()).testTag("landscape-kb-input")) {
                    if (draft.isEmpty()) Text(if (zh) mode.placeholderZh else mode.placeholderEn, color = c.muted.copy(alpha = 0.78f),
                        style = VibeType.system(12f), modifier = Modifier.padding(horizontal = 11.dp, vertical = 8.dp))
                    else Text(draft + if (editing) "▏" else "", color = c.foreground, style = VibeType.system(13.5f, mono = true),
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 7.dp))
                }
                Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.75f)))
                val empty = draft.isEmpty() && composing.isEmpty()
                Row(Modifier.fillMaxWidth().background(c.surface.copy(alpha = if (light) 0.55f else 0.45f)).padding(horizontal = 8.dp, vertical = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Action(if (zh) "粘贴" else "Paste", "landscape-kb-paste", special = special, pad = 9.dp, weight = FontWeight.Medium) {
                        haptic()
                        val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
                        clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.let { draft += it; editing = true }
                    }
                    Action(if (zh) "清除" else "Clear", "landscape-kb-clear", enabled = !empty, special = special, pad = 9.dp, weight = FontWeight.Medium) { haptic(); composing = ""; draft = "" }
                    Spacer(Modifier.weight(1f))
                    Action(if (zh) "发送" else "Send", "landscape-kb-send", enabled = !empty, special = special, fill = c.accent, pad = 11.dp, weight = FontWeight.SemiBold) { haptic(); sendDraft(false) }
                    val returnShape = ContinuousShape(6.dp)
                    Box(Modifier.size(width = 28.dp, height = 26.dp).background(if (empty) c.surface else c.accent.copy(alpha = 0.88f), returnShape)
                        .plainClick(enabled = !empty, label = "Return") { haptic(); sendDraft(true) }.testTag("landscape-kb-send-enter"), contentAlignment = Alignment.Center) {
                        SfIcon("return", 11.5f, if (empty) c.muted.copy(alpha = 0.6f) else Color.White)
                    }
                }
            }
        }
        Rule(c)
        // (d) strip: candidates, the computer's input method, or quick keys
        when {
            composing.isNotEmpty() && (mode == LandscapeInputMode.Pinyin || mode == LandscapeInputMode.Japanese) -> {
                Row(Modifier.fillMaxWidth().height(36.dp).background(c.elevated.copy(alpha = 0.85f)).padding(horizontal = 8.dp, vertical = 5.dp)
                    .testTag("landscape-kb-candidates"), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(Modifier.background(accent, ContinuousShape(5.dp)).padding(horizontal = 7.dp, vertical = 3.dp).testTag("landscape-kb-preedit")) {
                        Text(if (mode == LandscapeInputMode.Pinyin) PinyinIme.formattedPreedit(composing) else composing,
                            color = Color.White, style = VibeType.system(11.5f, FontWeight.Bold, mono = true), maxLines = 1)
                    }
                    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                        candidates.forEachIndexed { i, cand ->
                            Box(Modifier.background(if (i == 0) accent.copy(alpha = 0.14f) else special, ContinuousShape(6.dp))
                                .plainClick { haptic(); choose(cand) }.padding(horizontal = 8.dp, vertical = 3.dp).testTag("landscape-kb-cand-$i")) {
                                Text(cand.text, color = if (i == 0) accent else c.foreground,
                                    style = VibeType.system(13.5f, if (i == 0) FontWeight.SemiBold else FontWeight.Normal))
                            }
                        }
                    }
                    Box(Modifier.plainClick(label = "Clear") { haptic(); composing = "" }) { SfIcon("xmark.circle.fill", 14f, c.muted) }
                }
            }
            mode == LandscapeInputMode.HostIme -> Row(Modifier.fillMaxWidth().height(36.dp).padding(horizontal = 8.dp, vertical = 5.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(Modifier.height(26.dp).background(if (pulse) c.accent else HostGreen, ContinuousShape(6.dp))
                    .plainClick { haptic(); pulse = true; model.input { press("space", listOf(Key.Control)) } }
                    .padding(horizontal = 9.dp).testTag("landscape-kb-cycle-mac-ime"), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    SfIcon("globe", 11f, Color.White)
                    Text(if (zh) "切换 Mac 语言" else "Switch Mac language", color = Color.White, style = VibeType.system(11f, FontWeight.SemiBold), maxLines = 1)
                    Text("⌃Space", color = Color.White.copy(alpha = 0.85f), style = VibeType.system(9.5f, FontWeight.Medium, mono = true), maxLines = 1)
                }
                Spacer(Modifier.weight(1f))
                Arrows(model, keys, refused, ::haptic)
            }
            else -> Row(Modifier.fillMaxWidth().height(36.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 8.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                    horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Mini("Esc", keys) { haptic(); model.pressThrough("escape", refused = refused) }
                    Mini("Tab", keys) { haptic(); model.pressThrough("tab", refused = refused) }
                    Mini("Ctrl", keys, Key.Control in armed) { toggle(Key.Control) }
                    Mini("⌘", keys, Key.Command in armed) { toggle(Key.Command) }
                    Mini("⌥", keys, Key.Alt in armed) { toggle(Key.Alt) }
                    Mini("⇧", keys, Key.Shift in armed) { toggle(Key.Shift) }
                    Mini("All+C", keys) { haptic(); model.selectAllAndCopy() }
                    val sc = if (model.controlShortcuts) Key.Control else Key.Command
                    Mini(if (model.controlShortcuts) "⌃V" else "⌘V", keys) { haptic(); model.pressThrough("v", listOf(sc), refused) }
                    Mini("Del", keys) { haptic(); model.pressThrough("delete", refused = refused) }
                }
                Box(Modifier.width(0.8.dp).height(22.dp).background(c.border))
                Box(Modifier.padding(horizontal = 6.dp, vertical = 5.dp)) { Arrows(model, keys, refused, ::haptic) }
            }
        }
        Rule(c)
        // (e) key grid: four rows of 35 points
        val rows = when (page) { Page.Letters -> letterRows; Page.Numbers -> numberRows; Page.Symbols -> symbolRows }
        Column(Modifier.fillMaxWidth().padding(start = 6.dp, end = 6.dp, top = 5.dp, bottom = 7.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(Modifier.fillMaxWidth().height(KEY_HEIGHT), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                rows[0].forEach { CharKey(it, page == Page.Letters && uppercased, keys, ::charTap) }
            }
            Row(Modifier.fillMaxWidth().height(KEY_HEIGHT).padding(horizontal = if (rows[1].size < 10) 14.dp else 0.dp), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                rows[1].forEach { CharKey(it, page == Page.Letters && uppercased, keys, ::charTap) }
            }
            Row(Modifier.fillMaxWidth().height(KEY_HEIGHT), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                if (page == Page.Letters) Special(40.dp, 6.dp, keys, "landscape-kb-shift", active = uppercased, label = "Shift", icon = if (shift == ShiftState.Caps) "capslock.fill" else if (uppercased) "shift.fill" else "shift") {
                    haptic(); shift = when (shift) { ShiftState.Off -> ShiftState.Once; ShiftState.Once -> ShiftState.Caps; ShiftState.Caps -> ShiftState.Off }
                }
                else Special(40.dp, 6.dp, keys, "landscape-kb-page-alt", text = if (page == Page.Numbers) "#+=" else "123", textSize = 11f) {
                    haptic(); page = if (page == Page.Numbers) Page.Symbols else Page.Numbers
                }
                rows[2].forEach { CharKey(it, page == Page.Letters && uppercased, keys, ::charTap) }
                Special(40.dp, 6.dp, keys, "landscape-kb-backspace", label = "Delete", icon = "delete.left") { backspace() }
            }
            Row(Modifier.fillMaxWidth().height(KEY_HEIGHT), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Special(44.dp, 7.dp, keys, "landscape-kb-page-toggle", text = if (page == Page.Letters) "123" else "ABC", textSize = 12f) {
                    haptic(); page = if (page == Page.Letters) Page.Numbers else Page.Letters
                }
                val english = mode == LandscapeInputMode.English
                Row(Modifier.widthIn(min = 50.dp).fillMaxHeight().vibeShadow(keys.shadow, light, ContinuousShape(7.dp))
                    .background(if (english) special else accent, ContinuousShape(7.dp))
                    .plainClick(label = "Switch input method") {
                        haptic(); flushComposing()
                        setMode(LandscapeInputMode.entries[(mode.ordinal + 1) % LandscapeInputMode.entries.size])
                    }.padding(horizontal = 5.dp).testTag("landscape-kb-ime-switch"),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp, Alignment.CenterHorizontally)) {
                    val ink = if (english) c.foreground else Color.White
                    SfIcon("globe", 12f, ink)
                    Text(mode.shortBadge, color = ink, style = VibeType.system(9.5f, FontWeight.Bold), maxLines = 1)
                }
                Box(Modifier.weight(1f).fillMaxHeight().vibeShadow(keys.shadow, light, ContinuousShape(7.dp)).background(letter, ContinuousShape(7.dp))
                    .plainClick { space() }.testTag("landscape-kb-space"), contentAlignment = Alignment.Center) {
                    Text(candidates.firstOrNull()?.text ?: mode.spaceLabel, color = c.foreground.copy(alpha = 0.92f), style = VibeType.system(11.5f, FontWeight.Medium), maxLines = 1)
                }
                Box(Modifier.width(60.dp).fillMaxHeight().background(c.accent, ContinuousShape(7.dp)).plainClick { enter() }
                    .testTag("landscape-kb-return"), contentAlignment = Alignment.Center) {
                    Text(if (zh) "换行" else "Return", color = Color.White, style = VibeType.system(12f, FontWeight.SemiBold))
                }
            }
        }
    }
}

private val KEY_HEIGHT = 35.dp
private val HostGreen = Color(0.14f, 0.64f, 0.42f)

/** The colours the keys share: the secondary key fill and the letter key fill of the day and night looks. */
private class KeyColors(val special: Color, val letter: Color, val light: Boolean) {
    val shadow = VibeShadowSpec(Color.Black.copy(alpha = 0.14f), Color.Transparent, 0.5.dp, y = 1.dp)
}

/** A `Divider().overlay(theme.swiftUIBorder)`. */
@Composable
private fun Rule(c: cc.ninevibe.android.ui.HubColors) {
    Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
}

@Composable
private fun Arrows(model: RemoteDesktopModel, keys: KeyColors, refused: (String) -> Unit, haptic: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.testTag("landscape-kb-arrow-pad"), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        for ((symbol, name) in listOf("arrow.left" to "left", "arrow.up" to "up", "arrow.down" to "down", "arrow.right" to "right")) {
            Box(Modifier.size(width = 28.dp, height = 26.dp).background(keys.special, ContinuousShape(6.dp))
                .plainClick(label = name) { haptic(); model.pressThrough(name, refused = refused) }.testTag("landscape-kb-arrow-$name"), contentAlignment = Alignment.Center) {
                SfIcon(symbol, 11.5f, c.foreground)
            }
        }
    }
}

/** `miniCap`: 11.5 semibold, at least 30 by 26, radius 6. */
@Composable
private fun Mini(label: String, keys: KeyColors, active: Boolean = false, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.widthIn(min = 30.dp).heightIn(min = 26.dp).background(if (active) c.accent else keys.special, ContinuousShape(6.dp))
        .plainClick(onClick = onClick).padding(horizontal = 8.dp), contentAlignment = Alignment.Center) {
        Text(label, color = if (active) Color.White else c.foreground, style = VibeType.system(11.5f, FontWeight.SemiBold), maxLines = 1)
    }
}

/** A text button of the draft card's action bar: 26 high, radius 6; disabled it sits flat on the surface colour. */
@Composable
private fun Action(label: String, tag: String, special: Color, enabled: Boolean = true, fill: Color? = null, pad: Dp, weight: FontWeight, onClick: () -> Unit) {
    val c = Hub.colors
    val background = when { !enabled -> c.surface; fill != null -> fill; else -> special }
    val ink = when {
        !enabled -> c.muted.copy(alpha = if (fill != null) 0.6f else 0.5f)
        fill != null -> Color.White
        else -> c.foreground
    }
    Box(Modifier.height(26.dp).background(background, ContinuousShape(6.dp)).plainClick(enabled = enabled, onClick = onClick)
        .padding(horizontal = pad).testTag(tag), contentAlignment = Alignment.Center) {
        Text(label, color = ink, style = VibeType.system(11.5f, weight), maxLines = 1)
    }
}

@Composable
private fun RowScope.CharKey(raw: String, upper: Boolean, keys: KeyColors, onTap: (String) -> Unit) {
    val shape = ContinuousShape(6.dp)
    Box(Modifier.weight(1f).fillMaxHeight().vibeShadow(keys.shadow, keys.light, shape).background(keys.letter, shape)
        .plainClick { onTap(raw) }.testTag("landscape-kb-key-$raw"), contentAlignment = Alignment.Center) {
        Text(if (upper) raw.uppercase() else raw, color = Hub.colors.foreground, style = VibeType.system(15f, FontWeight.Medium))
    }
}

/** A function key of the grid (shift, delete, the page keys): a fixed [width], filled with the secondary key colour or the accent. */
@Composable
private fun Special(width: Dp, radius: Dp, keys: KeyColors, tag: String, active: Boolean = false, text: String? = null, textSize: Float = 12f, icon: String? = null, label: String? = null, onClick: () -> Unit) {
    val c = Hub.colors
    val shape = ContinuousShape(radius)
    val ink = if (active) Color.White else c.foreground
    Box(Modifier.width(width).fillMaxHeight().vibeShadow(keys.shadow, keys.light, shape).background(if (active) c.accent else keys.special, shape)
        .plainClick(label = label, onClick = onClick).testTag(tag), contentAlignment = Alignment.Center) {
        if (icon != null) SfIcon(icon, 13.5f, ink) else Text(text.orEmpty(), color = ink, style = VibeType.system(textSize, FontWeight.SemiBold), maxLines = 1)
    }
}
