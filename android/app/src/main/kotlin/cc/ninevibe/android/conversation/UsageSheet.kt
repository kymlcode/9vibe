package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.VibeType
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Autorenew
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.AgentBrand
import cc.ninevibe.transport.RemoteUsage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sqrt

private enum class Window(val days: Int) { Day(1), Week(7), Month(30), All(3650) }
private enum class Breakdown { Model, Time }

/** The iPhone's text styles for one number: caption, caption2 and subheadline from the Dynamic Type table, the rest as `.system(size:)`. */
private fun us(size: Float, weight: FontWeight = FontWeight.Normal, tab: Boolean = false, mono: Boolean = false): TextStyle {
    val base = if (mono) VibeType.system(size, weight, true) else when (size) {
        12f -> VibeType.caption; 11f -> VibeType.caption2; 15f -> VibeType.subheadline; else -> VibeType.system(size)
    }.copy(fontWeight = weight)
    return if (tab) base.copy(fontFeatureSettings = "tnum") else base
}

/**
 * Cost and tokens of the AI agents on a computer (`usage:get`) and the computer's runtime (version, PTY daemon, Artifact MCP
 * switch, restart): the iPhone's `QuotaDashboardSheet`. Hero totals per agent, a smooth area chart per agent, totals,
 * the cost or token share bar, a breakdown by model or by day.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun UsageSheet(model: AppModel, computerId: String, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val connected = model.computers.filter { model.session(it.id)?.phase == Phase.Connected }
    var selected by remember { mutableStateOf(computerId) }
    val session = model.session(selected) ?: model.session(computerId)
    var window by remember { mutableStateOf(Window.Week) }
    var tokens by remember { mutableStateOf(false) }
    var breakdown by remember { mutableStateOf(Breakdown.Model) }
    var summary by remember { mutableStateOf<RemoteUsage.Summary?>(null) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var togglingArtifact by remember { mutableStateOf(false) }
    var confirmRestart by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<String?>(null) }
    val restartRequested = stringResource(R.string.cv_ud_restart_requested)

    suspend fun load(force: Boolean) {
        val s = session ?: return
        loading = true; error = null
        try { summary = s.usage.fetch(window.days, force) } catch (e: CancellationException) { throw e } catch (e: Exception) { error = e.message ?: e.toString() }
        loading = false
    }
    LaunchedEffect(selected, window) { summary = null; load(false) }

    NavSheet(
        stringResource(R.string.cv_usage_host), onDismiss, skipPartial = true,
        leading = {
            Box(Modifier.size(44.dp).clickable(enabled = !loading) { scope.launch { load(true) } }, contentAlignment = Alignment.Center) {
                SfIcon("arrow.clockwise", 17f, c.accent.copy(alpha = if (loading) 0.4f else 1f), description = stringResource(R.string.cv_refresh))
            }
        },
        trailing = { ToolbarTextButton(stringResource(R.string.cvp_done), onClick = onDismiss) },
    ) {
        Column(Modifier.fillMaxHeight(0.92f).verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            if (connected.size > 1) Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                connected.forEach { comp ->
                    val on = comp.id == selected
                    Row(
                        Modifier.clip(CircleShape).background(if (on) c.accent else c.elevated).then(if (on) Modifier else Modifier.border(0.8.dp, c.border, CircleShape))
                            .clickable { selected = comp.id }.padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(Modifier.size(6.dp).clip(CircleShape).background(ConvColors.green))
                        Text(comp.name.ifEmpty { stringResource(R.string.default_computer_name) }, style = us(12f, if (on) FontWeight.SemiBold else FontWeight.Medium, false, false), color = if (on) Color.White else c.foreground, maxLines = 1)
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Segmented(Window.values().toList(), window, { if (it == Window.All) stringResource(R.string.cv_all) else when (it) { Window.Day -> "24h"; Window.Week -> "7d"; else -> "30d" } }) { window = it }
                Spacer(Modifier.weight(1f))
                Segmented(listOf(false, true), tokens, { stringResource(if (it) R.string.cv_tokens else R.string.cv_cost) }) { tokens = it }
            }

            val s = summary
            when {
                error != null && s == null -> Card {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        SfIcon("exclamationmark.triangle", 15f, ConvColors.orange)
                        Text(stringResource(R.string.cv_ud_load_failed), style = us(15f, FontWeight.SemiBold, false, false), color = ConvColors.orange)
                    }
                    Text(error!!, style = us(12f, FontWeight.Normal, false, false), color = c.muted)
                }
                s != null -> {
                    val ranked = s.providers.sortedByDescending { if (tokens) it.totalTokens.toDouble() else it.costUsd }
                    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        HeroCard(s, ranked, tokens, loading)
                        TrendChartCard(s, ranked.map { it.provider }, tokens)
                        TotalsCard(s)
                        if (s.totalTokens > 0) ShareBarCard(s, tokens)
                        BreakdownCard(s, tokens, breakdown) { breakdown = it }
                    }
                }
                else -> Card(inner = 0.dp, pad = 16.dp) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        GeometricLoader(13.dp, c.foreground)
                        Text(stringResource(R.string.cv_ud_scanning, session?.computer?.name.orEmpty().ifEmpty { stringResource(R.string.default_computer_name) }), style = us(12f, FontWeight.Normal, false, false), color = c.muted)
                    }
                }
            }

            if (session != null) HostRuntime(
                session, togglingArtifact, notice,
                onToggle = { next ->
                    scope.launch {
                        togglingArtifact = true
                        try { session.setArtifactEnabled(next) } catch (e: CancellationException) { throw e } catch (e: Exception) { notice = e.message ?: e.toString() }
                        togglingArtifact = false
                    }
                },
                onRestart = { confirmRestart = true },
            )
        }
    }
    if (confirmRestart && session != null) AlertDialog(
        onDismissRequest = { confirmRestart = false },
        title = { Text(stringResource(R.string.cv_ud_restart_title, session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) })) },
        text = { Text(stringResource(R.string.cv_ud_restart_message)) },
        confirmButton = {
            TextButton({
                confirmRestart = false
                notice = try { session.requestHostRestart(); restartRequested } catch (e: Exception) { e.message ?: e.toString() }
            }) { Text(stringResource(R.string.cv_ud_restart_confirm), color = Color(0xFFFF3B30)) }
        },
        dismissButton = { TextButton({ confirmRestart = false }) { Text(stringResource(R.string.cancel)) } },
        containerColor = c.elevated,
    )
}

// building blocks

@Composable
private fun <T> Segmented(items: List<T>, current: T, label: @Composable (T) -> String, onPick: (T) -> Unit) {
    val c = Hub.colors
    Row(Modifier.clip(ContinuousShape(9.dp)).background(c.elevated).border(0.8.dp, c.border, ContinuousShape(9.dp)).padding(2.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        items.forEach { item ->
            val active = item == current
            Text(label(item), style = us(12f, if (active) FontWeight.SemiBold else FontWeight.Normal, false, false), color = if (active) c.foreground else c.muted,
                modifier = Modifier.clip(ContinuousShape(7.dp)).background(if (active) c.foreground.copy(alpha = 0.11f) else Color.Transparent).clickable { onPick(item) }.padding(horizontal = 9.dp, vertical = 5.dp))
        }
    }
}

@Composable
private fun Card(modifier: Modifier = Modifier, inner: Dp = 10.dp, pad: Dp = 14.dp, content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit) {
    val c = Hub.colors
    Column(
        modifier.fillMaxWidth().clip(ContinuousShape(14.dp)).background(c.elevated).border(1.dp, c.border, ContinuousShape(14.dp)).padding(pad),
        verticalArrangement = Arrangement.spacedBy(inner), content = content,
    )
}

@Composable
private fun CardTitle(text: String) { Text(text, style = us(12f, FontWeight.SemiBold, false, false), color = Hub.colors.muted) }

private fun providerColor(provider: String, isLight: Boolean): Color = when (provider.lowercase()) {
    "claude" -> Color(0xFFD97757)
    "codex" -> if (isLight) Color.Black else Color.White
    "antigravity" -> Color(0xFF8C7BD1)
    "opencode" -> Color(0xFF5B9BBD)
    "cursor" -> Color(0xFF8B8B8B)
    "grok" -> (if (isLight) Color.Black else Color.White).copy(alpha = 0.72f)
    "gemini" -> Color(0xFF4285F4)
    "kimi" -> Color(0xFF14B8A6)
    else -> Color(0xFF8E8E93) // .secondary
}

@Composable
private fun ProviderIcon(provider: String, size: Dp) {
    val brand = AgentBrand.from(provider, null)
    if (brand != AgentBrand.Terminal) AgentIcon(brand, size)
    else Box(Modifier.size(size), contentAlignment = Alignment.Center) { SfIcon("sparkles", size.value * 0.8f, providerColor(provider, Hub.colors.isLight)) }
}

private fun periodLabel(ms: Double, hourly: Boolean): String =
    SimpleDateFormat(if (hourly) "HH:00" else "MMM d", Locale.getDefault()).format(Date(ms.toLong()))

@Composable
private fun updatedLabel(generatedAtMs: Double): String {
    val seconds = max(0, ((System.currentTimeMillis() - generatedAtMs) / 1000).toInt())
    return when {
        seconds < 10 -> stringResource(R.string.cv_ud_just_updated)
        seconds < 60 -> "${seconds}s"
        else -> "${seconds / 60}m"
    }
}

// hero

@Composable
private fun HeroCard(s: RemoteUsage.Summary, ranked: List<RemoteUsage.ProviderTotals>, tokens: Boolean, loading: Boolean) {
    val c = Hub.colors
    Card(inner = 14.dp) {
        Row(verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (tokens) RemoteUsage.formatTokens(s.totalTokens) else RemoteUsage.formatUsd(s.costUsd), style = us(30f, FontWeight.SemiBold, true, false), color = c.foreground)
                Text(stringResource(R.string.cv_ud_sessions, s.sessions) + if (tokens) "" else " · " + stringResource(R.string.cv_ud_api_estimate), style = us(12f, FontWeight.Normal, false, false), color = c.muted)
            }
            if (loading) GeometricLoader(10.dp, c.foreground) else Text(updatedLabel(s.generatedAtMs), style = us(11f, FontWeight.Normal, false, false), color = c.muted)
        }
        if (ranked.isEmpty()) Text(stringResource(R.string.cv_ud_none_recorded), style = us(12f, FontWeight.Normal, false, false), color = c.muted)
        else Column(verticalArrangement = Arrangement.spacedBy(11.dp)) {
            ranked.forEach { p ->
                val share = if (tokens) p.tokenShare else p.costShare
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        Box(Modifier.size(7.5.dp).clip(CircleShape).background(providerColor(p.provider, c.isLight)))
                        ProviderIcon(p.provider, 15.dp)
                        Text(p.displayName, style = us(15f, FontWeight.Medium, false, false), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                        Text(stringResource(R.string.cv_ud_sessions, p.sessions), style = us(11f, FontWeight.Normal, true, false), color = c.muted, maxLines = 1)
                        Spacer(Modifier.weight(1f))
                        Text(if (tokens) RemoteUsage.formatTokens(p.totalTokens) else RemoteUsage.formatUsd(p.costUsd), style = us(15f, FontWeight.SemiBold, true, false), color = c.foreground)
                    }
                    Text(
                        if (tokens) stringResource(R.string.cv_ud_of_tokens, RemoteUsage.formatPercent(share), RemoteUsage.formatUsd(p.costUsd))
                        else stringResource(R.string.cv_ud_of_cost, RemoteUsage.formatPercent(share), RemoteUsage.formatTokens(p.totalTokens)),
                        style = us(11f, FontWeight.Normal, true, false), color = c.muted,
                    )
                }
            }
        }
    }
}

// chart

@Composable
private fun TrendChartCard(s: RemoteUsage.Summary, providers: List<String>, tokens: Boolean) {
    Card {
        CardTitle(stringResource(when { s.isHourly && tokens -> R.string.cv_ud_hourly_tokens; s.isHourly -> R.string.cv_ud_hourly_cost; tokens -> R.string.cv_ud_daily_tokens; else -> R.string.cv_ud_daily_cost }))
        UsageProviderChart(s.periods, providers, s.isHourly, tokens)
    }
}

private class Scale(val max: Double, val ticks: List<Double>, val labeled: Boolean)

private fun niceScale(peak: Double): Scale {
    if (peak <= 0) return Scale(1.0, listOf(0.0, 0.25, 0.5, 0.75, 1.0), false)
    val rawStep = peak / 4.0
    val magnitude = 10.0.pow(floor(log10(rawStep)))
    val norm = rawStep / magnitude
    val nice = if (norm <= 1) 1.0 else if (norm <= 2) 2.0 else if (norm <= 2.5) 2.5 else if (norm <= 5) 5.0 else 10.0
    val step = nice * magnitude
    return Scale(step * 4, listOf(0.0, step, step * 2, step * 3, step * 4), true)
}

@Composable
private fun UsageProviderChart(periods: List<RemoteUsage.PeriodTotals>, providers: List<String>, hourly: Boolean, tokens: Boolean) {
    val c = Hub.colors
    var selected by remember { mutableStateOf<Int?>(null) }
    fun format(v: Double) = if (tokens) RemoteUsage.formatTokens(v.roundToInt().toLong()) else RemoteUsage.formatUsd(v)
    fun value(p: RemoteUsage.PeriodTotals, provider: String): Double {
        val pv = p.byProvider[provider] ?: return 0.0
        return if (tokens) pv.totalTokens.toDouble() else pv.costUsd
    }
    val scale = remember(periods, providers, tokens) { niceScale(periods.maxOfOrNull { p -> providers.maxOfOrNull { value(p, it) } ?: 0.0 } ?: 0.0) }
    val ordered = remember(periods, providers, tokens) { providers.sortedByDescending { prov -> periods.sumOf { value(it, prov) } } }
    val plotHeight = 156.dp
    val plotTop = 8.dp
    val density = LocalDensity.current
    val gridColor = c.foreground.copy(alpha = 0.08f)
    val vlineColor = c.muted.copy(alpha = 0.7f)
    val isLight = c.isLight

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        selected?.takeIf { it in periods.indices }?.let { idx ->
            val p = periods[idx]
            Row(Modifier.fillMaxWidth().clip(ContinuousShape(6.dp)).background(c.background).padding(horizontal = 8.dp, vertical = 4.dp)) {
                Text(periodLabel(p.dateMs, hourly), style = us(11f, FontWeight.SemiBold, false, false), color = c.foreground, modifier = Modifier.weight(1f))
                Text(format(if (tokens) p.totalTokens.toDouble() else p.costUsd), style = us(11f, FontWeight.SemiBold, true, false), color = c.foreground)
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.width(42.dp).height(plotHeight)) {
                if (scale.labeled) scale.ticks.forEach { tick ->
                    val ratio = tick / max(scale.max, 1e-9)
                    val y = plotHeight - (plotHeight - plotTop) * ratio.toFloat()
                    Text(if (tick == 0.0) "0" else format(tick), style = us(9.5f, FontWeight.Normal, true, false), color = c.muted, textAlign = TextAlign.Center, maxLines = 1,
                        modifier = Modifier.width(42.dp).offset(y = y - 6.dp))
                }
            }
            Canvas(
                Modifier.weight(1f).height(plotHeight).pointerInput(periods.size) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        fun pick(x: Float) {
                            if (periods.isEmpty() || size.width <= 0) return
                            val frac = (x / size.width).coerceIn(0f, 1f)
                            selected = (frac * max(0, periods.size - 1)).roundToInt().coerceIn(0, periods.size - 1)
                        }
                        pick(down.position.x)
                        drag(down.id) { change -> pick(change.position.x); change.consume() }
                        selected = null
                    }
                },
            ) {
                val top = with(density) { plotTop.toPx() }
                val h = size.height
                val w = size.width
                val stepX = if (periods.size < 2) 0f else w / (periods.size - 1)
                scale.ticks.forEach { tick ->
                    val y = h - (tick / max(scale.max, 1e-9)).toFloat() * (h - top)
                    drawLine(gridColor, Offset(0f, y), Offset(w, y), strokeWidth = 1f)
                }
                for (prov in ordered) {
                    val pts = periods.mapIndexed { idx, p ->
                        val ratio = (value(p, prov) / max(scale.max, 1e-9)).coerceIn(0.0, 1.0).toFloat()
                        Offset(if (periods.size == 1) w / 2 else idx * stepX, h - ratio * (h - top))
                    }
                    if (pts.size < 2) continue
                    val color = providerColor(prov, isLight)
                    val line = monotonePath(pts)
                    val area = Path().apply { addPath(line); lineTo(pts.last().x, h); lineTo(pts.first().x, h); close() }
                    drawPath(area, color.copy(alpha = 0.14f))
                    drawPath(line, color, style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
                }
                selected?.takeIf { it in periods.indices }?.let { idx ->
                    val x = if (periods.size == 1) w / 2 else idx * stepX
                    drawLine(vlineColor, Offset(x, top), Offset(x, h), strokeWidth = 1f)
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(start = 48.dp)) {
            val labelStyle = us(9.5f).copy(color = c.muted)
            Text(periods.firstOrNull()?.let { periodLabel(it.dateMs, hourly).uppercase() }.orEmpty(), style = labelStyle)
            Spacer(Modifier.weight(1f))
            if (periods.size > 2) { Text(periodLabel(periods[periods.size / 2].dateMs, hourly).uppercase(), style = labelStyle); Spacer(Modifier.weight(1f)) }
            Text(periods.lastOrNull()?.let { periodLabel(it.dateMs, hourly).uppercase() }.orEmpty(), style = labelStyle)
        }
    }
}

/** Monotone cubic spline through [points] (no overshoot between samples). */
private fun monotonePath(points: List<Offset>): Path {
    val path = Path()
    if (points.isEmpty()) return path
    path.moveTo(points[0].x, points[0].y)
    if (points.size == 1) return path
    if (points.size == 2) { path.lineTo(points[1].x, points[1].y); return path }
    val n = points.size
    val dx = FloatArray(n - 1) { max(0.001f, points[it + 1].x - points[it].x) }
    val slope = FloatArray(n - 1) { (points[it + 1].y - points[it].y) / dx[it] }
    val m = FloatArray(n)
    m[0] = slope[0]; m[n - 1] = slope[n - 2]
    for (i in 1 until n - 1) m[i] = if (slope[i - 1] * slope[i] <= 0) 0f else (slope[i - 1] + slope[i]) * 0.5f
    for (i in 0 until n - 1) {
        if (abs(slope[i]) < 1e-6f) { m[i] = 0f; m[i + 1] = 0f }
        else {
            val a = m[i] / slope[i]; val b = m[i + 1] / slope[i]
            val s = a * a + b * b
            if (s > 9) { val t = 3f / sqrt(s); m[i] = t * a * slope[i]; m[i + 1] = t * b * slope[i] }
        }
    }
    for (i in 0 until n - 1) {
        val h = dx[i]
        path.cubicTo(points[i].x + h / 3, points[i].y + m[i] * h / 3, points[i + 1].x - h / 3, points[i + 1].y - m[i + 1] * h / 3, points[i + 1].x, points[i + 1].y)
    }
    return path
}

// totals, share bar

/** `LazyVGrid(columns: [GridItem(.adaptive(minimum:))])`: as many equal columns as fit at the minimum width, the cells aligned to the leading edge. */
@Composable
private fun AdaptiveGrid(minWidth: Dp, hSpacing: Dp, vSpacing: Dp, cells: List<@Composable () -> Unit>) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val columns = max(1, floor((maxWidth + hSpacing) / (minWidth + hSpacing)).toInt())
        Column(verticalArrangement = Arrangement.spacedBy(vSpacing)) {
            cells.chunked(columns).forEach { row ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(hSpacing)) {
                    row.forEach { cell -> Box(Modifier.weight(1f)) { cell() } }
                    repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TotalsCard(s: RemoteUsage.Summary) {
    Card {
        CardTitle(stringResource(R.string.cv_ud_totals))
        val cells = listOf(
            stringResource(R.string.cv_ud_processed) to RemoteUsage.formatTokens(s.totalTokens),
            stringResource(R.string.cv_ud_cached_input) to RemoteUsage.formatTokens(s.tokens.cachedInputTokens),
            stringResource(R.string.cv_ud_uncached_input) to RemoteUsage.formatTokens(s.tokens.uncachedInputTokens),
            stringResource(R.string.cv_ud_output) to RemoteUsage.formatTokens(s.tokens.outputTokens),
            stringResource(R.string.cv_ud_cache_savings) to RemoteUsage.formatUsd(s.cacheSavingsUsd),
        )
        AdaptiveGrid(104.dp, 12.dp, 12.dp, cells.map { (label, value) -> { MetricCell(label, value) } })
    }
}

@Composable
private fun MetricCell(label: String, value: String) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, style = us(11f, FontWeight.Normal, false, false), color = c.muted)
        Text(value, style = us(15f, FontWeight.SemiBold, true, false), color = c.foreground)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ShareBarCard(s: RemoteUsage.Summary, tokens: Boolean) {
    val c = Hub.colors
    class Seg(val label: String, val value: Double, val shade: Float)
    val input = stringResource(R.string.cv_ud_input); val cacheRead = stringResource(R.string.cv_ud_cache_read)
    val cacheWrite = stringResource(R.string.cv_ud_cache_write); val output = stringResource(R.string.cv_ud_output); val other = stringResource(R.string.cv_ud_other)
    val segments = if (tokens) listOf(
        Seg(input, s.tokens.uncachedInputTokens.toDouble(), 0.60f), Seg(cacheRead, s.tokens.cachedInputTokens.toDouble(), 0.30f),
        Seg(cacheWrite, s.tokens.cacheCreationTokens.toDouble(), 0.72f), Seg(output, s.tokens.outputTokens.toDouble(), 1.0f),
    ) else listOf(
        Seg(input, s.categoryCost.input, 0.60f), Seg(cacheRead, s.categoryCost.cacheRead, 0.30f), Seg(cacheWrite, s.categoryCost.cacheWrite, 0.72f),
        Seg(output, s.categoryCost.output, 1.0f), Seg(other, if (s.categoryCost.unsplit >= 0.005) s.categoryCost.unsplit else 0.0, 0.44f),
    )
    val visible = segments.filter { it.value > 0 }
    val total = visible.sumOf { it.value }
    if (total <= 0) return
    fun format(v: Double) = if (tokens) RemoteUsage.formatTokens(v.roundToInt().toLong()) else RemoteUsage.formatUsd(v)
    Card {
        CardTitle(stringResource(if (tokens) R.string.cv_ud_tokens_by_type else R.string.cv_ud_cost_by_type))
        Row(Modifier.fillMaxWidth().height(8.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            visible.forEachIndexed { idx, seg ->
                val first = idx == 0; val last = idx == visible.size - 1
                val shape = RoundedCornerShape(topStart = if (first) 4.dp else 1.5.dp, bottomStart = if (first) 4.dp else 1.5.dp, topEnd = if (last) 4.dp else 1.5.dp, bottomEnd = if (last) 4.dp else 1.5.dp)
                Box(Modifier.weight((seg.value / total).toFloat().coerceAtLeast(0.005f)).fillMaxSize().clip(shape).background(c.foreground.copy(alpha = seg.shade)))
            }
        }
        AdaptiveGrid(120.dp, 10.dp, 6.dp, visible.map { seg ->
            {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(Modifier.size(8.dp).clip(ContinuousShape(2.dp)).background(c.foreground.copy(alpha = seg.shade)))
                    Text(seg.label, style = us(11f, FontWeight.Normal, false, false), color = c.muted)
                    Text(format(seg.value), style = us(11f, FontWeight.Normal, true, false), color = c.foreground)
                }
            }
        })
    }
}

// breakdown

@Composable
private fun BreakdownCard(s: RemoteUsage.Summary, tokens: Boolean, tab: Breakdown, onTab: (Breakdown) -> Unit) {
    val c = Hub.colors
    val models = if (tokens) s.models.sortedWith(compareByDescending<RemoteUsage.ModelTotals> { it.totalTokens }.thenByDescending { it.costUsd }) else s.models
    val peak = models.fold(0.0) { acc, m -> max(acc, if (tokens) m.totalTokens.toDouble() else m.costUsd) }
    val periods = s.periods.reversed().filter { it.totalTokens > 0 || it.costUsd > 0 }
    Card {
        Row(verticalAlignment = Alignment.CenterVertically) {
            CardTitle(stringResource(R.string.cv_ud_breakdown))
            Spacer(Modifier.weight(1f))
            Row(Modifier.clip(ContinuousShape(8.dp)).background(c.background).padding(2.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                listOf(Breakdown.Model to stringResource(R.string.cv_ud_model), Breakdown.Time to stringResource(if (s.isHourly) R.string.cv_ud_hour else R.string.cv_ud_day)).forEach { (t, label) ->
                    val active = tab == t
                    Text(label, style = us(11f, if (active) FontWeight.SemiBold else FontWeight.Normal, false, false), color = if (active) c.foreground else c.muted,
                        modifier = Modifier.clip(ContinuousShape(6.dp)).background(if (active) c.foreground.copy(alpha = 0.11f) else Color.Transparent).clickable { onTab(t) }.padding(horizontal = 8.dp, vertical = 4.dp))
                }
            }
        }
        if (tab == Breakdown.Model) {
            if (models.isEmpty()) EmptyNote() else Column {
                models.take(15).forEachIndexed { idx, item ->
                    if (idx > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
                    val v = if (tokens) item.totalTokens.toDouble() else item.costUsd
                    val ratio = if (v > 0 && peak > 0) min(1.0, v / peak).toFloat() else 0f
                    val share = if (tokens) item.tokenShare else if (item.isCostUnknown) null else item.costShare
                    Column(Modifier.padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                            Text("${idx + 1}", style = us(11f, FontWeight.Normal, true, false), color = c.muted, modifier = Modifier.width(18.dp))
                            ProviderIcon(item.provider, 14.dp)
                            Text(item.model, style = us(12f, FontWeight.Medium, false, false), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Text(if (item.isCostUnknown) stringResource(R.string.cv_ud_unpriced) else RemoteUsage.formatUsd(item.costUsd), style = us(12f, FontWeight.SemiBold, true, false),
                                color = if (item.isCostUnknown) c.muted else c.foreground)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f).padding(start = 25.dp).height(3.dp)) {
                                Box(Modifier.fillMaxWidth(max(ratio, 0.02f)).height(3.dp).clip(CircleShape).background(providerColor(item.provider, c.isLight)))
                            }
                            Text(listOfNotNull(share?.let { RemoteUsage.formatPercent(it) }, RemoteUsage.formatTokens(item.totalTokens)).joinToString(" · "), style = us(11f, FontWeight.Normal, true, false), color = c.muted)
                        }
                    }
                }
            }
        } else {
            if (periods.isEmpty()) EmptyNote() else Column {
                periods.take(30).forEachIndexed { idx, p ->
                    if (idx > 0) Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
                    Row(Modifier.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(periodLabel(p.dateMs, s.isHourly), style = us(12f, FontWeight.Medium, false, false), color = c.foreground, modifier = Modifier.weight(1f))
                        Text(RemoteUsage.formatUsd(p.costUsd), style = us(12f, FontWeight.SemiBold, true, false), color = c.foreground)
                        Text(RemoteUsage.formatTokens(p.totalTokens), style = us(11f, FontWeight.Normal, true, false), color = c.muted, textAlign = TextAlign.End, modifier = Modifier.width(60.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyNote() {
    Text(stringResource(R.string.cv_ud_no_activity), style = us(12f, FontWeight.Normal, false, false), color = Hub.colors.muted, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(vertical = 16.dp))
}

// host runtime

@Composable
private fun HostRuntime(session: cc.ninevibe.android.model.ComputerSession, toggling: Boolean, notice: String?, onToggle: (Boolean) -> Unit, onRestart: () -> Unit) {
    val c = Hub.colors
    val info = session.hostServerInfo
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        CardTitle(stringResource(R.string.cv_ud_host_runtime))
        Column(Modifier.fillMaxWidth().clip(ContinuousShape(14.dp)).background(c.elevated).border(1.dp, c.border, ContinuousShape(14.dp))) {
            InfoRow(stringResource(R.string.cv_ud_computer), session.computer.name.ifEmpty { stringResource(R.string.default_computer_name) })
            Rule()
            InfoRow(stringResource(R.string.cv_ud_platform), info?.platformLabel ?: "—")
            Rule()
            InfoRow(stringResource(R.string.cv_ud_host_version), info?.version?.let { "v$it" } ?: "—")
            Rule()
            InfoRow(stringResource(R.string.cv_ud_pty_daemon), stringResource(if (info?.daemonMode == true) R.string.cv_ud_persistent else R.string.cv_ud_buffer))
            if (info != null) {
                Rule()
                Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(stringResource(R.string.cv_ud_artifact_bridge), style = us(15f, FontWeight.Medium, false, false), color = c.foreground)
                        Text(stringResource(R.string.cv_ud_artifact_hint), style = us(11f, FontWeight.Normal, false, false), color = c.muted)
                    }
                    if (toggling) GeometricLoader(10.dp, c.foreground)
                    else Switch(info.artifactEnabled, onToggle, colors = SwitchDefaults.colors(checkedTrackColor = c.accent, checkedThumbColor = Color.White))
                }
            }
            Rule()
            Row(Modifier.fillMaxWidth().clickable(onClick = onRestart).padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SfIcon("arrow.triangle.2.circlepath", 13f, ConvColors.orange)
                Text(stringResource(R.string.cv_ud_restart_agent), style = us(15f, FontWeight.Medium, false, false), color = ConvColors.orange)
            }
        }
        if (notice != null) Text(notice, style = us(12f, FontWeight.Normal, false, false), color = c.accent)
    }
}

@Composable
private fun Rule() { Box(Modifier.fillMaxWidth().padding(start = 14.dp).height(0.5.dp).background(Hub.colors.border)) }

@Composable
private fun InfoRow(label: String, value: String) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, style = us(15f, FontWeight.Normal, false, false), color = c.foreground, modifier = Modifier.weight(1f))
        Text(value, style = us(15f, FontWeight.Normal, false, true), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
