package cc.ninevibe.android.desktop

import cc.ninevibe.android.design.ContinuousShape
import android.content.ClipboardManager
import android.content.Context
import android.view.HapticFeedbackConstants
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.transport.DesktopControls
import cc.ninevibe.transport.Modifier as Key
import kotlinx.coroutines.delay

private val KSurface = Color(0xFF17191E)
private val KElevated = Color(0xFF23262D)
private val KBorder = Color(0xFF33363E)
private val KForeground = Color(0xFFE8EAEE)
private val KMuted = Color(0xFF8A8F99)
private val KAccent = Color(0xFF4C8DFF)
private val KSpecial = Color.White.copy(alpha = 0.18f)
private val KLetter = Color.White.copy(alpha = 0.14f)
private val KGreen = Color(0.14f, 0.64f, 0.42f)
private val KGrey = Color.White.copy(alpha = 0.28f)
private val KPurple = Color(0xFFAF52DE)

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

private fun modeColor(mode: LandscapeInputMode) = when (mode) {
    LandscapeInputMode.Pinyin -> KAccent
    LandscapeInputMode.English -> KGrey
    LandscapeInputMode.Japanese -> KPurple
    LandscapeInputMode.HostIme -> KGreen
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
    val accent = modeColor(mode)

    Column(modifier.fillMaxHeight().background(KSurface).border(0.8.dp, KBorder).testTag("desktop-landscape-keyboard")) {
        // (a) header
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically) {
            val pinyin = mode == LandscapeInputMode.Pinyin
            Row(Modifier.background(if (pinyin) KAccent else KSpecial, RoundedCornerShape(50))
                .clickable { haptic(); flushComposing(); setMode(if (pinyin) LandscapeInputMode.English else LandscapeInputMode.Pinyin) }
                .padding(horizontal = 9.dp, vertical = 4.dp).testTag("landscape-kb-mac-ime").semantics { contentDescription = "Chinese or English" },
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(6.dp).background(if (pinyin) Color.White else KMuted, CircleShape))
                Text(if (pinyin) " 中文" else " EN", color = if (pinyin) Color.White else KForeground, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
            }
            Row(Modifier.background(if (picker || mode != LandscapeInputMode.English) accent else KSpecial, RoundedCornerShape(50))
                .clickable { haptic(); picker = !picker }.padding(horizontal = 8.dp, vertical = 4.dp)
                .testTag("landscape-kb-system-ime").semantics { contentDescription = "Switch input method" }) {
                Text("🌐 ${mode.shortBadge} ${if (picker) "▴" else "▾"}", color = Color.White, fontSize = 10.5.sp, fontWeight = FontWeight.Bold)
            }
            Spacer(Modifier.weight(1f))
            Box(Modifier.size(24.dp).background(KSpecial, CircleShape).clickable { composing = ""; onClose() }
                .testTag("landscape-kb-close").semantics { contentDescription = "Hide keyboard" }, contentAlignment = Alignment.Center) {
                Text("✕", color = KForeground, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        // (b) inline mode picker
        if (picker) Row(Modifier.fillMaxWidth().background(KElevated.copy(alpha = 0.7f)).padding(horizontal = 8.dp, vertical = 6.dp)
            .testTag("landscape-kb-mode-picker"), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for ((m, label) in listOf(LandscapeInputMode.Pinyin to "中·拼音", LandscapeInputMode.English to "English",
                LandscapeInputMode.Japanese to "日·かな", LandscapeInputMode.HostIme to (if (zh) "电脑输入法" else "Computer's input method"))) {
                val sel = m == mode
                Box(Modifier.weight(1f).background(if (sel) modeColor(m) else KSpecial, ContinuousShape(6.dp))
                    .clickable { haptic(); flushComposing(); setMode(m); picker = false }.padding(vertical = 5.dp).testTag("landscape-kb-mode-${m.wire}"),
                    contentAlignment = Alignment.Center) {
                    Text(label, color = if (sel) Color.White else KForeground, fontSize = 10.5.sp,
                        fontWeight = if (sel) FontWeight.Bold else FontWeight.Medium, maxLines = 1)
                }
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = KBorder)
        // (c) draft card
        Column(Modifier.fillMaxWidth().padding(8.dp).background(KElevated, ContinuousShape(10.dp))
            .border(if (editing) 1.4.dp else 0.9.dp, if (editing) accent.copy(alpha = 0.92f) else KBorder, ContinuousShape(10.dp))) {
            Box(Modifier.fillMaxWidth().heightIn(min = 44.dp, max = 72.dp).clickable { editing = true }
                .verticalScroll(rememberScrollState()).padding(horizontal = 11.dp, vertical = 8.dp).testTag("landscape-kb-input")) {
                if (draft.isEmpty()) Text(if (zh) mode.placeholderZh else mode.placeholderEn, color = KMuted.copy(alpha = 0.78f), fontSize = 12.sp)
                else Text(draft + if (editing) "▏" else "", color = KForeground, fontSize = 13.5.sp, fontFamily = FontFamily.Monospace)
            }
            Row(Modifier.fillMaxWidth().background(KSurface.copy(alpha = 0.45f)).padding(horizontal = 8.dp, vertical = 5.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Action(if (zh) "粘贴" else "Paste", "landscape-kb-paste") {
                    val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
                    clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()?.let { draft += it; editing = true }
                }
                Action(if (zh) "清除" else "Clear", "landscape-kb-clear", enabled = draft.isNotEmpty()) { draft = "" }
                Spacer(Modifier.weight(1f))
                Action(if (zh) "发送" else "Send", "landscape-kb-send", enabled = draft.isNotEmpty(), fill = KAccent) { sendDraft(false) }
                Action("⏎", "landscape-kb-send-enter", enabled = draft.isNotEmpty()) { sendDraft(true) }
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = KBorder)
        // (d) strip: candidates, the computer's input method, or quick keys
        Row(Modifier.fillMaxWidth().height(36.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            when {
                composing.isNotEmpty() && (mode == LandscapeInputMode.Pinyin || mode == LandscapeInputMode.Japanese) -> {
                    Box(Modifier.background(accent, ContinuousShape(5.dp)).padding(horizontal = 6.dp, vertical = 3.dp).testTag("landscape-kb-preedit")) {
                        Text(if (mode == LandscapeInputMode.Pinyin) PinyinIme.formattedPreedit(composing) else composing,
                            color = Color.White, fontSize = 11.5.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace)
                    }
                    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        candidates.forEachIndexed { i, c ->
                            Box(Modifier.background(if (i == 0) accent.copy(alpha = 0.14f) else KSpecial, ContinuousShape(5.dp))
                                .clickable { haptic(); choose(c) }.padding(horizontal = 8.dp, vertical = 4.dp).testTag("landscape-kb-cand-$i")) {
                                Text(c.text, color = if (i == 0) accent else KForeground, fontSize = 13.5.sp,
                                    fontWeight = if (i == 0) FontWeight.SemiBold else FontWeight.Normal)
                            }
                        }
                    }
                    Text("⊗", color = KMuted, fontSize = 14.sp, modifier = Modifier.clickable { composing = "" }.semantics { contentDescription = "Clear" })
                }
                mode == LandscapeInputMode.HostIme -> {
                    Row(Modifier.weight(1f).background(if (pulse) KAccent else KGreen, ContinuousShape(6.dp))
                        .clickable { haptic(); pulse = true; model.input { press("space", listOf(Key.Control)) } }
                        .padding(horizontal = 8.dp, vertical = 4.dp).testTag("landscape-kb-cycle-mac-ime"), verticalAlignment = Alignment.CenterVertically) {
                        Text("🌐 " + (if (zh) "切换 Mac 语言" else "Switch Mac language"), color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                        Text("  ⌃Space", color = Color.White, fontSize = 9.5.sp, fontFamily = FontFamily.Monospace)
                    }
                    Arrows(model, refused, ::haptic)
                }
                else -> {
                    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Mini("Esc") { haptic(); model.pressThrough("escape", refused = refused) }
                        Mini("Tab") { haptic(); model.pressThrough("tab", refused = refused) }
                        Mini("Ctrl", Key.Control in armed) { toggle(Key.Control) }
                        Mini("⌘", Key.Command in armed) { toggle(Key.Command) }
                        Mini("⌥", Key.Alt in armed) { toggle(Key.Alt) }
                        Mini("⇧", Key.Shift in armed) { toggle(Key.Shift) }
                        Mini("All+C") { haptic(); model.selectAllAndCopy() }
                        val sc = if (model.controlShortcuts) Key.Control else Key.Command
                        Mini(if (model.controlShortcuts) "⌃V" else "⌘V") { haptic(); model.pressThrough("v", listOf(sc), refused) }
                        Mini("Del") { haptic(); model.pressThrough("delete", refused = refused) }
                    }
                    Box(Modifier.width(0.8.dp).height(22.dp).background(KBorder))
                    Arrows(model, refused, ::haptic)
                }
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = KBorder)
        // (e) key grid
        val rows = when (page) { Page.Letters -> letterRows; Page.Numbers -> numberRows; Page.Symbols -> symbolRows }
        Column(Modifier.fillMaxWidth().weight(1f).padding(start = 6.dp, end = 6.dp, top = 5.dp, bottom = 7.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                rows[0].forEach { CharKey(it, page == Page.Letters && uppercased, ::charTap) }
            }
            Row(Modifier.fillMaxWidth().weight(1f).padding(horizontal = if (page == Page.Letters) 14.dp else 0.dp),
                horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                rows[1].forEach { CharKey(it, page == Page.Letters && uppercased, ::charTap) }
            }
            Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                if (page == Page.Letters) Special(if (shift == ShiftState.Caps) "⇪" else if (shift == ShiftState.Once) "⬆" else "⇧", 40, "landscape-kb-shift",
                    active = shift != ShiftState.Off) {
                    haptic(); shift = when (shift) { ShiftState.Off -> ShiftState.Once; ShiftState.Once -> ShiftState.Caps; ShiftState.Caps -> ShiftState.Off }
                }
                else Special(if (page == Page.Numbers) "#+=" else "123", 40, "landscape-kb-page-alt") {
                    haptic(); page = if (page == Page.Numbers) Page.Symbols else Page.Numbers
                }
                rows[2].forEach { CharKey(it, page == Page.Letters && uppercased, ::charTap) }
                Special("⌫", 40, "landscape-kb-backspace") { backspace() }
            }
            Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Special(if (page == Page.Letters) "123" else "ABC", 44, "landscape-kb-page-toggle") {
                    haptic(); page = if (page == Page.Letters) Page.Numbers else Page.Letters
                }
                Special("🌐 ${mode.shortBadge}", 56, "landscape-kb-ime-switch") {
                    haptic(); flushComposing()
                    setMode(LandscapeInputMode.entries[(mode.ordinal + 1) % LandscapeInputMode.entries.size])
                }
                Box(Modifier.weight(1f).fillMaxHeight().background(KLetter, ContinuousShape(6.dp)).clickable { space() }
                    .testTag("landscape-kb-space"), contentAlignment = Alignment.Center) {
                    Text(candidates.firstOrNull()?.text ?: mode.spaceLabel, color = KForeground, fontSize = 12.sp, maxLines = 1)
                }
                Box(Modifier.width(60.dp).fillMaxHeight().background(KAccent, ContinuousShape(7.dp)).clickable { enter() }
                    .testTag("landscape-kb-return"), contentAlignment = Alignment.Center) {
                    Text(if (zh) "换行" else "Return", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun Arrows(model: RemoteDesktopModel, refused: (String) -> Unit, haptic: () -> Unit) {
    Row(Modifier.testTag("landscape-kb-arrow-pad"), horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        for ((glyph, name) in listOf("←" to "left", "↑" to "up", "↓" to "down", "→" to "right")) {
            Box(Modifier.size(width = 28.dp, height = 26.dp).background(KSpecial, ContinuousShape(6.dp))
                .clickable { haptic(); model.pressThrough(name, refused = refused) }.testTag("landscape-kb-arrow-$name")
                .semantics { contentDescription = name }, contentAlignment = Alignment.Center) {
                Text(glyph, color = KForeground, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@Composable
private fun Mini(label: String, active: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.widthIn(min = 30.dp).height(26.dp).background(if (active) KAccent else KSpecial, ContinuousShape(6.dp))
        .clickable(onClick = onClick).padding(horizontal = 8.dp), contentAlignment = Alignment.Center) {
        Text(label, color = if (active) Color.White else KForeground, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
private fun Action(label: String, tag: String, enabled: Boolean = true, fill: Color = KSpecial, onClick: () -> Unit) {
    Box(Modifier.height(26.dp).background(fill.copy(alpha = if (enabled) fill.alpha else fill.alpha * 0.4f), ContinuousShape(6.dp))
        .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 10.dp).testTag(tag), contentAlignment = Alignment.Center) {
        Text(label, color = (if (fill == KSpecial) KForeground else Color.White).copy(alpha = if (enabled) 1f else 0.45f),
            fontSize = 11.5.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun RowScope.CharKey(raw: String, upper: Boolean, onTap: (String) -> Unit) {
    Box(Modifier.weight(1f).fillMaxHeight().background(KLetter, ContinuousShape(6.dp)).clickable { onTap(raw) }
        .testTag("landscape-kb-key-$raw"), contentAlignment = Alignment.Center) {
        Text(if (upper) raw.uppercase() else raw, color = KForeground, fontSize = 15.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun Special(label: String, width: Int, tag: String, active: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.widthIn(min = width.dp).fillMaxHeight().background(if (active) KAccent else KSpecial, ContinuousShape(7.dp))
        .clickable(onClick = onClick).padding(horizontal = 4.dp).testTag(tag), contentAlignment = Alignment.Center) {
        Text(label, color = if (active) Color.White else KForeground, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
