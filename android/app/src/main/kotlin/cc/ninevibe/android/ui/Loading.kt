package cc.ninevibe.android.ui

import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import kotlinx.coroutines.delay
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/** What is being waited for (the iPhone's `PatientLoadingView.Kind`). */
sealed class LoadingKind {
    data class Computer(val name: String) : LoadingKind()
    object Screen : LoadingKind()
    object Reconnecting : LoadingKind()
}

/** How far the bar is filled while the wait is open: quick at first, then slower, never full. */
fun loadingBaseline(elapsedSeconds: Double): Double = min(0.86, 0.18 + 0.68 * (1 - exp(-max(elapsedSeconds, 0.0) / 4.2)))

/** Which of the three texts under the title fits `elapsedSeconds` (same thresholds as the iPhone). */
fun loadingStage(kind: LoadingKind, elapsedSeconds: Double): Int = when (kind) {
    is LoadingKind.Computer -> if (elapsedSeconds < 1.8) 0 else if (elapsedSeconds < 5.0) 1 else 2
    LoadingKind.Screen -> if (elapsedSeconds < 2.5) 0 else if (elapsedSeconds < 7.0) 1 else 2
    LoadingKind.Reconnecting -> if (elapsedSeconds < 2.5) 0 else 1
}

/** The thin bar with a gliding highlight and a floor that rises while it waits. */
@Composable
fun CalmProgressTrack(modifier: Modifier = Modifier, height: Dp = 2.dp, baseline: Float = 0f, ink: Color? = null) {
    val c = Hub.colors
    val inkColor = ink ?: c.foreground
    val shuttle by rememberInfiniteTransition(label = "track").animateFloat(
        initialValue = 0f, targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(1450, easing = androidx.compose.animation.core.CubicBezierEasing(0.42f, 0f, 0.58f, 1f)), RepeatMode.Restart), label = "shuttle",
    )
    Canvas(modifier.fillMaxWidth().height(height)) {
        val h = size.height; val w = size.width
        val round = CornerRadius(h / 2, h / 2)
        drawRoundRect(inkColor.copy(alpha = 0.10f), Offset.Zero, size, round)
        if (baseline > 0f) drawRoundRect(inkColor.copy(alpha = if (c.isLight) 0.18f else 0.22f), Offset.Zero, Size(max(h, w * baseline), h), round)
        val sw = max(28.dp.toPx(), w * 0.32f)
        val x = -sw + (w + sw) * shuttle
        drawRoundRect(
            Brush.horizontalGradient(0f to Color.Transparent, 0.45f to inkColor.copy(alpha = 0.55f), 0.55f to inkColor.copy(alpha = 0.72f), 1f to Color.Transparent, startX = x, endX = x + sw),
            Offset(x, 0f), Size(sw, h), round,
        )
    }
}

/** Two turning rounded plates: the iPhone's geometric loader. */
@Composable
fun GeometricLoader(size: Dp, color: Color) {
    val t = rememberInfiniteTransition(label = "loader")
    val spin by t.animateFloat(0f, 360f, infiniteRepeatable(tween(2400, easing = LinearEasing), RepeatMode.Restart), label = "spin")
    val morph by t.animateFloat(0f, 1f, infiniteRepeatable(tween(950), RepeatMode.Reverse), label = "morph")
    Canvas(Modifier.size(size).graphicsLayer { rotationZ = spin; val s = 1f - 0.06f * morph; scaleX = s; scaleY = s }) {
        val plate = this.size.minDimension * 0.72f
        val corner = CornerRadius(max(1.6.dp.toPx(), plate * 0.27f))
        val topLeft = Offset((this.size.width - plate) / 2, (this.size.height - plate) / 2)
        drawRoundRect(color, topLeft, Size(plate, plate), corner)
        rotate(45f * morph) {
            val s = 1f - 0.10f * morph
            scale(s) { drawRoundRect(color, topLeft, Size(plate, plate), corner) }
        }
    }
}

/** The waiting card: a title, a text that changes with the wait, and a bar (the iPhone's `PatientLoadingView`). */
@Composable
fun PatientLoading(kind: LoadingKind, modifier: Modifier = Modifier, compact: Boolean = false, detail: String? = null) {
    val c = Hub.colors
    var elapsedMs by remember { mutableLongStateOf(0L) }
    LaunchedEffect(Unit) { while (true) { delay(900); elapsedMs += 900 } }
    val elapsed = elapsedMs / 1000.0
    val title = when (kind) {
        is LoadingKind.Computer -> stringResource(R.string.loading_computer, kind.name)
        LoadingKind.Screen -> stringResource(R.string.loading_screen)
        LoadingKind.Reconnecting -> stringResource(R.string.reconnecting_smoothly)
    }
    val stage = detail ?: stringResource(when (kind) {
        is LoadingKind.Computer -> listOf(R.string.loading_stage_link, R.string.loading_stage_sync, R.string.loading_stage_almost)
        LoadingKind.Screen -> listOf(R.string.loading_stage_wake, R.string.loading_stage_capture, R.string.loading_stage_first_frame)
        LoadingKind.Reconnecting -> listOf(R.string.loading_stage_restore, R.string.loading_stage_background, R.string.loading_stage_background)
    }[loadingStage(kind, elapsed)])
    val baseline = loadingBaseline(elapsed).toFloat()
    // Text swaps with a soft cross-fade (`contentTransition(.opacity)`, 0.25 to 0.28 s).
    if (compact) {
        Column(modifier.padding(horizontal = 6.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Box(Modifier.size(15.dp), contentAlignment = Alignment.Center) { GeometricLoader(15.dp, c.foreground.copy(alpha = 0.88f)) }
                Text(title, style = ts(13f, c.foreground, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            }
            CalmProgressTrack(baseline = baseline)
            Crossfade(stage, animationSpec = tween(250), label = "stage") { Text(it, style = ts(11.5f, c.muted), maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
    } else {
        Column(modifier.widthIn(max = 276.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            // MinimalConnectionMark(size: 56): the loader at 44 percent of a 56 frame, at least 20.
            Box(Modifier.size(56.dp), contentAlignment = Alignment.Center) { GeometricLoader(maxOf(20f, 56f * 0.44f).dp, c.foreground.copy(alpha = 0.88f)) }
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(title, style = ts(16f, c.foreground, FontWeight.SemiBold).copy(letterSpacing = (-0.25).sp), textAlign = TextAlign.Center)
                Crossfade(stage, animationSpec = tween(280), label = "stage") { Text(it, style = ts(13f, c.muted), textAlign = TextAlign.Center) }
            }
            CalmProgressTrack(Modifier.width(132.dp), baseline = baseline)
        }
    }
}
