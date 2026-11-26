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
import androidx.activity.compose.BackHandler
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Dp
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.material.icons.filled.Close
import androidx.compose.ui.platform.LocalConfiguration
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
import org.maplibre.android.style.expressions.Expression
import org.maplibre.android.style.layers.CircleLayer
import org.maplibre.android.style.layers.PropertyFactory.circleColor
import org.maplibre.android.style.layers.PropertyFactory.circleOpacity
import org.maplibre.android.style.layers.PropertyFactory.circleRadius
import org.maplibre.android.style.layers.PropertyFactory.circleStrokeColor
import org.maplibre.android.style.layers.PropertyFactory.circleStrokeWidth
import org.maplibre.android.style.sources.GeoJsonSource
import org.maplibre.geojson.Feature
import org.maplibre.geojson.FeatureCollection
import org.maplibre.geojson.Point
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
    val bg = MaterialTheme.colorScheme.background.toArgb()
    val view = remember {
        MapLibre.getInstance(ctx)
        // The page colour while tiles load, instead of MapLibre's grey flash.
        MapView(ctx, MapLibreMapOptions.createFromAttributes(ctx).textureMode(true).foregroundLoadColor(bg).logoEnabled(false).attributionEnabled(false).compassEnabled(false))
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

/** A still map framing [spots] ([lat, lon, photos] each) as dots sized by photo count: where the photos were taken. */
@Composable
fun SpotMap(spots: List<List<Double>>, modifier: Modifier) = NekoMap(modifier, interactive = false) { map ->
    map.getStyle { style ->
        val most = spots.maxOf { it[2] }
        style.addSource(GeoJsonSource("spots", FeatureCollection.fromFeatures(spots.map { (lat, lon, n) ->
            Feature.fromGeometry(Point.fromLngLat(lon, lat)).apply { addNumberProperty("r", 4 + 8 * kotlin.math.sqrt(n / most)) } // area grows with photos
        })))
        style.addLayer(CircleLayer("spots", "spots").withProperties(circleRadius(Expression.get("r")), circleColor("#81C995"), // the places badge's green
            circleOpacity(.85f), circleStrokeColor(android.graphics.Color.WHITE), circleStrokeWidth(1.5f)))
    }
    val points = spots.map { LatLng(it[0], it[1]) }
    // One cell can't make bounds; show it at city scale instead.
    if (points.size == 1) map.moveCamera(CameraUpdateFactory.newLatLngZoom(points[0], 9.0))
    else map.moveCamera(CameraUpdateFactory.newLatLngBounds(LatLngBounds.Builder().includes(points).build(), 48))
}

// A fresh connection each time: a pooled socket can outlive the network going away.
private val probe by lazy { okhttp3.OkHttpClient.Builder().callTimeout(4, java.util.concurrent.TimeUnit.SECONDS).connectionPool(okhttp3.ConnectionPool(0, 1, java.util.concurrent.TimeUnit.SECONDS)).build() }

/** Whether the tile server answers; MapLibre itself just leaves missing tiles blank. */
private suspend fun tilesReachable() = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
    runCatching { probe.newCall(okhttp3.Request.Builder().url("https://tiles.openfreemap.org/styles/dark").head().build()).execute().close() }.isSuccess
}

private val SHEET_START = 252.dp
private val SHEET_MIN = 96.dp
private val SHEET_CLOSE = 160.dp

// shortcut: process-memory copy so coming back from the viewer redraws pins and the open place at once; fine for one map page.
private var placesCache: List<Asset>? = null

/** Keeps the open place across a trip to the viewer (the page is rebuilt on return), so its photo can fly back into the panel. */
private val pickedSaver = Saver<List<Asset>?, ArrayList<String>>(
    save = { it?.mapTo(ArrayList()) { a -> a.id } },
    restore = { ids -> placesCache?.filter { it.id in ids }?.sortedByDescending { it.takenAt }?.ifEmpty { null } })
private val dpSaver = Saver<Dp, Float>(save = { it.value }, restore = { it.dp })

private class Cluster(val items: MutableList<Asset>, var x: Float, var y: Float)

@Composable
fun PlacesScreen(nav: NavHostController) {
    var all by remember { mutableStateOf(placesCache) }
    LaunchedEffect(Unit) { attempt { all = Api.places().filter { it.lat != null && it.lon != null && it.id !in Marks.deleted }; placesCache = all } }
    var map by remember { mutableStateOf<MapLibreMap?>(null) }
    // Bumped on every camera frame so the Compose pins follow the map.
    var moved by remember { mutableIntStateOf(0) }
    var picked by rememberSaveable(stateSaver = pickedSaver) { mutableStateOf(null) }
    // Where the map was looking (lat, lon, zoom), so returning from a photo doesn't jump back to the overview.
    var camera by rememberSaveable { mutableStateOf<DoubleArray?>(null) }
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
    val restore = remember { camera } // only a position saved before this page was rebuilt
    LaunchedEffect(all, map) {
        val c = restore
        if (c != null) map?.moveCamera(CameraUpdateFactory.newLatLngZoom(LatLng(c[0], c[1]), c[2])) else fit(animate = false)
    }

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

    // Photo panel height: dragged freely between SHEET_MIN and 3/4 of the screen, reset on each new open.
    var sheetH by rememberSaveable(stateSaver = dpSaver) { mutableStateOf(SHEET_START) }
    val sheetMax = LocalConfiguration.current.screenHeightDp.dp * 0.75f
    val sheetDrag = rememberDraggableState { d -> sheetH = (sheetH - with(density) { d.toDp() }).coerceIn(SHEET_MIN, sheetMax) }
    BackHandler(picked != null) { picked = null }

    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().pageBackdrop()) {
            NekoMap(Modifier.fillMaxSize()) { m ->
                m.addOnMapClickListener { if (picked != null) { picked = null; true } else false }
                m.addOnCameraMoveListener { moved++ }
                m.addOnCameraIdleListener {
                    moved++; settled++
                    m.cameraPosition.target?.let { t -> camera = doubleArrayOf(t.latitude, t.longitude, m.cameraPosition.zoom) }
                }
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
                            .clickable { if (picked == null) sheetH = SHEET_START; picked = c.items.sortedByDescending { it.takenAt } })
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
        // The credit rides up with the photo panel (and follows it while dragged) instead of jumping.
        val shown = smooth(if (picked != null) 1f else 0f)
        Text(MapCredit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.align(Alignment.BottomStart).padding(start = 10.dp, bottom = contentBottom((sheetH + 16.dp) * shown)))
        if (all != null && pts.isEmpty()) Column(Modifier.align(Alignment.Center).padding(32.dp).glass(strong = true, shape = RoundedCornerShape(20.dp))) {
            EmptyState(Icons.Outlined.LocationOff, "沒有含位置的相片", "相片的 EXIF 有 GPS 才會出現在地圖上。")
        }
        // The panel keeps the last place while it slides away.
        var last by remember { mutableStateOf(picked) }
        if (picked != null) last = picked
        Appear(picked != null, Modifier.align(Alignment.BottomCenter), Motion.bottomEnter, Motion.bottomExit) { Swap(last.orEmpty()) { items ->
            Column(Modifier.align(Alignment.BottomCenter).padding(start = 8.dp, end = 8.dp, bottom = contentBottom()).fillMaxWidth().height(sheetH)
                .glass(strong = true, shape = RoundedCornerShape(28.dp))) {
                // Drag the handle and title to resize; pulling it low closes the panel.
                Column(Modifier.fillMaxWidth().draggable(sheetDrag, Orientation.Vertical, onDragStopped = { if (sheetH < SHEET_CLOSE) picked = null })) {
                    Box(Modifier.align(Alignment.CenterHorizontally).padding(top = 10.dp, bottom = 10.dp).size(32.dp, 4.dp).clip(RoundedCornerShape(2.dp)).background(MaterialTheme.colorScheme.outline))
                    val days = items.mapNotNull { it.day }
                    Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.Bottom) {
                        Text(items.groupingBy { it.folder.substringAfterLast('/') }.eachCount().maxByOrNull { it.value }?.key?.ifEmpty { null } ?: "這裡", style = MaterialTheme.typography.titleLarge)
                        Spacer(Modifier.width(8.dp))
                        Text(listOfNotNull(if (days.isNotEmpty()) dateRange(days.min(), days.max()) else null, "${items.size} 項").joinToString(" · "), color = MaterialTheme.colorScheme.outline,
                            modifier = Modifier.padding(bottom = 2.dp).weight(1f))
                        IconButton(onClick = { picked = null }, Modifier.size(32.dp)) { Icon(Icons.Filled.Close, "關閉", Modifier.size(20.dp)) }
                    }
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
