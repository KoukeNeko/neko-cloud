package cloud.neko.app

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlinx.coroutines.launch

/**
 * The Albums tab: the latest albums as a cover to swipe through, the smart collections as photo tiles,
 * then the user's own and shared albums on sideways shelves, and the photo libraries as folders.
 */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun AlbumsScreen(nav: NavHostController) {
    var albums by remember { mutableStateOf<List<Album>?>(null) }
    var smart by remember { mutableStateOf(Collections()) }
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var creating by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val progress by Backup.progress.collectAsState()
    LaunchedEffect(Unit) {
        attempt { albums = Api.albums() }
        attempt { smart = Api.collections() }
        attempt { libs = Api.libraries().filter { it.photos } }
    }
    val list = albums.orEmpty() // newest change first
    val covers = list.filter { it.coverId != null }.take(3)
    val mine = list.filter { it.mine && !it.shared }
    val shared = list.filter { it.shared || !it.mine }
    val open = { a: Album -> nav.navigate("album/${a.id}") }
    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize().pageBackdrop(), contentPadding = PaddingValues(top = if (covers.isEmpty()) contentTop() else 0.dp, bottom = contentBottom(NavBarHeight))) {
            if (covers.isNotEmpty()) item("cover") { CoverPager(covers, open) }
            item("smart") { SmartTiles(smart, nav) }
            item("mine") {
                SectionTitle("我的相簿")
                // shortcut: shelves are plain scrolling rows, so every cover loads at once; switch to a lazy row past a few hundred albums.
                val shelf = listOf<Album?>(null) + mine
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    shelf.chunked(if (shelf.size >= 4) 2 else 1).forEach { column ->
                        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                            column.forEach { a -> if (a == null) NewAlbumTile { creating = true } else AlbumTile(a) { open(a) } }
                        }
                    }
                }
            }
            if (shared.isNotEmpty()) item("shared") {
                SectionTitle("共享相簿")
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    shared.forEach { a -> AlbumTile(a) { open(a) } }
                }
            }
            if (libs.isNotEmpty()) {
                item("libs-title") { SectionTitle("NAS 上的資料夾") }
                itemsIndexed(libs, key = { _, l -> "lib" + l.id }) { i, l ->
                    GroupRow(i, libs.size, l.name, supporting = { Text("依資料夾瀏覽") }, lead = { Tinted(Icons.Outlined.PhotoLibrary, MaterialTheme.colorScheme.primary) },
                        trailing = { Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant) }) { nav.navigate("folder/${l.id}?dir=") }
                }
            }
        }
        GlassTopBar(title = "相簿", actions = {
            BarButton(Icons.Filled.Add, "新相簿") { creating = true }
            BarAvatar(progress?.fraction) { nav.navigate("account") }
        })
    }
    if (creating) NameDialog("新相簿", "相簿名稱", "", onDismiss = { creating = false }) { name ->
        creating = false
        scope.launch { attempt { val id = Api.createAlbum(name); nav.navigate("album/$id") } }
    }
}

/** "11月3日 – 11月9日", or one day, or null when the album has no photos. */
private fun span(from: String?, to: String?): String? {
    val a = from?.let(::shortDate)?.ifEmpty { null } ?: return null
    val b = to?.let(::shortDate)
    return if (b.isNullOrEmpty() || b == a) a else "$a – $b"
}

/** The most recently changed albums, full width under the app bar; swipe for the next. */
@Composable
private fun CoverPager(covers: List<Album>, onOpen: (Album) -> Unit) {
    val pager = rememberPagerState { covers.size }
    val bg = MaterialTheme.colorScheme.background
    Box(Modifier.fillMaxWidth().height(420.dp)) {
        HorizontalPager(pager, Modifier.fillMaxSize()) { p ->
            val a = covers[p]
            Box(Modifier.fillMaxSize().clickable { onOpen(a) }) {
                AsyncImage(Api.thumbUrl(a.coverId!!), a.name, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.45f to Color.Transparent, 1f to bg)))
                Column(Modifier.align(Alignment.BottomStart).padding(start = 20.dp, end = 20.dp, bottom = 34.dp)) {
                    Text("最近更新的相簿", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary)
                    Text(a.name, fontSize = 32.sp, fontWeight = FontWeight.Bold, lineHeight = 38.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(vertical = 4.dp))
                    Text(listOfNotNull("${a.count} 張", span(a.from, a.to)).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (covers.size > 1) Row(Modifier.align(Alignment.BottomStart).padding(start = 20.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            repeat(covers.size) { i ->
                val w by androidx.compose.animation.core.animateDpAsState(if (i == pager.currentPage) 18.dp else 6.dp, label = "dot")
                Box(Modifier.size(w, 6.dp).clip(CircleShape).background(Color.White.copy(alpha = if (i == pager.currentPage) 1f else .35f)))
            }
        }
    }
}

/** Favorites, videos, people and places as photo tiles with Expressive shaped badges, then the tools. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun SmartTiles(c: Collections, nav: NavHostController) {
    Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.height(232.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PhotoTile("我的最愛", "${c.favorites.count} 張", photo(c.favorites.coverId), Icons.Filled.Star, Color(0xFFFFB74D), MaterialShapes.Cookie9Sided, Modifier.weight(1f).fillMaxHeight()) { nav.navigate("collection/fav") }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                PhotoTile("影片", "${c.videos.count} 部", photo(c.videos.coverId), Icons.Filled.PlayArrow, Color(0xFFC58AF9), MaterialShapes.Clover4Leaf, Modifier.weight(1f).fillMaxWidth()) { nav.navigate("collection/video") }
                Box(Modifier.weight(1f).fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(MaterialTheme.colorScheme.surfaceContainer).clickable { nav.navigate("people") }) {
                    Row(Modifier.align(Alignment.TopEnd).padding(14.dp), horizontalArrangement = Arrangement.spacedBy((-10).dp)) {
                        c.people.faces.forEach { id -> AsyncImage(Api.faceUrl(id), null, contentScale = ContentScale.Crop, modifier = Modifier.size(34.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainerHigh)) }
                    }
                    TileText("人物", if (c.people.count > 0) "${c.people.count} 位" else "還沒有認出的人", Modifier.align(Alignment.BottomStart), MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        val where = c.places.names.joinToString("、").let { if (c.places.count > c.places.names.size) "$it 和另外 ${c.places.count - c.places.names.size} 個地點" else it }
        PhotoTile("地點", where.ifEmpty { "還沒有帶位置的相片" }, c.places.spots.takeIf { it.isNotEmpty() }?.let { spots -> {
                Box(Modifier.fillMaxSize()) {
                    SpotMap(spots, Modifier.fillMaxSize())
                    Text(MapCredit, fontSize = 8.sp, color = Color.White.copy(alpha = .6f), modifier = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = 6.dp))
                }
            } },
            Icons.Filled.LocationOn, Color(0xFF81C995), MaterialShapes.Cookie9Sided, Modifier.fillMaxWidth().height(128.dp), inline = true) { nav.navigate("places") }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            ToolChip(Icons.Outlined.Link, "分享連結", Modifier.weight(1f)) { nav.navigate("shares") }
            ToolChip(Icons.Outlined.ContentCopy, "重複項目", Modifier.weight(1f)) { nav.navigate("duplicates") }
            ToolChip(Icons.Outlined.Delete, "最近刪除", Modifier.weight(1f)) { nav.navigate("deleted") }
        }
    }
}

/** A photo filling a tile, or nothing when there is none. */
private fun photo(id: String?): (@Composable () -> Unit)? = id?.let { { AsyncImage(Api.thumbUrl(it), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) } }

/** A tile with [backdrop] behind (dimmed so the label reads), a shaped badge, and its name. [inline] puts the text beside the badge. */
@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun PhotoTile(title: String, sub: String, backdrop: (@Composable () -> Unit)?, icon: ImageVector, tint: Color, shape: androidx.graphics.shapes.RoundedPolygon, modifier: Modifier, inline: Boolean = false, onClick: () -> Unit) {
    Box(modifier.clip(RoundedCornerShape(28.dp)).background(MaterialTheme.colorScheme.surfaceContainer)) {
        backdrop?.invoke()
        // Takes the tap above the backdrop: a map view would otherwise keep it.
        Box(Modifier.matchParentSize().background(if (backdrop != null) Color.Black.copy(alpha = .3f) else Color.Transparent).clickable(onClick = onClick))
        val badge = Modifier.padding(14.dp).size(42.dp).clip(shape.toShape()).background(tint)
        val ink = if (backdrop != null) Color.White.copy(alpha = .85f) else MaterialTheme.colorScheme.onSurfaceVariant
        if (inline) Row(Modifier.align(Alignment.CenterStart), verticalAlignment = Alignment.CenterVertically) {
            Box(badge, contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(21.dp), tint = Color.Black.copy(alpha = .75f)) }
            TileText(title, sub, Modifier, ink, pad = false)
        } else {
            Box(badge, contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(21.dp), tint = Color.Black.copy(alpha = .75f)) }
            TileText(title, sub, Modifier.align(Alignment.BottomStart), ink)
        }
    }
}

@Composable
private fun TileText(title: String, sub: String, modifier: Modifier, subColor: Color, pad: Boolean = true) =
    Column(modifier.padding(if (pad) PaddingValues(start = 16.dp, end = 16.dp, bottom = 13.dp) else PaddingValues(end = 16.dp))) {
        Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold, color = Color.White)
        Text(sub, style = MaterialTheme.typography.bodySmall, color = subColor, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }

@Composable
private fun ToolChip(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) =
    Row(modifier.height(52.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.surfaceContainer).clickable(onClick = onClick).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Text(label, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 8.dp))
    }

private val ShelfTile = 168.dp

/** An album on a shelf: its cover, with the people in it when shared, then its name. */
@Composable
private fun AlbumTile(a: Album, onClick: () -> Unit) = Column(Modifier.width(ShelfTile).clickable(onClick = onClick)) {
    Box(Modifier.size(ShelfTile).clip(RoundedCornerShape(24.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) {
        if (a.coverId != null) AsyncImage(Api.thumbUrl(a.coverId), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        else Icon(Icons.Outlined.PhotoAlbum, null, tint = MaterialTheme.colorScheme.outline)
        if (a.shared || !a.mine) Row(Modifier.align(Alignment.BottomStart).padding(6.dp), horizontalArrangement = Arrangement.spacedBy((-14).dp)) {
            (listOf(a.owner) + a.members).take(3).forEach { Avatar(it, size = 22.dp) }
        }
    }
    Text(a.name, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
    Text(if (a.shared || !a.mine) "${if (a.mine) "你" else a.owner} 共享 · ${a.count} 項" else "${a.count} 項",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun NewAlbumTile(onClick: () -> Unit) = Column(Modifier.width(ShelfTile).clickable(onClick = onClick)) {
    Box(Modifier.size(ShelfTile).clip(RoundedCornerShape(24.dp)).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
        Box(Modifier.size(60.dp).clip(MaterialShapes.Cookie9Sided.toShape()).background(MaterialTheme.colorScheme.primary), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.Add, null, tint = MaterialTheme.colorScheme.onPrimary)
        }
    }
    Text("新相簿", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
    Text("建立並加入相片", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

/** Album detail: cover hero under the status bar, glass buttons floating over it. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AlbumScreen(nav: NavHostController, id: String) {
    var album by remember { mutableStateOf<AlbumDetail?>(null) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var menu by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var link by remember { mutableStateOf(false) }
    var members by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(id) { attempt { album = Api.album(id) } }
    val mine = album?.mine != false
    val list = album?.assets.orEmpty().filter { it.id !in Marks.deleted }
    Box(Modifier.fillMaxSize()) {
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it, albumId = id) }, top = 0.dp, bottom = contentBottom(), columns = 3, byDay = false,
            header = {
                Box(Modifier.fillMaxWidth().height(320.dp)) {
                    list.firstOrNull()?.let { AsyncImage(Api.thumbUrl(it.id), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
                    Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.45f to Color.Transparent, 1f to MaterialTheme.colorScheme.background)))
                    Column(Modifier.align(Alignment.BottomStart).padding(16.dp)) {
                        Text(album?.name.orEmpty(), fontSize = 28.sp, lineHeight = 36.sp)
                        val days = list.mapNotNull { it.day }
                        Text(listOfNotNull(if (days.isNotEmpty()) dateRange(days.min(), days.max()) else null, "${list.size} 項").joinToString(" · "), color = MaterialTheme.colorScheme.outline)
                        val al = album
                        if (al != null && (al.members.isNotEmpty() || !al.mine)) Row(Modifier.padding(top = 8.dp).clickable(enabled = al.mine) { members = true }, verticalAlignment = Alignment.CenterVertically) {
                            (listOf(al.owner) + al.members).take(5).forEach { Box(Modifier.padding(end = 2.dp)) { Avatar(it, size = 24.dp) } }
                            Text(if (al.mine) "已和 ${al.members.size} 人共享" else "${al.owner} 共享給你", style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp))
                        }
                    }
                }
            })
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }, extra = {
            if (mine) BarButton(Icons.Outlined.RemoveCircleOutline, "從相簿移除") {
                scope.launch { attempt {
                    selected.forEach { Api.removeFromAlbum(id, it) }
                    album = album?.copy(assets = album!!.assets.filter { it.id !in selected }); selected = emptySet(); Toast.show("已從相簿移除")
                } }
            }
        }) }
        Appear(selected.isEmpty()) { Row(Modifier.padding(top = statusBarTop() + 4.dp, start = 8.dp, end = 8.dp).fillMaxWidth()) {
            GlassRound(Icons.AutoMirrored.Filled.ArrowBack, "返回") { nav.popBackStack() }
            Spacer(Modifier.weight(1f))
            GlassRound(Icons.Outlined.AddPhotoAlternate, "加入相片") { Toast.show("在「相片」長按選取後，按「加入相簿」。") }
            if (mine) GlassRound(Icons.Outlined.PersonAdd, "共享相簿") { members = true }
            Box {
                GlassRound(Icons.Filled.MoreVert, "更多") { menu = true }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text("建立分享連結") }, leadingIcon = { Icon(Icons.Outlined.Link, null) }, onClick = { menu = false; link = true })
                    if (mine) {
                        DropdownMenuItem(text = { Text("重新命名") }, leadingIcon = { Icon(Icons.Outlined.Edit, null) }, onClick = { menu = false; renaming = true })
                        DropdownMenuItem(text = { Text("刪除相簿") }, leadingIcon = { Icon(Icons.Outlined.Delete, null) }, onClick = { menu = false; confirmDelete = true })
                    } else DropdownMenuItem(text = { Text("離開共享相簿") }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Logout, null) }, onClick = { menu = false; confirmDelete = true })
                }
            }
        } }
    }
    if (link) ShareLinkDialog(title = album?.name.orEmpty(), onDismiss = { link = false }) { days -> Api.createShare(albumId = id, days = days) }
    if (members) album?.let { al -> MembersSheet(al, onDismiss = { members = false }) { scope.launch { attempt { album = Api.album(id) } } } }
    if (renaming) NameDialog("重新命名", "相簿名稱", album?.name.orEmpty(), confirm = "完成", onDismiss = { renaming = false }) { name ->
        renaming = false
        scope.launch { attempt { Api.renameAlbum(id, name); album = album?.copy(name = name) } }
    }
    if (confirmDelete) GlassAlert(onDismissRequest = { confirmDelete = false }, title = { Text(if (mine) "刪除「${album?.name}」？" else "離開「${album?.name}」？") },
        text = { Text(if (mine) "只刪除相簿，相片本身會留在 NAS 上。成員也會看不到這本相簿。" else "你不會再看到這本相簿。你加入的相片仍留在相簿裡。") },
        confirmButton = { TextButton(onClick = { confirmDelete = false; scope.launch { attempt { Api.deleteAlbum(id); nav.popBackStack() } } }) { Text(if (mine) "刪除" else "離開", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("取消") } })
}

fun dateRange(a: java.time.LocalDate, b: java.time.LocalDate) = when {
    a == b -> "${a.monthValue}月${a.dayOfMonth}日"
    a.year == b.year && a.month == b.month -> "${a.monthValue}月${a.dayOfMonth}日 – ${b.dayOfMonth}日"
    a.year == b.year -> "${a.monthValue}月${a.dayOfMonth}日 – ${b.monthValue}月${b.dayOfMonth}日"
    else -> "${a.year}年${a.monthValue}月 – ${b.year}年${b.monthValue}月"
}

@Composable
fun GlassRound(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.padding(4.dp).size(40.dp).glass(photo = true, shape = CircleShape).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = Color.White)
    }
}

/** Favourites or videos, as a day-grouped grid. */
@Composable
fun CollectionScreen(nav: NavHostController, kind: String) {
    val feed = remember(kind) { if (kind == "fav") Feed(fav = true) else Feed(kind = "video") }
    var selected by remember { mutableStateOf(setOf<String>()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(feed) { feed.more() }
    val list = feed.visible.let { l -> if (kind == "fav") l.filter { it.id in Marks.favs || !Marks.favsLoaded } else l }
    Box(Modifier.fillMaxSize()) {
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = contentTop(), bottom = contentBottom(),
            onNearEnd = { scope.launch { feed.more() } })
        if (list.isEmpty() && !feed.loading) EmptyState(if (kind == "fav") Icons.Outlined.StarOutline else Icons.Outlined.PlayCircle,
            if (kind == "fav") "還沒有我的最愛" else "沒有影片", if (kind == "fav") "在相片上點星號，就會出現在這裡。" else "NAS 上的影片會出現在這裡。", Modifier.align(Alignment.Center))
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(title = if (kind == "fav") "我的最愛" else "影片", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() }) }
    }
}

/** A photo library's folder: subfolders on top, then that folder's photos (including subfolders). */
@Composable
fun FolderScreen(nav: NavHostController, lib: String, dir: String) {
    val feed = remember(lib, dir) { Feed(lib = lib, dir = dir) }
    var subdirs by remember { mutableStateOf(listOf<Entry>()) }
    var libName by remember { mutableStateOf("") }
    var selected by remember { mutableStateOf(setOf<String>()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(feed) {
        feed.more()
        attempt {
            libName = Api.libraries().firstOrNull { it.id == lib }?.name.orEmpty()
            subdirs = Api.list(lib, dir.ifEmpty { "." }).filter { it.dir && !it.name.startsWith(".") }
        }
    }
    val list = feed.visible
    Box(Modifier.fillMaxSize()) {
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = contentTop(), bottom = contentBottom(), columns = 3,
            onNearEnd = { scope.launch { feed.more() } },
            header = {
                Column {
                    Text((listOf(libName) + dir.split('/').filter { it.isNotEmpty() }).joinToString(" › "), color = MaterialTheme.colorScheme.outline,
                        style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    subdirs.forEach { d ->
                        ListItem(headlineContent = { Text(d.name) }, leadingContent = { FolderIcon() }, trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent), modifier = Modifier.clickable { nav.navigate("folder/$lib?dir=${Uri.encode(d.path)}") })
                    }
                    if (subdirs.isNotEmpty() && list.isNotEmpty()) SectionTitle("相片")
                }
            })
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(title = dir.substringAfterLast('/').ifEmpty { libName }, navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() }) }
    }
}

@Composable
fun DeletedScreen(nav: NavHostController) {
    var items by remember { mutableStateOf<List<Asset>?>(null) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var confirm by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    suspend fun load() { attempt { items = Api.deleted() } }
    LaunchedEffect(Viewer.list) { load() }
    val list = items.orEmpty()
    Box(Modifier.fillMaxSize()) {
        // Group by deletion day: reuse the day grid by presenting deletedAt as the date.
        val byDeleted = remember(list) { list.sortedByDescending { it.deletedAt }.map { it.copy(takenAt = it.deletedAt ?: it.takenAt) } }
        PhotoGrid(byDeleted, selected, { selected = it }, { i -> openViewer(nav, list.sortedByDescending { it.deletedAt }, i, deleted = true) },
            top = contentTop(), bottom = contentBottom(FloatingBarHeight), columns = 3,
            header = { Text("項目不會自動清除。永久刪除後就無法復原。", color = MaterialTheme.colorScheme.outline, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) })
        if (items != null && list.isEmpty()) EmptyState(Icons.Outlined.Delete, "沒有最近刪除的項目", "刪除的相片會先放在這裡，可以還原。", Modifier.align(Alignment.Center))
        GlassTopBar(title = if (selected.isEmpty()) "最近刪除" else "已選取 ${selected.size} 項",
            navIcon = if (selected.isEmpty()) Icons.AutoMirrored.Filled.ArrowBack else Icons.Filled.Close,
            onNav = { if (selected.isEmpty()) nav.popBackStack() else selected = emptySet() })
        if (selected.isNotEmpty()) Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().glass().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = barBottom()),
            horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { confirm = true }) { Text("永久刪除", color = MaterialTheme.colorScheme.error) }
            Spacer(Modifier.width(8.dp))
            Button(onClick = {
                scope.launch { attempt { selected.forEach { Api.restorePhoto(it); Marks.deleted -= it }; Toast.show("已還原 ${selected.size} 項"); selected = emptySet(); load() } }
            }) { Icon(Icons.Outlined.Restore, null, Modifier.size(18.dp)); Spacer(Modifier.width(8.dp)); Text("還原") }
        }
    }
    if (confirm) GlassAlert(onDismissRequest = { confirm = false }, title = { Text("永久刪除 ${selected.size} 項？") },
        text = { Text("檔案會從 NAS 上移除，無法復原。") },
        confirmButton = { TextButton(onClick = {
            confirm = false
            scope.launch { attempt { selected.forEach { Api.deletePhoto(it, permanent = true) }; selected = emptySet(); load() } }
        }) { Text("永久刪除", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("取消") } })
}
