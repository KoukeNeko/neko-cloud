package cloud.neko.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

fun monthLabel(m: String) = m.split('-').let { "${it[0]}年${it[1].toInt()}月" }

/**
 * Date rail on the right edge. Positions are weighted by how many photos each month has, so the
 * thumb matches the scroll position across the whole library, not just the pages loaded so far.
 */
@Composable
fun FastScroller(months: List<Month>, current: String?, grid: LazyGridState, top: Dp, bottom: Dp, modifier: Modifier = Modifier, onJump: (Month) -> Unit) {
    if (months.size < 2) return
    val total = remember(months) { months.sumOf { it.count }.toFloat() }
    val starts = remember(months) { months.runningFold(0L) { acc, m -> acc + m.count }.map { it / total } }
    var height by remember { mutableIntStateOf(1) }
    var drag by remember { mutableStateOf<Float?>(null) }
    var shown by remember { mutableStateOf(false) }
    val scrolling = grid.isScrollInProgress
    LaunchedEffect(scrolling, drag) {
        if (scrolling || drag != null) shown = true else { delay(1500); shown = false }
    }
    val idx = months.indexOfFirst { it.month == current }.coerceAtLeast(0)
    val frac = drag ?: (starts[idx] + (starts[idx + 1] - starts[idx]) / 2)
    val pick = { f: Float -> months[(starts.indexOfLast { it <= f }).coerceIn(0, months.lastIndex)] }
    val density = LocalDensity.current
    val thumbH = with(density) { 48.dp.toPx() }
    // A thin strip on the edge takes the drag; the month bubble draws outside it (Box doesn't clip).
    Box(modifier.fillMaxHeight().width(28.dp).padding(top = top, bottom = bottom).onSizeChanged { height = it.height }
        .pointerInput(months) {
            detectVerticalDragGestures(
                onDragStart = { o -> drag = (o.y / height).coerceIn(0f, 1f) },
                onDragEnd = { drag?.let { onJump(pick(it)) }; drag = null },
                onDragCancel = { drag = null },
            ) { ch, dy -> if (drag != null) { ch.consume(); drag = (drag!! + dy / height).coerceIn(0f, 1f) } }
        }) {
        AnimatedVisibility(shown, enter = fadeIn(), exit = fadeOut()) {
            val y = (frac * (height - thumbH)).roundToInt()
            Box(Modifier.fillMaxSize()) {
                // Keep the last month while the bubble fades out after the finger lifts.
                var label by remember { mutableStateOf("") }
                drag?.let { label = monthLabel(pick(it).month) }
                Appear(drag != null, Modifier.align(Alignment.TopEnd).wrapContentWidth(unbounded = true, align = Alignment.End)
                    .offset { IntOffset(-36.dp.roundToPx(), y + 10.dp.roundToPx()) }) {
                    Text(label, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onPrimary,
                        modifier = Modifier.shadow(4.dp, RoundedCornerShape(16.dp)).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.primary)
                            .padding(horizontal = 12.dp, vertical = 6.dp))
                }
                Box(Modifier.align(Alignment.TopEnd).offset { IntOffset(-4.dp.roundToPx(), y) }.size(width = 8.dp, height = 48.dp)
                    .shadow(2.dp, RoundedCornerShape(4.dp)).clip(RoundedCornerShape(4.dp))
                    .background(if (drag != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant))
            }
        }
    }
}
