package cloud.neko.app

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.GridView
import androidx.compose.material.icons.outlined.Link
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import kotlinx.coroutines.launch

/** The memories shown on the timeline, kept for the story screen. */
object Memories {
    var list by mutableStateOf<List<Memory>>(emptyList())
    var loadedDay: java.time.LocalDate? = null
    var open = 0
    suspend fun load() {
        if (loadedDay == java.time.LocalDate.now()) return
        runCatching { list = Api.memories().filter { it.assets.isNotEmpty() }; loadedDay = java.time.LocalDate.now() }
    }
}

/** Cover cards above the timeline: "1 年前的今天", trips. */
@Composable
fun MemoriesRow(nav: NavHostController) {
    val list = Memories.list
    if (list.isEmpty()) return
    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(top = 8.dp, bottom = 4.dp)) {
        itemsIndexed(list, key = { i, m -> m.kind + m.title + i }) { i, m ->
            val cover = m.assets.firstOrNull { !it.isVideo } ?: m.assets.first()
            Box(Modifier.size(width = 112.dp, height = 168.dp).clip(RoundedCornerShape(18.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
                .clickable { Memories.open = i; nav.navigate("story") }) {
                AsyncImage(Api.thumbUrl(cover.id), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.45f to Color.Transparent, 1f to Color(0xCC000000))))
                Column(Modifier.align(Alignment.BottomStart).padding(10.dp)) {
                    Text(m.title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, lineHeight = 19.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(m.subtitle, color = Color.White.copy(alpha = .8f), fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

private const val SLIDE_MS = 4500

/**
 * Full-screen story: photos advance on their own with a slow zoom, segments on top show progress.
 * Tap right/left for next/previous, hold to pause, swipe down to close.
 */
@Composable
fun StoryScreen(nav: NavHostController) {
    val list = Memories.list
    if (list.isEmpty()) { LaunchedEffect(Unit) { nav.popBackStack() }; return }
    var mi by remember { mutableIntStateOf(Memories.open.coerceIn(0, list.lastIndex)) }
    var pi by remember { mutableIntStateOf(0) }
    var paused by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val m = list[mi]
    val photos = remember(m) { m.assets.filter { !it.isVideo }.ifEmpty { m.assets }.take(30) }
    val progress = remember(mi, pi) { Animatable(0f) }
    val view = androidx.compose.ui.platform.LocalView.current
    val activity = androidx.activity.compose.LocalActivity.current
    DisposableEffect(Unit) {
        val ic = activity?.window?.let { androidx.core.view.WindowCompat.getInsetsController(it, view) }
        val was = ic?.isAppearanceLightStatusBars
        ic?.isAppearanceLightStatusBars = false
        onDispose { if (was != null) ic.isAppearanceLightStatusBars = was }
    }
    fun next() {
        if (pi < photos.lastIndex) pi++ else if (mi < list.lastIndex) { mi++; pi = 0 } else nav.popBackStack()
    }
    fun prev() {
        if (pi > 0) pi-- else if (mi > 0) { mi--; pi = 0 }
    }
    LaunchedEffect(mi, pi, paused) {
        if (paused) { progress.stop(); return@LaunchedEffect }
        val left = ((1f - progress.value) * SLIDE_MS).toInt()
        progress.animateTo(1f, tween(left, easing = LinearEasing))
        next()
    }
    Box(Modifier.fillMaxSize().background(Color.Black)
        .pointerInput(Unit) { detectVerticalDragGestures { _, dy -> if (dy > 40) nav.popBackStack() } }
        .pointerInput(mi, pi) {
            detectTapGestures(
                onPress = { paused = true; tryAwaitRelease(); paused = false },
                onTap = { o -> if (o.x > size.width * 0.3f) next() else prev() },
            )
        }) {
        val a = photos[pi.coerceIn(0, photos.lastIndex)]
        // Ken Burns: a slow zoom while the slide shows.
        // Each slide cross-fades into the next.
        androidx.compose.animation.Crossfade(a, label = "slide", animationSpec = Motion.enter(Motion.LONG)) { a ->
            AsyncImage(Api.originalUrl(a.id), a.name, contentScale = ContentScale.Crop,
                placeholder = null, modifier = Modifier.fillMaxSize().graphicsLayer { val s = 1f + 0.08f * progress.value; scaleX = s; scaleY = s })
        }
        Box(Modifier.fillMaxWidth().height(220.dp).background(Brush.verticalGradient(listOf(Color(0x99000000), Color.Transparent))))
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(260.dp).background(Brush.verticalGradient(listOf(Color.Transparent, Color(0xB3000000)))))
        Column(Modifier.fillMaxWidth().padding(top = statusBarTop() + 8.dp, start = 12.dp, end = 4.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp), modifier = Modifier.fillMaxWidth().padding(end = 8.dp)) {
                photos.forEachIndexed { i, _ ->
                    val f = when { i < pi -> 1f; i == pi -> progress.value; else -> 0f }
                    Box(Modifier.weight(1f).height(3.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = .35f))) {
                        Box(Modifier.fillMaxHeight().fillMaxWidth(f).background(Color.White))
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 4.dp)) {
                Spacer(Modifier.weight(1f))
                IconButton(onClick = { sharing = true }) { Icon(Icons.Outlined.Link, "分享這段回憶", tint = Color.White) }
                IconButton(onClick = { openViewer(nav, m.assets, m.assets.indexOf(a).coerceAtLeast(0)) }) { Icon(Icons.Outlined.GridView, "查看所有相片", tint = Color.White) }
                IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.Filled.Close, "關閉", tint = Color.White) }
            }
        }
        Column(Modifier.align(Alignment.BottomStart).padding(start = 20.dp, end = 20.dp, bottom = contentBottom())) {
            Swap(m) { m -> Column {
                Text(m.title, color = Color.White, fontSize = 30.sp, lineHeight = 36.sp, fontWeight = FontWeight.SemiBold)
                Text(m.subtitle, color = Color.White.copy(alpha = .85f), style = MaterialTheme.typography.bodyLarge)
            } }
        }
    }
    if (sharing) ShareLinkDialog(title = m.title, onDismiss = { sharing = false }) { days ->
        Api.createShare(ids = m.assets.map { it.id }, title = m.title, days = days)
    }
}
