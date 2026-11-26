package cloud.neko.app

import android.net.Uri
import androidx.compose.foundation.background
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

@Composable
fun AlbumsScreen(nav: NavHostController) {
    var albums by remember { mutableStateOf<List<Album>?>(null) }
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var creating by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val progress by Backup.progress.collectAsState()
    LaunchedEffect(Unit) { attempt { albums = Api.albums(); libs = Api.libraries().filter { it.photos } } }
    Box(Modifier.fillMaxSize()) {
        LazyVerticalGrid(GridCells.Fixed(2), Modifier.fillMaxSize().layerBackdrop(LocalBackdrop.current),
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = contentTop(), bottom = contentBottom(NavBarHeight)),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            item(span = { GridItemSpan(2) }) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    QuickTile(Icons.Outlined.StarOutline, "我的最愛", Modifier.weight(1f)) { nav.navigate("collection/fav") }
                    QuickTile(Icons.Outlined.LocationOn, "地點", Modifier.weight(1f)) { nav.navigate("places") }
                    QuickTile(Icons.Outlined.PlayCircle, "影片", Modifier.weight(1f)) { nav.navigate("collection/video") }
                    QuickTile(Icons.Outlined.Delete, "最近刪除", Modifier.weight(1f)) { nav.navigate("deleted") }
                }
            }
            item(span = { GridItemSpan(2) }) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    QuickTile(Icons.Outlined.Face, "人物", Modifier.weight(1f)) { nav.navigate("people") }
                    QuickTile(Icons.Outlined.Link, "分享連結", Modifier.weight(1f)) { nav.navigate("shares") }
                    QuickTile(Icons.Outlined.ContentCopy, "重複項目", Modifier.weight(1f)) { nav.navigate("duplicates") }
                    Spacer(Modifier.weight(1f))
                }
            }
            item(span = { GridItemSpan(2) }) { Box(Modifier.offset(x = (-16).dp).fillMaxWidth()) { SectionTitle("我的相簿") } }
            val list = albums
            if (list != null && list.isEmpty()) item(span = { GridItemSpan(2) }) {
                Text("還沒有相簿。在相片上長按選取，再按「加入相簿」。", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(vertical = 8.dp))
            }
            items(list.orEmpty(), key = { it.id }) { a ->
                Column(Modifier.animateItem().clip(RoundedCornerShape(18.dp)).clickable { nav.navigate("album/${a.id}") }) {
                    Box(Modifier.aspectRatio(1f).clip(RoundedCornerShape(18.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) {
                        if (a.coverId != null) AsyncImage(Api.thumbUrl(a.coverId), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                        else Icon(Icons.Outlined.PhotoAlbum, null, tint = MaterialTheme.colorScheme.outline)
                        if (a.shared || !a.mine) Box(Modifier.align(Alignment.TopEnd).padding(8.dp).size(28.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.45f)), contentAlignment = Alignment.Center) {
                            Icon(Icons.Outlined.Group, "共享相簿", tint = Color.White, modifier = Modifier.size(16.dp))
                        }
                    }
                    Text(a.name, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 8.dp))
                    Text(listOfNotNull("${a.count} 項", if (!a.mine) "${a.owner} 共享" else null).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                }
            }
            if (libs.isNotEmpty()) item(span = { GridItemSpan(2) }) {
                Column(Modifier.offset(x = (-16).dp).requiredWidthIn(min = 0.dp)) {
                    SectionTitle("NAS 上的資料夾")
                    libs.forEach { l ->
                        ListItem(headlineContent = { Text(l.name) }, supportingContent = { Text("依資料夾瀏覽相片") }, leadingContent = { FolderIcon() },
                            trailingContent = { Icon(Icons.Filled.ChevronRight, null) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            modifier = Modifier.clickable { nav.navigate("folder/${l.id}?dir=") })
                    }
                }
            }
        }
        GlassTopBar(title = "相簿", actions = {
            IconButton(onClick = { creating = true }) { Icon(Icons.Filled.Add, "新相簿") }
            Avatar(Auth.session.value?.username.orEmpty(), progress = progress?.fraction, onClick = { nav.navigate("account") })
        })
    }
    if (creating) NameDialog("新相簿", "相簿名稱", "", onDismiss = { creating = false }) { name ->
        creating = false
        scope.launch { attempt { val id = Api.createAlbum(name); nav.navigate("album/$id") } }
    }
}

@Composable
private fun QuickTile(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Column(modifier.clip(RoundedCornerShape(18.dp)).clickable(onClick = onClick), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(18.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
        }
        Text(label, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp), maxLines = 1)
    }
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
            if (mine) IconButton(onClick = {
                scope.launch { attempt {
                    selected.forEach { Api.removeFromAlbum(id, it) }
                    album = album?.copy(assets = album!!.assets.filter { it.id !in selected }); selected = emptySet(); Toast.show("已從相簿移除")
                } }
            }) { Icon(Icons.Outlined.RemoveCircleOutline, "從相簿移除") }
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
