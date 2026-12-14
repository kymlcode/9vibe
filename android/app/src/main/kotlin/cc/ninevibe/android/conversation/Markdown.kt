package cc.ninevibe.android.conversation

import android.graphics.Color as AColor
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.method.LinkMovementMethod
import android.text.style.BackgroundColorSpan
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.text.style.URLSpan
import android.view.ActionMode
import android.view.Menu
import android.view.MenuItem
import android.view.View
import android.widget.TextView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView

/** A piece of a message: text (with inline markup) or a fenced code block. */
sealed class MdBlock {
    data class Text(val source: String) : MdBlock()
    data class Code(val language: String, val code: String) : MdBlock()
}

object Markdown {
    private val cache = object : LinkedHashMap<String, List<MdBlock>>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, List<MdBlock>>?) = size > 200
    }

    /** Splits a message into text and fenced code blocks (cached: a long conversation is parsed once). */
    fun blocks(text: String): List<MdBlock> = synchronized(cache) { cache.getOrPut(text) { split(text) } }

    internal fun split(text: String): List<MdBlock> {
        val out = ArrayList<MdBlock>()
        val buf = StringBuilder()
        var inCode = false
        var lang = ""
        var fence = ""
        val code = StringBuilder()
        fun flushText() { val t = buf.toString().trim('\n'); if (t.isNotBlank()) out.add(MdBlock.Text(t)); buf.setLength(0) }
        for (line in text.split("\n")) {
            val trimmed = line.trimStart()
            if (!inCode && (trimmed.startsWith("```") || trimmed.startsWith("~~~"))) {
                flushText()
                inCode = true; fence = trimmed.take(3); lang = trimmed.drop(3).trim(); code.setLength(0)
            } else if (inCode && trimmed.startsWith(fence) && trimmed.drop(3).isBlank()) {
                out.add(MdBlock.Code(lang, code.toString().trimEnd('\n'))); inCode = false
            } else if (inCode) {
                code.append(line).append('\n')
            } else buf.append(line).append('\n')
        }
        if (inCode) out.add(MdBlock.Code(lang, code.toString().trimEnd('\n')))
        flushText()
        return out
    }

    private val inline = Regex("`([^`\n]+)`|\\*\\*([^*\n]+)\\*\\*|__([^_\n]+)__|\\[([^\\]\n]+)\\]\\((https?://[^)\\s]+)\\)|(?<![\\w*])\\*([^*\n]+)\\*(?![\\w*])|(?<![\\w_])_([^_\n]+)_(?![\\w_])|(https?://[^\\s)<>]+)")

    /** Markdown as a styled string (headings, lists, quotes, bold, italic, code, links) for the selectable text view. */
    fun spannable(source: String, codeBackground: Int, linkColor: Int, mutedColor: Int): CharSequence {
        val out = SpannableStringBuilder()
        val lines = source.split("\n")
        for ((i, raw) in lines.withIndex()) {
            var line = raw
            var headingLevel = 0
            var quote = false
            val h = Regex("^(#{1,6})\\s+(.*)$").find(line)
            if (h != null) { headingLevel = h.groupValues[1].length; line = h.groupValues[2] }
            else if (Regex("^\\s*([-*+])\\s+").containsMatchIn(line)) line = line.replace(Regex("^(\\s*)[-*+]\\s+"), "$1•  ")
            else if (line.startsWith(">")) { quote = true; line = "▎ " + line.removePrefix(">").trimStart() }
            else if (Regex("^\\s*([-*_])(\\s*\\1){2,}\\s*$").matches(line)) line = "────────"
            val start = out.length
            appendInline(out, line, codeBackground, linkColor)
            if (headingLevel > 0) {
                out.setSpan(StyleSpan(Typeface.BOLD), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                val size = when (headingLevel) { 1 -> 1.3f; 2 -> 1.18f; 3 -> 1.08f; else -> 1.0f }
                out.setSpan(RelativeSizeSpan(size), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            if (quote) {
                out.setSpan(StyleSpan(Typeface.ITALIC), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                out.setSpan(ForegroundColorSpan(mutedColor), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            if (i < lines.lastIndex) out.append('\n')
        }
        return out
    }

    private fun appendInline(out: SpannableStringBuilder, text: String, codeBackground: Int, linkColor: Int) {
        var pos = 0
        for (m in inline.findAll(text)) {
            if (m.range.first > pos) out.append(text, pos, m.range.first)
            val start = out.length
            val g = m.groupValues
            when {
                g[1].isNotEmpty() -> {
                    out.append(g[1])
                    out.setSpan(TypefaceSpan("monospace"), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(BackgroundColorSpan(codeBackground), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                g[2].isNotEmpty() || g[3].isNotEmpty() -> {
                    out.append(g[2].ifEmpty { g[3] })
                    out.setSpan(StyleSpan(Typeface.BOLD), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                g[4].isNotEmpty() -> {
                    out.append(g[4])
                    out.setSpan(URLSpan(g[5]), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(ForegroundColorSpan(linkColor), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                g[6].isNotEmpty() || g[7].isNotEmpty() -> {
                    out.append(g[6].ifEmpty { g[7] })
                    out.setSpan(StyleSpan(Typeface.ITALIC), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
                else -> {
                    out.append(g[8])
                    out.setSpan(URLSpan(g[8]), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    out.setSpan(ForegroundColorSpan(linkColor), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            }
            pos = m.range.last + 1
        }
        if (pos < text.length) out.append(text, pos, text.length)
    }
}

/** A quote the person selected in a message: its text and where in the rendered block it was. */
class Selection(val text: String, val start: Int, val length: Int, val prefix: String, val suffix: String)

/**
 * Text the person can select with the system handles. With [onCite] the selection menu gets a "Cite" entry that hands over the
 * exact selected substring (the iPhone's `IOSSelectableTextView`).
 */
@Composable
fun SelectableText(
    text: CharSequence,
    color: Color,
    sizeSp: Float,
    modifier: Modifier = Modifier,
    monospace: Boolean = false,
    lineSpacingExtra: Float = 3f,
    citeLabel: String? = null,
    onCite: ((Selection) -> Unit)? = null,
    highlight: Boolean = false,
) {
    val cite by androidx.compose.runtime.rememberUpdatedState(onCite)
    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            TextView(ctx).apply {
                setTextIsSelectable(true)
                movementMethod = LinkMovementMethod.getInstance()
                includeFontPadding = false
                setLineSpacing(lineSpacingExtra * ctx.resources.displayMetrics.density, 1f)
                if (citeLabel != null) customSelectionActionModeCallback = object : ActionMode.Callback {
                    override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean { menu.add(Menu.NONE, CITE_ID, 0, citeLabel); return true }
                    override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = false
                    override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
                        if (item.itemId != CITE_ID) return false
                        val s = selectionStart.coerceAtLeast(0); val e = selectionEnd.coerceAtLeast(0)
                        val lo = minOf(s, e); val hi = maxOf(s, e)
                        val full = this@apply.text.toString()
                        if (hi > lo) cite?.invoke(Selection(full.substring(lo, hi), lo, hi - lo, full.substring(maxOf(0, lo - 40), lo), full.substring(hi, minOf(full.length, hi + 40))))
                        mode.finish()
                        return true
                    }
                    override fun onDestroyActionMode(mode: ActionMode) {}
                }
            }
        },
        update = { tv ->
            if (tv.tag !== text) { tv.text = text; tv.tag = text }
            tv.setTextColor(color.toArgb())
            tv.textSize = sizeSp
            tv.typeface = if (monospace) Typeface.MONOSPACE else Typeface.DEFAULT
            tv.setLinkTextColor(color.toArgb())
            tv.setBackgroundColor(if (highlight) AColor.argb(60, 255, 214, 10) else AColor.TRANSPARENT)
            tv.visibility = View.VISIBLE
        },
    )
}

private const val CITE_ID = 0x9C17E
