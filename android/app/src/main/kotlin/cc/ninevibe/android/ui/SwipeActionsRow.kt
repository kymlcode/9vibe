package cc.ninevibe.android.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** One button behind a row that is pulled to the left (the iPhone's `swipeActions`). */
class SwipeAction(val label: String, val icon: ImageVector, val color: Color, val onClick: () -> Unit)

/**
 * A row whose buttons appear when it is pulled to the left: Delete and Rename of a file, Stage and Discard of a change. The
 * buttons are also offered to accessibility services as custom actions. [content] must paint its own background.
 */
@Composable
fun SwipeActionsRow(actions: List<SwipeAction>, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val actionWidth = 74.dp
    val reveal = with(LocalDensity.current) { (actionWidth * actions.size).toPx() }
    val offset = remember { Animatable(0f) }
    val scope = rememberCoroutineScope()
    Box(modifier.fillMaxWidth().clipToBounds().semantics { customActions = actions.map { a -> CustomAccessibilityAction(a.label) { a.onClick(); true } } }) {
        Row(Modifier.matchParentSize(), horizontalArrangement = Arrangement.End) {
            actions.forEach { a ->
                Column(
                    Modifier.width(actionWidth).fillMaxHeight().background(a.color).clickable { scope.launch { offset.animateTo(0f) }; a.onClick() },
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center,
                ) {
                    Icon(a.icon, null, tint = Color.White, modifier = Modifier.size(18.dp))
                    Text(a.label, fontSize = 11.sp, color = Color.White, maxLines = 1)
                }
            }
        }
        Box(
            Modifier.offset { IntOffset(offset.value.roundToInt(), 0) }.background(Hub.colors.background)
                .draggable(
                    rememberDraggableState { delta -> scope.launch { offset.snapTo((offset.value + delta).coerceIn(-reveal, 0f)) } },
                    Orientation.Horizontal,
                    onDragStopped = { velocity -> offset.animateTo(if (offset.value < -reveal / 2 || velocity < -1500f) -reveal else 0f) },
                ),
        ) {
            content()
            // While the buttons are showing, a tap on the row closes them instead of opening it.
            if (offset.value < -1f) Box(Modifier.matchParentSize().clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { scope.launch { offset.animateTo(0f) } })
        }
    }
}
