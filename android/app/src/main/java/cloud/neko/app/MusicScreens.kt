package cloud.neko.app

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController

val MusicMint = Color(0xFF7CE3A0)
val MusicGold = Color(0xFFFFB74D)
val MusicViolet = Color(0xFFC58AF9)

/**
 * Procedural audiophile album artwork so every Hi-Res / DSD album renders crisply offline
 * while staying ready to swap in remote Coil AsyncImage covers when NAS music indexing lands.
 */
@Composable
fun AlbumArtwork(
    album: MusicAlbum,
    modifier: Modifier = Modifier,
    cornerRadius: Dp = 18.dp,
    showLabels: Boolean = true,
    large: Boolean = false,
) {
    Box(
        modifier
            .clip(RoundedCornerShape(cornerRadius))
            .background(
                Brush.radialGradient(
                    colors = listOf(album.primaryColor, album.secondaryColor, album.deepColor),
                ),
            ),
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val r = size.minDimension * 0.30f
            val c = Offset(size.width * 0.62f, size.height * 0.52f)
            drawCircle(color = Color.White.copy(alpha = 0.06f), radius = r * 1.42f, center = c)
            drawCircle(color = Color.White.copy(alpha = 0.14f), radius = r, center = c)
            drawCircle(color = album.deepColor.copy(alpha = 0.45f), radius = r * 0.24f, center = c)
        }
        if (showLabels) {
            Text(
                album.artist.uppercase(),
                fontSize = if (large) 14.sp else 9.5.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.sp,
                color = Color.White.copy(alpha = 0.88f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.align(Alignment.TopStart).padding(if (large) 16.dp else 10.dp),
            )
            Box(
                Modifier
                    .align(Alignment.BottomStart)
                    .padding(if (large) 16.dp else 9.dp)
                    .clip(RoundedCornerShape(if (large) 8.dp else 6.dp))
                    .background(Color(0xCC0F1113))
                    .padding(horizontal = if (large) 10.dp else 7.dp, vertical = if (large) 4.dp else 2.5.dp),
            ) {
                Text(
                    if (large) "MASTER ${album.formatBadge}" else album.formatBadge,
                    fontFamily = FontFamily.Monospace,
                    fontSize = if (large) 11.sp else 9.5.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color(0xFFE8EAED),
                )
            }
        }
    }
}

/**
 * Main Music tab: strictly aligned to Neko Cloud Android's Albums Bento & borderless Theme.kt cards.
 */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun MusicScreen(nav: NavHostController) {
    val cs = MaterialTheme.colorScheme
    val progress by Backup.progress.collectAsState()
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var activeFilter by remember { mutableStateOf<String?>(null) } // "hires", "recent", "fav"

    val filteredAlbums = remember(query, activeFilter) {
        val base = when (activeFilter) {
            "hires" -> MusicStore.albums.filter { it.isHiRes }
            "fav" -> {
                val favAlbumIds = MusicStore.tracks.filter { MusicStore.isFavorite(it.id) }.map { it.albumId }.toSet()
                MusicStore.albums.filter { it.id in favAlbumIds }
            }
            else -> MusicStore.albums
        }
        if (query.isBlank()) base
        else base.filter {
            it.title.contains(query, ignoreCase = true) ||
                it.artist.contains(query, ignoreCase = true) ||
                it.fullFormat.contains(query, ignoreCase = true)
        }
    }

    val currentAlbumId = MusicStore.currentTrack.albumId

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            modifier = Modifier.fillMaxSize().pageBackdrop(),
            contentPadding = PaddingValues(
                top = contentTop(),
                bottom = contentBottom(NavBarHeight + 76.dp),
            ),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            // Bento Smart Collections (mirrors Albums.kt SmartTiles)
            item("bento") {
                Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(Modifier.height(228.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        // Left tall Cookie card: Hi-Res Master
                        Box(
                            Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .clip(RoundedCornerShape(26.dp))
                                .background(cs.surfaceContainer)
                                .then(
                                    if (activeFilter == "hires") Modifier.border(1.5.dp, cs.primary, RoundedCornerShape(26.dp))
                                    else Modifier,
                                )
                                .clickable { activeFilter = if (activeFilter == "hires") null else "hires" }
                                .padding(16.dp),
                        ) {
                            Box(
                                Modifier
                                    .size(44.dp)
                                    .clip(MaterialShapes.Cookie9Sided.toShape())
                                    .background(MusicGold),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.Filled.GraphicEq, null, Modifier.size(22.dp), tint = Color(0xFF181B1E))
                            }
                            Column(Modifier.align(Alignment.BottomStart)) {
                                Text("Hi-Res 母帶", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                                Text(
                                    "${MusicStore.albums.count { it.isHiRes }} 張",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = cs.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }

                        // Right stacked cards: Recent + Favorites
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Box(
                                Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(26.dp))
                                    .background(cs.surfaceContainer)
                                    .then(
                                        if (activeFilter == "recent") Modifier.border(1.5.dp, cs.primary, RoundedCornerShape(26.dp))
                                        else Modifier,
                                    )
                                    .clickable { activeFilter = if (activeFilter == "recent") null else "recent" }
                                    .padding(14.dp),
                            ) {
                                Box(
                                    Modifier
                                        .size(34.dp)
                                        .clip(MaterialShapes.Clover4Leaf.toShape())
                                        .background(MusicViolet),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.Filled.History, null, Modifier.size(18.dp), tint = Color(0xFF181B1E))
                                }
                                Column(Modifier.align(Alignment.BottomStart)) {
                                    Text("最近播放", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                                    Text("${MusicStore.queue.size} 首", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                                }
                            }

                            Box(
                                Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(26.dp))
                                    .background(cs.surfaceContainer)
                                    .then(
                                        if (activeFilter == "fav") Modifier.border(1.5.dp, cs.primary, RoundedCornerShape(26.dp))
                                        else Modifier,
                                    )
                                    .clickable { activeFilter = if (activeFilter == "fav") null else "fav" }
                                    .padding(14.dp),
                            ) {
                                Column(Modifier.align(Alignment.BottomStart)) {
                                    Text("我的最愛", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                                    Text("${MusicStore.favorites.size} 首", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                                }
                            }
                        }
                    }

                    // 3 Tool Chips (mirrors Albums.kt ToolChip)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        MusicToolChip(Icons.Outlined.GraphicEq, "訊號路徑", Modifier.weight(1f)) {
                            MusicStore.openPlayerAt(NowPlayingTab.SIGNAL)
                        }
                        MusicToolChip(Icons.Outlined.Tune, "參數 EQ", Modifier.weight(1f)) {
                            MusicStore.openPlayerAt(NowPlayingTab.EQ)
                        }
                        MusicToolChip(Icons.Outlined.Folder, "資料夾", Modifier.weight(1f)) {
                            nav.navigate("music-folders")
                        }
                    }
                }
            }

            // Album shelf header
            item("albums-header") {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        when (activeFilter) {
                            "hires" -> "Hi-Res 無損母帶"
                            "recent" -> "最近播放專輯"
                            "fav" -> "我的最愛專輯"
                            else -> "我的專輯"
                        },
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                    )
                    if (activeFilter != null) {
                        Text(
                            "顯示全部",
                            style = MaterialTheme.typography.labelLarge,
                            color = cs.primary,
                            modifier = Modifier.clickable { activeFilter = null },
                        )
                    } else {
                        Text(
                            "全部 ${filteredAlbums.size} 張",
                            style = MaterialTheme.typography.labelLarge,
                            color = cs.primary,
                        )
                    }
                }
            }

            // 2-Column Album Grid
            items(filteredAlbums.chunked(2), key = { row -> row.joinToString("-") { it.id } }) { row ->
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    row.forEach { album ->
                        val active = album.id == currentAlbumId
                        Column(
                            Modifier
                                .weight(1f)
                                .clip(RoundedCornerShape(22.dp))
                                .background(cs.surfaceContainer)
                                .then(
                                    if (active) Modifier.border(1.5.dp, cs.primary, RoundedCornerShape(22.dp))
                                    else Modifier,
                                )
                                .clickable { nav.navigate("music-album/${album.id}") }
                                .padding(10.dp),
                        ) {
                            AlbumArtwork(album, Modifier.fillMaxWidth().aspectRatio(1f), cornerRadius = 14.dp)
                            Text(
                                album.title,
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 8.dp),
                            )
                            Text(
                                album.artist,
                                style = MaterialTheme.typography.bodySmall,
                                color = cs.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    if (row.size == 1) Spacer(Modifier.weight(1f))
                }
            }

            // Quick Lossless Tracks list
            item("tracks-header") {
                SectionTitle("精選無損曲目")
            }
            items(MusicStore.tracks.take(4), key = { "q-${it.id}" }) { track ->
                val playing = track.id == MusicStore.currentTrack.id
                MusicTrackRow(
                    track = track,
                    playing = playing,
                    onClick = { MusicStore.playTrack(track, openPlayer = true) },
                    onFav = { MusicStore.toggleFavorite(track.id) },
                    modifier = Modifier.padding(horizontal = 16.dp),
                )
            }
        }

        // Top Bar (matches real Android app)
        if (searching) {
            GlassTopBar(
                bar = {
                    BarButton(Icons.AutoMirrored.Filled.ArrowBack, "返回") {
                        searching = false
                        query = ""
                    }
                    Box(
                        Modifier
                            .weight(1f)
                            .padding(horizontal = 6.dp)
                            .height(40.dp)
                            .clip(CircleShape)
                            .background(cs.surfaceContainerHigh)
                            .padding(horizontal = 14.dp),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        if (query.isEmpty()) {
                            Text("搜尋音樂", style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                        }
                        BasicTextField(
                            value = query,
                            onValueChange = { query = it },
                            singleLine = true,
                            textStyle = MaterialTheme.typography.bodyMedium.copy(color = cs.onSurface),
                            cursorBrush = SolidColor(cs.primary),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    if (query.isNotEmpty()) {
                        BarButton(Icons.Filled.Close, "清除") { query = "" }
                    }
                },
            )
        } else {
            GlassTopBar(
                title = "音樂",
                actions = {
                    // Live sample rate pill (tapping opens Signal Path)
                    Row(
                        Modifier
                            .padding(end = 4.dp)
                            .clip(CircleShape)
                            .background(if (MusicStore.isBitPerfect) MusicMint.copy(alpha = 0.14f) else cs.primaryContainer)
                            .clickable { MusicStore.openPlayerAt(NowPlayingTab.SIGNAL) }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Box(
                            Modifier
                                .size(6.dp)
                                .clip(CircleShape)
                                .background(if (MusicStore.isBitPerfect) MusicMint else cs.primary),
                        )
                        Text(
                            MusicStore.currentTrack.sampleRateLabel.replace(" ", ""),
                            fontFamily = FontFamily.Monospace,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                            color = if (MusicStore.isBitPerfect) MusicMint else cs.primary,
                        )
                    }
                    BarButton(Icons.Filled.Search, "搜尋") { searching = true }
                    BarAvatar(progress?.fraction) { nav.navigate("account") }
                },
            )
        }
    }

    // Digital Booklet PDF Sheet (if opened from anywhere)
    MusicStore.bookletAlbumId?.let { id ->
        DigitalBookletSheet(album = MusicStore.albumById(id), onDismiss = { MusicStore.bookletAlbumId = null })
    }
}

@Composable
private fun MusicToolChip(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Row(
        modifier
            .height(50.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surfaceContainer)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
    ) {
        Icon(icon, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
        Text(
            label,
            style = MaterialTheme.typography.labelLarge,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(start = 6.dp),
        )
    }
}

/**
 * Album Detail Screen with Hi-Res / DR14 / CUE metadata, Play / Shuffle / Booklet / Offline Cache, and tracklist.
 */
@Composable
fun MusicAlbumScreen(nav: NavHostController, id: String) {
    val cs = MaterialTheme.colorScheme
    val album = MusicStore.albumById(id)
    val tracks = MusicStore.tracksForAlbum(id)
    val totalSec = tracks.sumOf { it.durationSec }
    val cached = MusicStore.isAlbumCached(id)

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            modifier = Modifier.fillMaxSize().pageBackdrop(),
            contentPadding = PaddingValues(top = contentTop(), bottom = contentBottom(76.dp)),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            item("hero") {
                Column(Modifier.padding(horizontal = 16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        AlbumArtwork(album, Modifier.size(108.dp), cornerRadius = 20.dp)
                        Column(Modifier.weight(1f)) {
                            Text(album.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 2)
                            Text(album.artist, style = MaterialTheme.typography.titleSmall, color = cs.primary, fontWeight = FontWeight.SemiBold)
                            Text(
                                "${album.year} · ${album.genre} · ${tracks.size} 首 · ${formatDuration(totalSec)}",
                                style = MaterialTheme.typography.bodySmall,
                                color = cs.onSurfaceVariant,
                                modifier = Modifier.padding(top = 4.dp),
                            )
                            Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                FormatPill(album.fullFormat, MusicMint.copy(alpha = 0.14f), MusicMint)
                                FormatPill(album.drBadge, cs.primaryContainer, cs.primary)
                                if (album.hasCue) FormatPill("CUE", cs.surfaceContainerHigh, cs.onSurface)
                            }
                        }
                    }

                    // Action row
                    Row(Modifier.fillMaxWidth().padding(top = 16.dp, bottom = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(
                            Modifier
                                .weight(1.25f)
                                .height(44.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(cs.primary)
                                .clickable { MusicStore.playAlbum(id, shuffled = false) },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center,
                        ) {
                            Icon(Icons.Filled.PlayArrow, null, Modifier.size(18.dp), tint = cs.onPrimary)
                            Spacer(Modifier.width(5.dp))
                            Text("播放全部", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.Bold, color = cs.onPrimary)
                        }
                        Row(
                            Modifier
                                .weight(1f)
                                .height(44.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(cs.surfaceContainer)
                                .clickable { MusicStore.playAlbum(id, shuffled = true) },
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center,
                        ) {
                            Icon(Icons.Filled.Shuffle, null, Modifier.size(17.dp), tint = cs.onSurface)
                            Spacer(Modifier.width(5.dp))
                            Text("隨機", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold)
                        }
                        if (album.hasBooklet) {
                            Box(
                                Modifier
                                    .size(44.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .background(cs.surfaceContainer)
                                    .clickable { MusicStore.bookletAlbumId = id },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(Icons.AutoMirrored.Outlined.MenuBook, "數位冊頁", Modifier.size(20.dp), tint = cs.primary)
                            }
                        }
                        Box(
                            Modifier
                                .size(44.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(if (cached) MusicMint.copy(alpha = 0.14f) else cs.surfaceContainer)
                                .clickable { MusicStore.toggleAlbumCache(id) },
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                if (cached) Icons.Filled.DownloadDone else Icons.Outlined.Download,
                                "離線快取",
                                Modifier.size(20.dp),
                                tint = if (cached) MusicMint else cs.onSurface,
                            )
                        }
                    }
                }
            }

            items(tracks, key = { it.id }) { track ->
                MusicTrackRow(
                    track = track,
                    playing = track.id == MusicStore.currentTrack.id,
                    onClick = { MusicStore.playTrack(track, openPlayer = true) },
                    onFav = { MusicStore.toggleFavorite(track.id) },
                    modifier = Modifier.padding(horizontal = 16.dp),
                )
            }
        }

        GlassTopBar(
            title = "專輯詳情",
            navIcon = Icons.AutoMirrored.Filled.ArrowBack,
            onNav = { nav.popBackStack() },
            actions = {
                if (album.hasBooklet) {
                    BarButton(Icons.AutoMirrored.Outlined.MenuBook, "數位冊頁") { MusicStore.bookletAlbumId = id }
                }
            },
        )
    }

    MusicStore.bookletAlbumId?.let { bId ->
        DigitalBookletSheet(album = MusicStore.albumById(bId), onDismiss = { MusicStore.bookletAlbumId = null })
    }
}

@Composable
private fun FormatPill(text: String, bg: Color, fg: Color) {
    Box(
        Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .padding(horizontal = 7.dp, vertical = 2.5.dp),
    ) {
        Text(text, fontFamily = FontFamily.Monospace, fontSize = 10.sp, fontWeight = FontWeight.Bold, color = fg)
    }
}

@Composable
fun MusicTrackRow(
    track: MusicTrack,
    playing: Boolean,
    onClick: () -> Unit,
    onFav: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val cs = MaterialTheme.colorScheme
    val fav = MusicStore.isFavorite(track.id)
    Row(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(if (playing) cs.primaryContainer else cs.surfaceContainer)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            "%02d".format(track.trackNo),
            fontFamily = FontFamily.Monospace,
            fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
            color = if (playing) cs.primary else cs.outline,
            modifier = Modifier.width(22.dp),
        )
        Column(Modifier.weight(1f)) {
            Text(
                track.title,
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.SemiBold,
                color = if (playing) cs.primary else cs.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                buildString {
                    if (track.isCueSplit) append("CUE · ")
                    append("${track.formatLabel} · ${track.drLabel}")
                },
                fontFamily = FontFamily.Monospace,
                fontSize = 10.5.sp,
                color = cs.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            formatDuration(track.durationSec),
            fontFamily = FontFamily.Monospace,
            fontSize = 11.5.sp,
            color = cs.onSurfaceVariant,
        )
        IconButton(onClick = onFav, modifier = Modifier.size(32.dp)) {
            Icon(
                if (fav) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                "最愛",
                Modifier.size(18.dp),
                tint = if (fav) cs.primary else cs.onSurfaceVariant,
            )
        }
    }
}

/**
 * Digital Booklet PDF Bottom Sheet: archival paper liner notes & mastering studio credits.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DigitalBookletSheet(album: MusicAlbum, onDismiss: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val pages = album.bookletPages.ifEmpty {
        listOf(
            BookletPage(
                kicker = "Neko Cloud Archive",
                title = album.title.uppercase(),
                body = "${album.artist} · ${album.year} · ${album.fullFormat} (${album.drBadge})",
                credits = listOf("FORMAT" to album.fullFormat, "DYNAMIC RANGE" to album.drBadge),
                footerLeft = "DIGITAL BOOKLET",
            ),
        )
    }
    var pageIndex by remember { mutableIntStateOf(0) }
    val page = pages[pageIndex.coerceIn(0, pages.lastIndex)]

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = Color.Transparent,
        dragHandle = null,
        contentWindowInsets = { WindowInsets(0) },
    ) {
        Column(Modifier.glass(strong = true, shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).padding(bottom = barBottom())) {
            BottomSheetDefaults.DragHandle(Modifier.align(Alignment.CenterHorizontally))
            Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                Column(Modifier.weight(1f)) {
                    Text("Booklet.pdf", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    Text("${album.title} · ${album.year}", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                }
                IconButton(onClick = onDismiss) {
                    Icon(Icons.Filled.Close, "關閉")
                }
            }

            // Archival paper PDF canvas
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(18.dp))
                    .background(Color(0xFFECE7DC))
                    .padding(18.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text(page.kicker.uppercase(), fontFamily = FontFamily.Monospace, fontSize = 10.sp, letterSpacing = 1.2.sp, color = Color(0xFF6B5E4C))
                Text(page.title, fontSize = 18.sp, fontWeight = FontWeight.Bold, color = Color(0xFF161412))
                Text(page.body, fontSize = 12.5.sp, lineHeight = 19.sp, color = Color(0xFF3A342C))

                HorizontalDivider(color = Color(0x281C1A17))

                page.credits.chunked(2).forEach { pair ->
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        pair.forEach { (role, name) ->
                            Column(Modifier.weight(1f)) {
                                Text(role, fontFamily = FontFamily.Monospace, fontSize = 9.sp, color = Color(0xFF6B5E4C))
                                Text(name, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color(0xFF161412))
                            }
                        }
                        if (pair.size == 1) Spacer(Modifier.weight(1f))
                    }
                }

                HorizontalDivider(color = Color(0x241C1A17))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(page.footerLeft, fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = Color(0xFF6B5E4C))
                    Text("PAGE %02d / %02d".format(pageIndex + 1, pages.size), fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = Color(0xFF6B5E4C))
                }
            }

            // Page switcher
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                FilledTonalIconButton(
                    onClick = { if (pageIndex > 0) pageIndex-- },
                    enabled = pageIndex > 0,
                ) {
                    Icon(Icons.Filled.ChevronLeft, "上一頁")
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    repeat(pages.size) { i ->
                        Box(
                            Modifier
                                .height(6.dp)
                                .width(if (i == pageIndex) 20.dp else 6.dp)
                                .clip(CircleShape)
                                .background(if (i == pageIndex) cs.primary else cs.surfaceContainerHighest),
                        )
                    }
                }
                FilledTonalIconButton(
                    onClick = { if (pageIndex < pages.lastIndex) pageIndex++ },
                    enabled = pageIndex < pages.lastIndex,
                ) {
                    Icon(Icons.Filled.ChevronRight, "下一頁")
                }
            }
            }
        }
    }
}

/**
 * NAS Music Folders browser: mirrors Files.kt equal-height stat cards and borderless list rows.
 */
@Composable
fun MusicFoldersScreen(nav: NavHostController) {
    val cs = MaterialTheme.colorScheme

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            modifier = Modifier.fillMaxSize().pageBackdrop(),
            contentPadding = PaddingValues(top = contentTop(), bottom = contentBottom(76.dp)),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            item("header") {
                Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text("NAS", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                        Text("›", style = MaterialTheme.typography.bodySmall, color = cs.outline)
                        Text("Music", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                        Text("›", style = MaterialTheme.typography.bodySmall, color = cs.outline)
                        Text("Hi-Res", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                        Text("›", style = MaterialTheme.typography.bodySmall, color = cs.outline)
                        Text("Jazz", style = MaterialTheme.typography.bodySmall, color = cs.primary, fontWeight = FontWeight.SemiBold)
                    }

                    // Equal-height storage stat cards (matching Files.kt fix!)
                    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        MusicStatCard("NAS 音樂庫", "1.42 TB", 0.68f, cs.primary, Modifier.weight(1f).fillMaxHeight())
                        MusicStatCard("本機離線快取", "18.6 GB", 0.37f, MusicMint, Modifier.weight(1f).fillMaxHeight())
                    }
                }
            }

            items(MusicStore.nasEntries, key = { it.id }) { entry ->
                val (icon, tint) = when (entry.kind) {
                    NasEntryKind.FOLDER -> Icons.Outlined.Folder to cs.primary
                    NasEntryKind.DSD_FOLDER -> Icons.Outlined.Folder to MusicViolet
                    NasEntryKind.FLAC -> Icons.Outlined.MusicNote to MusicMint
                    NasEntryKind.CUE -> Icons.Outlined.Description to MusicGold
                    NasEntryKind.BOOKLET -> Icons.AutoMirrored.Outlined.MenuBook to cs.primary
                }
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp)
                        .clip(RoundedCornerShape(18.dp))
                        .background(cs.surfaceContainer)
                        .clickable {
                            when {
                                entry.kind == NasEntryKind.BOOKLET && entry.albumId != null -> MusicStore.bookletAlbumId = entry.albumId
                                entry.trackId != null -> {
                                    MusicStore.tracks.firstOrNull { it.id == entry.trackId }?.let { MusicStore.playTrack(it, openPlayer = true) }
                                }
                                entry.albumId != null -> nav.navigate("music-album/${entry.albumId}")
                            }
                        }
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        Modifier
                            .size(40.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(cs.surfaceContainerHigh),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(icon, null, Modifier.size(20.dp), tint = tint)
                    }
                    Column(Modifier.weight(1f)) {
                        Text(entry.name, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(entry.subtitle, fontFamily = FontFamily.Monospace, fontSize = 10.5.sp, color = cs.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Icon(Icons.Filled.ChevronRight, null, Modifier.size(18.dp), tint = cs.onSurfaceVariant)
                }
            }
        }

        GlassTopBar(
            title = "資料夾",
            navIcon = Icons.AutoMirrored.Filled.ArrowBack,
            onNav = { nav.popBackStack() },
        )
    }

    MusicStore.bookletAlbumId?.let { bId ->
        DigitalBookletSheet(album = MusicStore.albumById(bId), onDismiss = { MusicStore.bookletAlbumId = null })
    }
}

@Composable
private fun MusicStatCard(title: String, value: String, fraction: Float, barColor: Color, modifier: Modifier) {
    val cs = MaterialTheme.colorScheme
    Column(
        modifier
            .clip(RoundedCornerShape(20.dp))
            .background(cs.surfaceContainer)
            .padding(14.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
        Text(value, fontFamily = FontFamily.Monospace, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 4.dp))
        Box(
            Modifier
                .fillMaxWidth()
                .padding(top = 10.dp)
                .height(4.dp)
                .clip(CircleShape)
                .background(cs.surfaceContainerHigh),
        ) {
            Box(Modifier.fillMaxHeight().fillMaxWidth(fraction).clip(CircleShape).background(barColor))
        }
    }
}
