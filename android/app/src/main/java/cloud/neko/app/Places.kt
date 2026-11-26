package cloud.neko.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.positionChanged
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.FitScreen
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.outlined.LocationOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlin.math.*

private const val TILE_DP = 192f

/** Web Mercator, normalised to 0..1. */
fun mercX(lon: Double) = (lon + 180) / 360
fun mercY(lat: Double): Double { val r = Math.toRadians(lat.coerceIn(-85.0, 85.0)); return (1 - ln(tan(r) + 1 / cos(r)) / PI) / 2 }

/**
 * OpenStreetMap tiles around a normalised centre. The tiles are fetched from tile.openstreetmap.org
 * (with our User-Agent, cached by Coil), so the phone asks OSM for the areas it shows; photos never leave the NAS.
 */
@Composable
fun Tiles(cx: Double, cy: Double, zoom: Int, size: IntSize, modifier: Modifier = Modifier, fill: Boolean = true) {
    val tilePx = with(LocalDensity.current) { TILE_DP.dp.toPx() }
    val n = 1 shl zoom
    val worldX = cx * n * tilePx
    val worldY = cy * n * tilePx
    val left = worldX - size.width / 2
    val top = worldY - size.height / 2
    val tx0 = floor(left / tilePx).toInt(); val tx1 = floor((left + size.width) / tilePx).toInt()
    val ty0 = floor(top / tilePx).toInt().coerceAtLeast(0); val ty1 = floor((top + size.height) / tilePx).toInt().coerceAtMost(n - 1)
    val tileDp = TILE_DP.dp
    Box(modifier.clipToBounds().then(if (fill) Modifier.background(mapBackground()) else Modifier)) {
        for (ty in ty0..ty1) for (tx in tx0..tx1) {
            val wx = ((tx % n) + n) % n
            AsyncImage("https://tile.openstreetmap.org/$zoom/$wx/$ty.png", null, contentScale = ContentScale.FillBounds,
                // Dark theme: invert and recolour the light OSM tiles so the map sits in the dark UI.
                colorFilter = if (LocalDark.current) darkMapFilter else null,                modifier = Modifier.offset { IntOffset((tx * tilePx - left).roundToInt(), (ty * tilePx - top).roundToInt()) }.size(tileDp))
        }
    }
}

@Composable
private fun mapBackground() = if (LocalDark.current) Color(0xFF17222C) else Color(0xFFCFE3EF)

private val darkMapFilter = androidx.compose.ui.graphics.ColorFilter.colorMatrix(androidx.compose.ui.graphics.ColorMatrix(floatArrayOf(
    -0.55f, 0f, 0f, 0f, 170f,
    0f, -0.5f, 0f, 0f, 175f,
    0f, 0f, -0.45f, 0f, 180f,
    0f, 0f, 0f, 1f, 0f,
)))

@Composable
fun TileMap(lat: Double, lon: Double, zoom: Int, modifier: Modifier) {
    var size by remember { mutableStateOf(IntSize.Zero) }
    Box(modifier.onSizeChanged { size = it }) { if (size.width > 0) Tiles(mercX(lon), mercY(lat), zoom, size, Modifier.fillMaxSize()) }
}

private class Cluster(val items: MutableList<Asset>, var x: Float, var y: Float)

@Composable
fun PlacesScreen(nav: NavHostController) {
    var all by remember { mutableStateOf<List<Asset>?>(null) }
    LaunchedEffect(Unit) { attempt { all = Api.places().filter { it.lat != null && it.lon != null && it.id !in Marks.deleted } } }
    var size by remember { mutableStateOf(IntSize.Zero) }
    var cx by remember { mutableDoubleStateOf(0.5) }
    var cy by remember { mutableDoubleStateOf(0.5) }
    var zoom by remember { mutableIntStateOf(2) }
    // Tiles come in whole zoom levels; scale is the live in-between factor while pinching or easing.
    var scale by remember { mutableFloatStateOf(1f) }
    val scope = rememberCoroutineScope()
    var easing by remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    // The last settled level stays underneath (its tiles are cached) until the new level's tiles have had time to load.
    var under by remember { mutableIntStateOf(2) }
    fun easeHome() { easing?.cancel(); easing = scope.launch { androidx.compose.animation.core.animate(scale, 1f, animationSpec = Motion.enter()) { v, _ -> scale = v }; kotlinx.coroutines.delay(2000); under = zoom } }
    fun zoomBy(d: Int) {
        val to = (zoom + d).coerceIn(2, 18)
        if (to == zoom) return
        scale *= 2f.pow(zoom - to); zoom = to; easeHome()
    }
    var picked by remember { mutableStateOf<List<Asset>?>(null) }
    val density = LocalDensity.current
    val tilePx = with(density) { TILE_DP.dp.toPx() }
    val pts = all.orEmpty()

    fun fit() {
        if (pts.isEmpty() || size.width == 0) return
        val xs = pts.map { mercX(it.lon!!) }; val ys = pts.map { mercY(it.lat!!) }
        cx = (xs.min() + xs.max()) / 2; cy = (ys.min() + ys.max()) / 2
        val span = max(xs.max() - xs.min(), (ys.max() - ys.min()) * size.width / size.height.coerceAtLeast(1)).coerceAtLeast(1e-6)
        easing?.cancel(); scale = 1f
        zoom = floor(log2(size.width * 0.7 / (span * tilePx))).toInt().coerceIn(2, 16); under = zoom
    }
    LaunchedEffect(all, size) { if (picked == null) fit() }

    // Merge pins closer than 64dp on screen.
    val clusters = remember(pts, cx, cy, zoom, size) {
        val n = (1 shl zoom) * tilePx
        val r = with(density) { 64.dp.toPx() }
        val out = mutableListOf<Cluster>()
        for (a in pts) {
            val x = ((mercX(a.lon!!) - cx) * n + size.width / 2).toFloat()
            val y = ((mercY(a.lat!!) - cy) * n + size.height / 2).toFloat()
            val c = out.firstOrNull { abs(it.x - x) < r && abs(it.y - y) < r }
            if (c != null) c.items += a else out += Cluster(mutableListOf(a), x, y)
        }
        out
    }

    Box(Modifier.fillMaxSize().onSizeChanged { size = it }) {
        Box(Modifier.fillMaxSize().background(mapBackground()).layerBackdrop(LocalBackdrop.current)
            .pointerInput(Unit) {
                // One finger pans, two pinch around their midpoint; lifting snaps to the nearest tile level.
                var lastTap = 0L
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    easing?.cancel()
                    var moving = false
                    var travel = Offset.Zero
                    var upAt = down.uptimeMillis
                    do {
                        val e = awaitPointerEvent()
                        upAt = e.changes.first().uptimeMillis
                        val z = e.calculateZoom()
                        val p = e.calculatePan()
                        travel += p
                        if (!moving && (z != 1f || travel.getDistance() > viewConfiguration.touchSlop)) moving = true
                        if (moving) {
                            val n = (1 shl zoom) * tilePx * scale
                            cx -= p.x / n; cy = (cy - p.y / n).coerceIn(0.0, 1.0)
                            val c = e.calculateCentroid()
                            if (z != 1f && c.isSpecified) {
                                val k = 1 - 1 / z // keep the point between the fingers under them
                                cx += (c.x - size.width / 2) / n * k; cy = (cy + (c.y - size.height / 2) / n * k).coerceIn(0.0, 1.0)
                            }
                            scale = (scale * z).coerceIn(if (zoom <= 2) 1f else 0.25f, if (zoom >= 18) 1f else 4f)
                            while (scale >= 2f && zoom < 18) { zoom++; scale /= 2f }
                            while (scale <= 0.5f && zoom > 2) { zoom--; scale *= 2f }
                            e.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    } while (e.changes.any { it.pressed })
                    if (!moving) { // a tap: two in quick succession zoom in
                        if (down.uptimeMillis - lastTap < viewConfiguration.doubleTapTimeoutMillis) { lastTap = 0; zoomBy(1); return@awaitEachGesture }
                        lastTap = upAt
                    }
                    if (scale > 1.41f && zoom < 18) { zoom++; scale /= 2f } else if (scale < 0.71f && zoom > 2) { zoom--; scale *= 2f }
                    easeHome()
                }
            }
            .graphicsLayer { scaleX = scale; scaleY = scale }) {
            // While zoomed out mid-gesture the layer shrinks, so lay tiles over a larger area to keep the edges filled.
            val cover = (ceil(max(1f, 1f / scale) * 4) / 4).coerceAtMost(2f)
            val big = IntSize((size.width * cover).roundToInt(), (size.height * cover).roundToInt())
            if (size.width > 0 && under != zoom && abs(under - zoom) <= 2) {
                val f = 2f.pow(zoom - under) // the old level drawn at the new level's scale
                val s = IntSize((big.width * min(1f, 1 / f)).roundToInt(), (big.height * min(1f, 1 / f)).roundToInt())
                Tiles(cx, cy, under, s, with(density) { Modifier.align(Alignment.Center).requiredSize(s.width.toDp(), s.height.toDp()).graphicsLayer { scaleX = f; scaleY = f } }, fill = false)
            }
            if (size.width > 0) Tiles(cx, cy, zoom, big, with(density) { Modifier.align(Alignment.Center).requiredSize(big.width.toDp(), big.height.toDp()) }, fill = false)
            clusters.forEach { c ->
                val on = picked?.firstOrNull()?.id == c.items.first().id
                val s by androidx.compose.animation.core.animateDpAsState(if (on) 64.dp else 56.dp, Motion.enter(), label = "pin")
                val half = with(density) { (s / 2).toPx() }
                Box(Modifier.offset { IntOffset((c.x - half).roundToInt(), (c.y - half).roundToInt()) }.size(s)) {
                    AsyncImage(Api.thumbUrl(c.items.first().id), null, contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize().shadow(8.dp, RoundedCornerShape(14.dp)).clip(RoundedCornerShape(14.dp))
                            .border(3.dp, if (on) MaterialTheme.colorScheme.primary else Color.White, RoundedCornerShape(14.dp))
                            .clickable { picked = c.items.sortedByDescending { it.takenAt } })
                    if (c.items.size > 1) Box(Modifier.align(Alignment.TopEnd).offset(10.dp, (-10).dp).heightIn(min = 24.dp).widthIn(min = 24.dp)
                        .clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.primary).padding(horizontal = 6.dp), contentAlignment = Alignment.Center) {
                        Text("${c.items.size}", color = MaterialTheme.colorScheme.onPrimary, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                }
            }
        }
        // Floating glass controls.
        Row(Modifier.padding(top = statusBarTop() + 6.dp, start = 16.dp, end = 16.dp).fillMaxWidth().height(52.dp)
            .glass(shape = RoundedCornerShape(26.dp)), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "返回") }
            Text("地點", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
            Text("${pts.size} 項有位置", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(end = 16.dp))
        }
        Column(Modifier.align(Alignment.CenterEnd).padding(end = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            MapButton(Icons.Filled.Add, "放大") { zoomBy(1) }
            MapButton(Icons.Filled.Remove, "縮小") { zoomBy(-1) }
            MapButton(Icons.Filled.FitScreen, "顯示全部") { picked = null; fit() }
        }
        // The credit rides up with the photo panel instead of jumping.
        val creditLift by androidx.compose.animation.core.animateDpAsState(if (picked != null) 252.dp + 16.dp else 0.dp, Motion.enter(), label = "credit")
        Text("© OpenStreetMap 貢獻者", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.align(Alignment.BottomStart).padding(start = 10.dp, bottom = contentBottom(creditLift)))
        if (all != null && pts.isEmpty()) Column(Modifier.align(Alignment.Center).padding(32.dp).glass(strong = true, shape = RoundedCornerShape(20.dp))) {
            EmptyState(Icons.Outlined.LocationOff, "沒有含位置的相片", "相片的 EXIF 有 GPS 才會出現在地圖上。")
        }
        // The panel keeps the last place while it slides away.
        var last by remember { mutableStateOf(picked) }
        if (picked != null) last = picked
        Appear(picked != null, Modifier.align(Alignment.BottomCenter), Motion.bottomEnter, Motion.bottomExit) { Swap(last.orEmpty()) { items ->
            Column(Modifier.align(Alignment.BottomCenter).padding(start = 8.dp, end = 8.dp, bottom = contentBottom()).fillMaxWidth().height(252.dp)
                .glass(strong = true, shape = RoundedCornerShape(28.dp))) {
                Box(Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp, bottom = 10.dp).size(32.dp, 4.dp).clip(RoundedCornerShape(2.dp)).background(MaterialTheme.colorScheme.outline))
                val days = items.mapNotNull { it.day }
                Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.Bottom) {
                    Text(items.groupingBy { it.folder.substringAfterLast('/') }.eachCount().maxByOrNull { it.value }?.key?.ifEmpty { null } ?: "這裡", style = MaterialTheme.typography.titleLarge)
                    Spacer(Modifier.width(8.dp))
                    Text(listOfNotNull(if (days.isNotEmpty()) dateRange(days.min(), days.max()) else null, "${items.size} 項").joinToString(" · "), color = MaterialTheme.colorScheme.outline,
                        modifier = Modifier.padding(bottom = 2.dp))
                }
                LazyVerticalGrid(GridCells.Fixed(4), contentPadding = PaddingValues(12.dp), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    itemsIndexed(items, key = { _, a -> a.id }) { i, a ->
                        Thumb(a, Modifier.aspectRatio(1f).clip(RoundedCornerShape(10.dp)).clickable { openViewer(nav, items, i) })
                    }
                }
            }
        } }
    }
}

@Composable
private fun MapButton(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(48.dp).glass(shape = RoundedCornerShape(16.dp)).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label)
    }
}
