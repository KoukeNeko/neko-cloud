package cloud.neko.app

import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import coil3.compose.LocalPlatformContext
import coil3.request.ImageRequest
import coil3.request.crossfade
import kotlinx.coroutines.launch

private val white = Color.White

@kotlin.OptIn(ExperimentalMaterial3Api::class)
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun ViewerScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val view = androidx.compose.ui.platform.LocalView.current
    val activity = androidx.activity.compose.LocalActivity.current
    DisposableEffect(Unit) {
        // The viewer is always dark, so the status bar icons must be light here.
        val ic = activity?.window?.let { androidx.core.view.WindowCompat.getInsetsController(it, view) }
        val was = ic?.isAppearanceLightStatusBars
        ic?.isAppearanceLightStatusBars = false; ic?.isAppearanceLightNavigationBars = false
        onDispose { if (was != null) { ic.isAppearanceLightStatusBars = was; ic.isAppearanceLightNavigationBars = was } }
    }
    val list = Viewer.list.filter { it.id !in Marks.deleted || Viewer.deleted }
    if (list.isEmpty()) { LaunchedEffect(Unit) { Viewer.open = false }; return }
    androidx.activity.compose.BackHandler { Viewer.open = false }
    val pager = rememberPagerState(initialPage = Viewer.start.coerceIn(0, list.lastIndex)) { list.size }
    LaunchedEffect(pager.currentPage) { Viewer.start = pager.currentPage } // so it reopens on the same photo after the editor
    var chrome by remember { mutableStateOf(true) }
    var scrubbing by remember { mutableStateOf(false) }
    var info by remember { mutableStateOf(false) }
    var pickAlbum by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var motion by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val a = list[pager.currentPage.coerceIn(0, list.lastIndex)]
    LaunchedEffect(Unit) { Marks.loadFavs(); Marks.loadRoles() }
    val canWrite = a.libraryId !in Marks.viewOnly
    LaunchedEffect(a.id) { motion = false }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        HorizontalPager(pager, Modifier.fillMaxSize().layerBackdrop(LocalBackdrop.current), key = { list[it].id }, beyondViewportPageCount = 1) { page ->
            val item = list[page]
            if (item.isVideo) VideoPage(item, active = page == pager.currentPage) { chrome = !chrome }
            else ZoomImage(item, active = page == pager.currentPage) { chrome = !chrome }
        }
        if (motion && a.motion) MotionClip(a) { motion = false }
        // The app bar's own pieces, drawn here because the viewer is a layer above the app's shared bars.
        Appear(chrome, Modifier.align(Alignment.TopCenter), Motion.chromeEnter, Motion.chromeExit) { ViewerTheme { Column(Modifier.fillMaxWidth().appBarBacking()) {
            BarRow(nav = true) {
                BarButton(Icons.AutoMirrored.Filled.ArrowBack, "返回") { Viewer.open = false }
                Column(Modifier.weight(1f).padding(start = 8.dp)) {
                    BarTitle(a.time?.let { "${it.monthValue}月${it.dayOfMonth}日 %02d:%02d".format(it.hour, it.minute) } ?: a.name, small = true)
                    Text(a.place ?: a.folder.substringAfterLast('/').ifEmpty { a.name }, color = white.copy(alpha = .85f), style = MaterialTheme.typography.bodySmall, maxLines = 1)
                }
                if (a.motion) TextButton(onClick = { motion = !motion }) {
                    Icon(Icons.Outlined.MotionPhotosOn, null, tint = white, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(if (motion) "停止" else "動態", color = white)
                }
                if (!Viewer.deleted) {
                    val fav = a.id in Marks.favs
                    BarButton(if (fav) Icons.Filled.Star else Icons.Outlined.StarOutline, if (fav) "取消我的最愛" else "加入我的最愛", tint = if (fav) Color(0xFFFFD54F) else white) {
                        scope.launch { attempt { Api.setFavorite(a.id, !fav); if (fav) Marks.favs -= a.id else Marks.favs += a.id } }
                    }
                }
            }
        } } }
        // Thumbnail strip for quick scrubbing, then the Material 3 Expressive floating toolbar; both fade with the chrome on a tap.
        Appear(chrome, Modifier.align(Alignment.BottomCenter).padding(bottom = barBottom()), Motion.chromeEnter, Motion.chromeExit) {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            if (list.size > 1) { Filmstrip(list, pager) { scrubbing = it }; Spacer(Modifier.height(12.dp)) }
            HorizontalFloatingToolbar(expanded = true, Modifier.glass(photo = true, shape = androidx.compose.foundation.shape.CircleShape),
                colors = FloatingToolbarDefaults.standardFloatingToolbarColors(toolbarContainerColor = Color.Transparent, toolbarContentColor = white),
                shape = androidx.compose.foundation.shape.CircleShape, expandedShadowElevation = 0.dp) {
                if (Viewer.deleted) {
                    if (canWrite) ChromeButton(Icons.Outlined.Restore, "還原") { scope.launch { attempt { Api.restorePhoto(a.id); Marks.deleted -= a.id; Viewer.list = Viewer.list - a; Toast.show("已還原") } } }
                    if (canWrite) ChromeButton(Icons.Outlined.DeleteForever, "永久刪除") { confirm = true }
                    if (!canWrite) ChromeButton(Icons.Outlined.Info, "資訊") { info = true }
                } else {
                    ChromeButton(Icons.Outlined.Share, "分享") { scope.launch { attempt { share(ctx, listOf(a)) } } }
                    if (!a.isVideo && canWrite) ChromeButton(Icons.Outlined.Tune, "編輯") { Editor.asset = a; nav.navigate("edit") }
                    ChromeButton(Icons.Outlined.LibraryAdd, "加入相簿") { pickAlbum = true }
                    ChromeButton(Icons.Outlined.Info, "資訊") { info = true }
                    if (canWrite) ChromeButton(Icons.Outlined.Delete, "刪除") { confirm = true }
                }
            }
            }
        }
    }
    if (info) GlassSheet(onDismissRequest = { info = false }) { InfoSheet(a) }
    if (pickAlbum) AlbumPicker(onDismiss = { pickAlbum = false }) { id -> pickAlbum = false; scope.launch { attempt { Api.addToAlbum(id, listOf(a.id)); Toast.show("已加入相簿") } } }
    if (confirm) GlassAlert(onDismissRequest = { confirm = false },
        title = { Text(if (Viewer.deleted) "永久刪除這個項目？" else "刪除這個項目？") },
        text = { Text(if (Viewer.deleted) "檔案會從 NAS 上移除，無法復原。" else "會移到「最近刪除」，之後可以還原。") },
        confirmButton = { TextButton(onClick = {
            confirm = false
            scope.launch { attempt {
                Api.deletePhoto(a.id, permanent = Viewer.deleted)
                if (Viewer.deleted) Viewer.list = Viewer.list - a else Marks.deleted += a.id
            } }
        }) { Text(if (Viewer.deleted) "永久刪除" else "刪除", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("取消") } })
}


private val STRIP_H = 52.dp
private val STRIP_W = 34.dp
private val STRIP_OPEN_GAP = 8.dp

/**
 * iOS-style thumbnail strip: drag it to scrub through the photos (the big photo follows the thumb in the middle),
 * tap one to jump there. While it moves every thumb is a narrow sliver; once it settles the middle one springs
 * open to the photo's own shape, pushing its neighbours aside.
 */
@Composable
private fun Filmstrip(list: List<Asset>, pager: androidx.compose.foundation.pager.PagerState, onScrub: (Boolean) -> Unit) {
    val density = androidx.compose.ui.platform.LocalDensity.current
    fun ratio(a: Asset) = if (a.width != null && a.height != null && a.width > 0 && a.height > 0) a.width.toFloat() / a.height else 1f
    fun openW(a: Asset) = (STRIP_H * ratio(a)).coerceIn(STRIP_W, STRIP_H * 2)
    var openIdx by remember { mutableIntStateOf(pager.currentPage) }
    val grow = remember { androidx.compose.animation.core.Animatable(1f) } // 0 = sliver, 1 = open
    fun width(i: Int) = if (i == openIdx) STRIP_W + (openW(list[i]) - STRIP_W) * grow.value else STRIP_W
    fun side(i: Int) = if (i == openIdx) STRIP_OPEN_GAP * grow.value else 0.dp // extra room either side of the open thumb
    fun half(i: Int) = with(density) { (width(i) + side(i) * 2).roundToPx() } / 2
    val strip = androidx.compose.foundation.lazy.rememberLazyListState(pager.currentPage, half(pager.currentPage))
    val scope = rememberCoroutineScope()
    val dragged by strip.interactionSource.collectIsDraggedAsState()
    // True from a finger on the strip until its fling settles: the strip leads the pager. Otherwise the pager leads.
    var leading by remember { mutableStateOf(false) }
    if (dragged) leading = true
    LaunchedEffect(strip.isScrollInProgress) { if (!strip.isScrollInProgress) leading = false }
    val middle by remember { derivedStateOf {
        val info = strip.layoutInfo; val c = (info.viewportStartOffset + info.viewportEndOffset) / 2
        info.visibleItemsInfo.firstOrNull { c in it.offset until it.offset + it.size }?.index
    } }
    LaunchedEffect(leading) { onScrub(leading) }
    val haptic = androidx.compose.ui.platform.LocalHapticFeedback.current
    LaunchedEffect(Unit) { snapshotFlow { middle }.collect { i ->
        if (leading && i != null && i != pager.currentPage) {
            haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.SegmentFrequentTick) // one tick per photo passed
            pager.scrollToPage(i)
        }
    } }
    var dragEnded by remember { mutableStateOf(false) }
    LaunchedEffect(pager.currentPage, leading) {
        if (leading) { dragEnded = true; grow.animateTo(0f, Motion.exit()); return@LaunchedEffect }
        val i = pager.currentPage.coerceIn(0, list.lastIndex)
        // Index-anchored scrolling (item i, offset half its width) keeps it centred however the widths change.
        // After a drag the old thumb already narrowed and the strip sits on the new one: don't steer back to the old.
        if (dragEnded) { dragEnded = false; grow.snapTo(0f); openIdx = i }
        else if (i != openIdx) { grow.animateTo(0f, Motion.exit()) { strip.requestScrollToItem(openIdx, half(openIdx)) }; openIdx = i }
        strip.animateScrollToItem(i, half(i))
        grow.animateTo(1f, androidx.compose.animation.core.spring(dampingRatio = 0.5f, stiffness = androidx.compose.animation.core.Spring.StiffnessMediumLow)) {
            strip.requestScrollToItem(i, half(i))
        }
    }
    androidx.compose.foundation.layout.BoxWithConstraints(Modifier.fillMaxWidth()) {
        androidx.compose.foundation.lazy.LazyRow(Modifier.fillMaxWidth().height(STRIP_H), strip,
            contentPadding = PaddingValues(horizontal = maxWidth / 2),
            horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
            flingBehavior = androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior(strip, androidx.compose.foundation.gestures.snapping.SnapPosition.Center)) {
            items(list.size, key = { list[it].id }) { i ->
                AsyncImage(Api.thumbUrl(list[i].id), null, contentScale = ContentScale.Crop,
                    modifier = Modifier.padding(horizontal = side(i)).width(width(i)).fillMaxHeight().clip(RoundedCornerShape(4.dp))
                        .clickable { scope.launch { pager.animateScrollToPage(i) } })
            }
        }
    }
}

@Composable
private fun ChromeButton(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, onClick: () -> Unit) {
    IconButton(onClick = onClick) { Icon(icon, label) }
}

@Composable
private fun ZoomImage(a: Asset, active: Boolean, light: Boolean = false, onTap: () -> Unit) {
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    var box by remember { mutableStateOf(androidx.compose.ui.unit.IntSize.Zero) }
    val ratio = if (a.width != null && a.height != null && a.width > 0 && a.height > 0) a.width.toFloat() / a.height else null
    // Zooms by [z] about [c] (so the spot under the fingers stays put), moves by [pan], and keeps the photo's edges on screen.
    fun zoomAt(c: Offset, z: Float, pan: Offset = Offset.Zero) {
        val s = (scale * z).coerceIn(1f, 6f)
        val w = box.width.toFloat(); val h = box.height.toFloat()
        val mid = Offset(w / 2, h / 2)
        val o = c - mid - (c - mid - offset) * (s / scale) + pan
        val (iw, ih) = if (ratio == null) w to h else if (w / h > ratio) h * ratio to h else w to w / ratio
        val mx = ((iw * s - w) / 2).coerceAtLeast(0f); val my = ((ih * s - h) / 2).coerceAtLeast(0f)
        scale = s; offset = Offset(o.x.coerceIn(-mx, mx), o.y.coerceIn(-my, my))
    }
    val pc = LocalPlatformContext.current
    // Show the cached thumbnail at once, then swap in the original.
    val req = remember(a.id) { ImageRequest.Builder(pc).data(Api.originalUrl(a.id)).crossfade(true).build() }
    Box(Modifier.fillMaxSize().onSizeChanged { box = it }
        .pointerInput(a.id) { detectTapGestures(onTap = { onTap() }, onDoubleTap = { if (scale > 1f) { scale = 1f; offset = Offset.Zero } else zoomAt(it, 2.5f) }) }
        .pointerInput(a.id) {
            // Pinch anywhere; drag only once zoomed, so an unzoomed swipe still turns the page.
            awaitEachGesture {
                awaitFirstDown(requireUnconsumed = false)
                do {
                    val e = awaitPointerEvent()
                    if (e.changes.count { it.pressed } > 1 || scale > 1f) {
                        val z = e.calculateZoom(); val pan = e.calculatePan()
                        if (z != 1f || pan != Offset.Zero) {
                            zoomAt(e.calculateCentroid(useCurrent = false), z, pan)
                            e.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    }
                } while (e.changes.any { it.pressed })
            }
        }, contentAlignment = Alignment.Center) {
        // A box the photo's own shape, so the square grid thumb can grow into it (and shrink back) as one piece.
        Box(if (ratio != null) Modifier.aspectRatio(ratio).then(if (active) Modifier.sharedPhoto(a.id) else Modifier) else Modifier.fillMaxSize()) {
            val fit = if (ratio != null) ContentScale.Crop else ContentScale.Fit // the box already has the photo's shape; Crop only matters mid-morph
            AsyncImage(Api.thumbUrl(a.id), null, contentScale = fit, modifier = Modifier.fillMaxSize())
            // [light] holds back the original for pages that come up mid-scrub; one already showing keeps it.
            var original by remember(a.id) { mutableStateOf(!light) }
            if (!light) original = true
            if (original) AsyncImage(req, a.name, contentScale = fit,
                modifier = Modifier.fillMaxSize().graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y })
        }
    }
}

@OptIn(UnstableApi::class)
@Composable
private fun VideoPage(a: Asset, active: Boolean, onTap: () -> Unit) {
    val ctx = LocalContext.current
    if (!active) {
        Box(Modifier.fillMaxSize()) { AsyncImage(Api.thumbUrl(a.id), null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize()) }
        return
    }
    val player = remember(a.id) {
        ExoPlayer.Builder(ctx).setMediaSourceFactory(DefaultMediaSourceFactory(OkHttpDataSource.Factory(Api.http))).build().apply {
            setMediaItem(MediaItem.fromUri(Api.originalUrl(a.id))); prepare(); playWhenReady = true
        }
    }
    DisposableEffect(player) { onDispose { player.release() } }
    val pad = Modifier.fillMaxSize().padding(bottom = navBarBottom() + 72.dp, top = statusBarTop() + 64.dp)
    // The poster under the player is what grows out of the grid thumb (a player surface can't fly between pages).
    val ratio = if (a.width != null && a.height != null && a.width > 0 && a.height > 0) a.width.toFloat() / a.height else null
    if (ratio != null) Box(pad, contentAlignment = Alignment.Center) {
        AsyncImage(Api.thumbUrl(a.id), null, contentScale = ContentScale.Crop, modifier = Modifier.aspectRatio(ratio).sharedPhoto(a.id))
    }
    AndroidView({ PlayerView(it).apply { this.player = player; setShowNextButton(false); setShowPreviousButton(false); setOnClickListener { onTap() } } }, pad)
}

/** Plays a motion photo's clip or a Live Photo's video over the still, looping; tap to stop. */
@OptIn(UnstableApi::class)
@Composable
private fun MotionClip(a: Asset, onDone: () -> Unit) {
    val ctx = LocalContext.current
    val player = remember(a.id) {
        ExoPlayer.Builder(ctx).setMediaSourceFactory(DefaultMediaSourceFactory(OkHttpDataSource.Factory(Api.http))).build().apply {
            setMediaItem(MediaItem.fromUri(Api.motionUrl(a.id))); repeatMode = androidx.media3.common.Player.REPEAT_MODE_ONE; volume = 0f; prepare(); playWhenReady = true
        }
    }
    DisposableEffect(player) { onDispose { player.release() } }
    AndroidView({ PlayerView(it).apply { this.player = player; useController = false; setShutterBackgroundColor(android.graphics.Color.TRANSPARENT); setOnClickListener { onDone() } } },
        Modifier.fillMaxSize())
}

@Composable
private fun InfoSheet(a: Asset) {
    Column(Modifier.verticalScroll(rememberScrollState())) {
        val t = a.time
        Column(Modifier.padding(horizontal = 16.dp)) {
            Text(t?.let { fullDate(it.toLocalDate()) } ?: "日期不明", style = MaterialTheme.typography.headlineSmall)
            if (t != null) Text((if (t.hour < 12) "上午 " else "下午 ") + "%d:%02d".format(if (t.hour % 12 == 0) 12 else t.hour % 12, t.minute), color = MaterialTheme.colorScheme.outline)
        }
        Spacer(Modifier.height(8.dp))
        InfoRow(if (a.isVideo) Icons.Outlined.Movie else Icons.Outlined.Image, a.name,
            listOfNotNull(if (a.width != null && a.height != null) "${a.width} × ${a.height}" else null, fmtBytes(a.size), if (a.isVideo) fmtDuration(a.durationMs) else null).joinToString(" · "))
        InfoRow(Icons.Outlined.Folder, a.folder.replace("/", " › ").ifEmpty { "（根目錄）" }, "在 NAS 上的位置")
        if (a.lat != null && a.lon != null) {
            InfoRow(Icons.Outlined.LocationOn, a.place ?: "%.4f, %.4f".format(a.lat, a.lon), if (a.place != null) "%.4f, %.4f".format(a.lat, a.lon) else "拍攝地點")
            Box(Modifier.padding(horizontal = 16.dp, vertical = 4.dp).fillMaxWidth().height(140.dp).clip(RoundedCornerShape(16.dp))) {
                TileMap(a.lat, a.lon, zoom = 14, Modifier.fillMaxSize())
                Icon(androidx.compose.material.icons.Icons.Filled.Place, null, tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.align(Alignment.Center).offset(y = (-14).dp).size(32.dp))
            }
            Text(MapCredit, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(start = 20.dp, top = 2.dp))
        }
    }
}

@Composable
private fun InfoRow(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, sub: String) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(sub) }, leadingContent = { Icon(icon, null, tint = MaterialTheme.colorScheme.outline) },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent))
}
