package cloud.neko.app

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.LocationOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import org.maplibre.android.MapLibre
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.maps.MapLibreMapOptions
import org.maplibre.android.maps.MapView
import kotlin.math.abs
import kotlin.math.roundToInt

/** Credit the vector map needs wherever it is shown. */
const val MapCredit = "© OpenFreeMap © OpenMapTiles © OpenStreetMap 貢獻者"

/**
 * A MapLibre map with OpenFreeMap's vector styles (no API key; the phone fetches map data for the area shown,
 * photos never leave the NAS). It renders into a TextureView so the glass bars can blur it.
 */
@Composable
fun NekoMap(modifier: Modifier = Modifier, interactive: Boolean = true, onReady: (MapLibreMap) -> Unit) {
    val ctx = LocalContext.current
    val dark = LocalDark.current
    val view = remember {
        MapLibre.getInstance(ctx)
        MapView(ctx, MapLibreMapOptions.createFromAttributes(ctx).textureMode(true).logoEnabled(false).attributionEnabled(false).compassEnabled(false))
            .apply { onCreate(null) }
    }
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val watch = LifecycleEventObserver { _, e ->
            when (e) {
                Lifecycle.Event.ON_START -> view.onStart()
                Lifecycle.Event.ON_RESUME -> view.onResume()
                Lifecycle.Event.ON_PAUSE -> view.onPause()
                Lifecycle.Event.ON_STOP -> view.onStop()
                else -> {}
            }
        }
        owner.lifecycle.addObserver(watch)
        onDispose { owner.lifecycle.removeObserver(watch); view.onPause(); view.onStop(); view.onDestroy() }
    }
    LaunchedEffect(view, dark) {
        view.getMapAsync { map ->
            map.uiSettings.apply {
                isRotateGesturesEnabled = false; isTiltGesturesEnabled = false // keep north up so pins and the grid read the same way
                if (!interactive) setAllGesturesEnabled(false)
            }
            map.setStyle("https://tiles.openfreemap.org/styles/" + if (dark) "dark" else "liberty")
            onReady(map)
        }
    }
    AndroidView({ view }, modifier)
}

/** A still map centred on one spot, for the photo info sheet. */
@Composable
fun TileMap(lat: Double, lon: Double, zoom: Int, modifier: Modifier) =
    NekoMap(modifier, interactive = false) { it.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(lat, lon), zoom - 1.0)) }

// A fresh connection each time: a pooled socket can outlive the network going away.
private val probe by lazy { okhttp3.OkHttpClient.Builder().callTimeout(4, java.util.concurrent.TimeUnit.SECONDS).connectionPool(okhttp3.ConnectionPool(0, 1, java.util.concurrent.TimeUnit.SECONDS)).build() }

/** Whether the tile server answers; MapLibre itself just leaves missing tiles blank. */
private suspend fun tilesReachable() = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
    runCatching { probe.newCall(okhttp3.Request.Builder().url("https://tiles.openfreemap.org/styles/dark").head().build()).execute().close() }.isSuccess
}

private class Cluster(val items: MutableList<Asset>, var x: Float, var y: Float)

@Composable
fun PlacesScreen(nav: NavHostController) {
    var all by remember { mutableStateOf<List<Asset>?>(null) }
    LaunchedEffect(Unit) { attempt { all = Api.places().filter { it.lat != null && it.lon != null && it.id !in Marks.deleted } } }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    // Bumped on every camera frame so the Compose pins follow the map.
    var moved by remember { mutableIntStateOf(0) }
    var picked by remember { mutableStateOf<List<Asset>?>(null) }
    // Re-checked each time the map settles, so the hint leaves once tiles can load again.
    var settled by remember { mutableIntStateOf(0) }
    var offline by remember { mutableStateOf(false) }
    LaunchedEffect(settled) { offline = !tilesReachable() }
    val density = LocalDensity.current
    val pts = all.orEmpty()

    fun fit(animate: Boolean) {
        val m = map ?: return
        if (pts.isEmpty()) return
        val update = if (pts.size == 1 || pts.all { it.lat == pts[0].lat && it.lon == pts[0].lon }) CameraUpdateFactory.newLatLngZoom(LatLng(pts[0].lat!!, pts[0].lon!!), 12.0)
        else CameraUpdateFactory.newLatLngBounds(LatLngBounds.Builder().includes(pts.map { LatLng(it.lat!!, it.lon!!) }).build(), with(density) { 72.dp.roundToPx() })
        if (animate) m.animateCamera(update, 600) else m.moveCamera(update)
    }
    LaunchedEffect(all, map) { if (picked == null) fit(animate = false) }

    // Merge pins closer than 64dp on screen.
    val clusters = remember(pts, map, moved) {
        val m = map ?: return@remember emptyList()
        val r = with(density) { 64.dp.toPx() }
        val out = mutableListOf<Cluster>()
        for (a in pts) {
            val p = m.projection.toScreenLocation(LatLng(a.lat!!, a.lon!!))
            val c = out.firstOrNull { abs(it.x - p.x) < r && abs(it.y - p.y) < r }
            if (c != null) c.items += a else out += Cluster(mutableListOf(a), p.x, p.y)
        }
        out
    }

    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().layerBackdrop(LocalBackdrop.current)) {
            NekoMap(Modifier.fillMaxSize()) { m ->
                m.addOnCameraMoveListener { moved++ }
                m.addOnCameraIdleListener { moved++; settled++ }
                map = m
            }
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
        Appear(offline, Modifier.align(Alignment.TopCenter).padding(top = statusBarTop() + 66.dp), Motion.topEnter, Motion.topExit) {
            Row(Modifier.glass(shape = RoundedCornerShape(20.dp)).padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Outlined.CloudOff, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.error)
                Text("離線中，只顯示看過的地圖區域", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(start = 8.dp))
            }
        }
        Column(Modifier.align(Alignment.CenterEnd).padding(end = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            MapButton(Icons.Filled.Add, "放大") { map?.animateCamera(CameraUpdateFactory.zoomIn(), 300) }
            MapButton(Icons.Filled.Remove, "縮小") { map?.animateCamera(CameraUpdateFactory.zoomOut(), 300) }
            MapButton(Icons.Filled.FitScreen, "顯示全部") { picked = null; fit(animate = true) }
        }
        // The credit rides up with the photo panel instead of jumping.
        val creditLift by androidx.compose.animation.core.animateDpAsState(if (picked != null) 252.dp + 16.dp else 0.dp, Motion.enter(), label = "credit")
        Text(MapCredit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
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
