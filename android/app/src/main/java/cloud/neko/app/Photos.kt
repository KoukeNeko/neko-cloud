package cloud.neko.app

import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.filled.Check
import android.content.ClipData
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.navigation.NavHostController
import kotlinx.coroutines.launch
import java.io.File

/** Items deleted or favourited this session, so every open list reflects it without reloading. */
object Marks {
    val deleted = mutableStateSetOf<String>()
    val favs = mutableStateSetOf<String>()
    var favsLoaded = false
    suspend fun loadFavs() { if (!favsLoaded) runCatching { favs.addAll(Api.favoriteIds()); favsLoaded = true } }
    /** Libraries the user may only look at: their photos hide edit, delete and restore. */
    val viewOnly = mutableStateSetOf<String>()
    var rolesLoaded = false
    suspend fun loadRoles() { if (!rolesLoaded) runCatching { viewOnly.addAll(Api.libraries().filter { it.role == "view" }.map { it.id }); rolesLoaded = true } }
}

/** A paged query against /api/photos/timeline. */
class Feed(val kind: String? = null, val fav: Boolean = false, val q: String? = null, val lib: String? = null, val dir: String? = null, val cacheFile: File? = null,
           val person: String? = null, val place: String? = null) {
    var assets by mutableStateOf(listOf<Asset>())
    var loading by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var offline by mutableStateOf(false)
    private var next = ""
    private var done = false

    val visible: List<Asset> get() = assets.filter { it.id !in Marks.deleted }

    suspend fun more() {
        if (loading || done) return
        loading = true
        try {
            val t = Api.timeline(next.ifEmpty { null }, kind, fav, q, lib, dir, person, place)
            if (next.isEmpty()) cacheFile?.let { f -> runCatching { f.writeText(json.encodeToString(Timeline.serializer(), t)) } }
            assets = assets + t.assets
            next = t.next; done = t.next.isEmpty(); error = null; offline = false
        } catch (e: ApiException) {
            error = e.message
            offline = e.code == 0
            // Show the last timeline we saw so the app is usable away from home.
            if (assets.isEmpty()) cacheFile?.takeIf { it.exists() }?.let { f -> runCatching { assets = json.decodeFromString(Timeline.serializer(), f.readText()).assets } }
        }
        loading = false
    }

    suspend fun reload() { next = ""; done = false; assets = emptyList(); more() }

    val complete get() = done

    /** Loads pages until an asset from [month] ("YYYY-MM") or older is loaded; returns its index or -1. */
    suspend fun loadUntil(month: String): Int {
        repeat(60) {
            val i = assets.indexOfFirst { a -> a.day?.let { "%04d-%02d".format(it.year, it.monthValue) <= month } ?: false }
            if (i >= 0 || done) return i
            if (loading) kotlinx.coroutines.delay(100) else more()
            if (error != null) return -1
        }
        return -1
    }
}

/** The list the viewer pages through, set by whoever opens it. */
object Viewer {
    /** The viewer is a layer over the current page (not a page of its own), so the page under it stays as it was. */
    var open by mutableStateOf(false)
    var list by mutableStateOf(listOf<Asset>())
    var start by mutableIntStateOf(0) // follows the photo shown, so the grid underneath can keep it on screen
    var from: String? = null // the photo it was opened on
    var albumId: String? = null
    var deleted = false // opened from Recently deleted
}

fun openViewer(nav: NavHostController, list: List<Asset>, index: Int, albumId: String? = null, deleted: Boolean = false) {
    Viewer.list = list; Viewer.start = index; Viewer.albumId = albumId; Viewer.deleted = deleted; Viewer.from = list.getOrNull(index)?.id
    Viewer.open = true
}

object Home {
    var filter by mutableIntStateOf(0)
    var columns by mutableIntStateOf(4) // pinch changes it: 2 (large) … 7 (dense)
    var zoom by mutableIntStateOf(GROUP_DAY) // 年 / 月 / 日 group the timeline; ZOOM_ALL drops the headers
    var months by mutableStateOf(listOf<Month>())
    val feeds = arrayOfNulls<Feed>(4)
    fun feed(ctx: Context): Feed = feeds[filter] ?: when (filter) {
        1 -> Feed(kind = "image")
        2 -> Feed(kind = "video")
        3 -> Feed(fav = true)
        else -> Feed(cacheFile = ctx.filesDir.resolve("timeline.json"))
    }.also { feeds[filter] = it }
}

private val filters = listOf("全部", "相片", "影片", "我的最愛")
private const val ZOOM_ALL = 3
private val zooms = listOf("年", "月", "日", "全部")

@Composable
fun PhotosScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val feed = Home.feed(ctx)
    var selected by remember { mutableStateOf(setOf<String>()) }
    val scope = rememberCoroutineScope()
    val grid = rememberLazyGridState()
    LaunchedEffect(feed) {
        if (feed.assets.isEmpty()) feed.more()
        Marks.loadFavs()
        runCatching { Home.months = Api.months() }
        Memories.load()
    }
    val list = feed.visible
    val progress by Backup.progress.collectAsState()
    val showMemories = Home.filter == 0 && Memories.list.isNotEmpty()
    // 年 and 月 pack the grid tighter; 日 leads each day with one big photo.
    val zoom = Home.zoom
    val columns = when (zoom) { GROUP_YEAR -> (Home.columns + 3).coerceAtMost(8); GROUP_MONTH -> (Home.columns + 2).coerceAtMost(7); else -> Home.columns }
    val byDay = zoom != ZOOM_ALL
    val group = if (byDay) zoom else GROUP_DAY
    val lead = if (zoom == GROUP_DAY && columns >= 4) 1 + (columns - 2) * 2 else 0
    val cellList = remember(list, byDay, lead, group) { cells(list, byDay, lead, group) }
    val headerOffset = if (showMemories) 1 else 0
    // Memories arrive after the grid: if it was still at the top, show them instead of holding on to the first date.
    LaunchedEffect(showMemories) { if (showMemories && grid.firstVisibleItemIndex == 1 && grid.firstVisibleItemScrollOffset == 0) grid.scrollToItem(0) }
    val currentMonth by remember(cellList, headerOffset) {
        derivedStateOf {
            val c = cellList.getOrNull((grid.firstVisibleItemIndex - headerOffset).coerceAtLeast(0))
            val d = when (c) { is Cell.Header -> c.day; is Cell.Photo -> c.a.day; is Cell.Lead -> c.photos.first().a.day; null -> null }
            d?.let { "%04d-%02d".format(it.year, it.monthValue) }
        }
    }

    Box(Modifier.fillMaxSize()) {
        val banner by androidx.compose.animation.core.animateDpAsState(if (feed.offline) 72.dp else 0.dp, if (feed.offline) Motion.enter() else Motion.exit(), label = "banner")
        val topH = statusBarTop() + TopBarHeight + banner
        if (list.isEmpty() && !feed.loading) {
            Box(Modifier.fillMaxSize().padding(top = topH), contentAlignment = Alignment.Center) {
                if (feed.error != null && !feed.offline) EmptyState(Icons.Outlined.ErrorOutline, "無法載入相片", feed.error!!)
                else EmptyState(Icons.Outlined.PhotoLibrary, if (Home.filter == 3) "還沒有我的最愛" else "這裡還沒有相片", if (Home.filter == 3) "在相片上點星號，就會出現在這裡。" else "開啟自動備份，或在 NAS 的相片儲存空間放入相片。")
            }
        }
        val bottomH = contentBottom(NavBarHeight)
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = topH, bottom = bottomH + 60.dp, // room to scroll past the zoom switch
            columns = columns, state = grid, onNearEnd = { scope.launch { feed.more() } },
            onPinch = { d -> Home.columns = (Home.columns + d).coerceIn(2, 7) },
            header = if (showMemories) ({ MemoriesRow(nav) }) else null,
            byDay = byDay, lead = lead, group = group, bigHeaders = true)
        if (Home.filter == 0) FastScroller(Home.months, currentMonth, grid, top = topH, bottom = bottomH, modifier = Modifier.align(Alignment.TopEnd)) { m ->
            scope.launch {
                val i = feed.loadUntil(m.month)
                if (i < 0) return@launch
                val id = feed.visible.getOrNull(i)?.id ?: return@launch
                val cl = cells(feed.visible, byDay, lead, group)
                val ci = cl.indexOfFirst { it is Cell.Header && id in it.ids }.takeIf { it >= 0 }
                    ?: cl.indexOfFirst { (it is Cell.Photo && it.a.id == id) || (it is Cell.Lead && it.photos.any { p -> p.a.id == id }) }
                if (ci >= 0) grid.scrollToItem(ci + headerOffset)
            }
        }
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(bar = {
            BarTitle("相片")
            // The filter in use, next to the title, so a narrowed timeline is never mistaken for everything.
            var lastFilter by remember { mutableIntStateOf(Home.filter) }
            if (Home.filter != 0) lastFilter = Home.filter
            Appear(Home.filter != 0, enter = Motion.widthEnter, exit = Motion.widthExit) {
                Text(filters[lastFilter], color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(start = 10.dp, top = 6.dp))
            }
            Spacer(Modifier.weight(1f))
            BarButton(Icons.Filled.Search, "搜尋") { nav.navigate("search") }
            Box {
                var menu by remember { mutableStateOf(false) }
                BarButton(Icons.Outlined.Tune, "篩選") { menu = true }
                DropdownMenu(menu, onDismissRequest = { menu = false }) {
                    filters.forEachIndexed { i, label ->
                        DropdownMenuItem(text = { Text(label) }, onClick = { Home.filter = i; menu = false },
                            trailingIcon = if (i == Home.filter) ({ Icon(Icons.Filled.Check, null) }) else null)
                    }
                }
            }
            BarAvatar(progress?.fraction) { nav.navigate("account") }
        }, below = {
            Appear(feed.offline, enter = Motion.expandEnter, exit = Motion.expandExit) { OfflineBanner(feed.error) { scope.launch { feed.reload() } } }
        }) }
        // 年／月／日／全部: zooms the whole timeline, floating over it above the nav bar.
        Appear(selected.isEmpty(), Modifier.align(Alignment.BottomCenter).padding(bottom = bottomH + 12.dp), Motion.bottomEnter, Motion.bottomExit) {
            Row(Modifier.glass(photo = true, shape = RoundedCornerShape(22.dp)).padding(4.dp)) {
                zooms.forEachIndexed { i, label ->
                    val on = i == zoom
                    val pill by androidx.compose.animation.animateColorAsState(if (on) Color.White.copy(alpha = .16f) else Color.Transparent, Motion.enter(), label = "zoom")
                    val ink by androidx.compose.animation.animateColorAsState(if (on) Color.White else Color.White.copy(alpha = .7f), Motion.enter(), label = "zoom")
                    Text(label, color = ink, fontSize = 14.sp, fontWeight = if (on) FontWeight.Medium else FontWeight.Normal,
                        modifier = Modifier.clip(RoundedCornerShape(18.dp)).background(pill).clickable { Home.zoom = i }.padding(horizontal = 16.dp, vertical = 7.dp))
                }
            }
        }
    }
}

@Composable
fun FilterChips(on: Int, onPick: (Int) -> Unit) {
    Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        filters.forEachIndexed { i, label ->
            FilterChip(selected = on == i, onClick = { onPick(i) }, label = { Text(label) },
                leadingIcon = if (i == 3) ({ Icon(Icons.Outlined.StarOutline, null, Modifier.size(18.dp)) }) else null)
        }
    }
}

@Composable
fun OfflineBanner(msg: String?, onRetry: () -> Unit) {
    Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 8.dp).fillMaxWidth().clip(RoundedCornerShape(18.dp))
        .background(MaterialTheme.colorScheme.surfaceContainer).padding(start = 16.dp, top = 6.dp, bottom = 6.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.CloudOff, null, tint = MaterialTheme.colorScheme.error)
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text("連不上 NAS", style = MaterialTheme.typography.bodyMedium)
            Text("只顯示上次看到的相片", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        TextButton(onClick = onRetry) { Text("重試") }
    }
}

fun Modifier.clickableNoRipple(onClick: () -> Unit) = this.clickable(onClick = onClick)

/** Contextual top bar for a multi-selection: share, add to album, delete. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SelectionBar(selected: Set<String>, list: List<Asset>, onClear: () -> Unit, extra: @Composable RowScope.() -> Unit = {}) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var pickAlbum by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var link by remember { mutableStateOf(false) }
    val items = list.filter { it.id in selected }
    // While the bar leaves, the selection is already empty: keep showing the last count.
    var count by remember { mutableIntStateOf(selected.size) }
    if (selected.isNotEmpty()) count = selected.size
    LaunchedEffect(Unit) { Marks.loadRoles() }
    GlassTopBar(title = "已選取 $count 項", navIcon = Icons.Filled.Close, onNav = onClear, actions = {
        BarButton(Icons.Outlined.Share, "分享") { scope.launch { attempt { share(ctx, items) } } }
        BarButton(Icons.Outlined.Link, "建立分享連結") { link = true }
        BarButton(Icons.Outlined.LibraryAdd, "加入相簿") { pickAlbum = true }
        extra()
        if (items.none { it.libraryId in Marks.viewOnly }) BarButton(Icons.Outlined.Delete, "刪除") { confirm = true }
    })
    if (link) {
        val ids = selected.toList()
        val title = items.firstOrNull()?.place?.let { p -> if (items.all { it.place == p }) p else null } ?: "${ids.size} 個項目"
        ShareLinkDialog(title = title, onDismiss = { link = false; onClear() }) { days -> Api.createShare(ids = ids, title = title, days = days) }
    }
    if (pickAlbum) AlbumPicker(onDismiss = { pickAlbum = false }) { id ->
        pickAlbum = false
        scope.launch { attempt { Api.addToAlbum(id, selected); Toast.show("已加入 ${selected.size} 項"); onClear() } }
    }
    if (confirm) GlassAlert(onDismissRequest = { confirm = false },
        title = { Text("刪除 ${selected.size} 項？") },
        text = { Text("會移到「最近刪除」，之後可以還原。") },
        confirmButton = { TextButton(onClick = { confirm = false; scope.launch { attempt { deleteAll(selected); onClear() } } }) { Text("刪除", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("取消") } })
}

suspend fun deleteAll(ids: Collection<String>) {
    var n = 0
    for (id in ids.toList()) { Api.deletePhoto(id); Marks.deleted += id; n++ }
    Toast.show("已將 $n 項移到最近刪除")
}

/** Downloads originals into the cache and opens the share sheet. */
suspend fun share(ctx: Context, items: List<Asset>) {
    if (items.isEmpty()) return
    Toast.show("正在準備 ${items.size} 個檔案…")
    val dir = ctx.cacheDir.resolve("open").apply { deleteRecursively(); mkdirs() }
    val uris = items.map { a -> FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", Api.downloadOriginal(a, dir.resolve(a.name))) }
    val intent = if (uris.size == 1) Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, uris[0])
    else Intent(Intent.ACTION_SEND_MULTIPLE).putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
    intent.type = if (items.all { it.isVideo }) "video/*" else if (items.none { it.isVideo }) "image/*" else "*/*"
    intent.clipData = ClipData.newUri(ctx.contentResolver, "photos", uris[0]).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    ctx.startActivity(Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AlbumPicker(onDismiss: () -> Unit, onPick: (String) -> Unit) {
    var albums by remember { mutableStateOf<List<Album>?>(null) }
    var newName by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(Unit) { attempt { albums = Api.albums() } }
    GlassSheet(onDismissRequest = onDismiss) {
        Text("加入相簿", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp))
        ListItem(headlineContent = { Text("新相簿") }, leadingContent = { Icon(Icons.Filled.Add, null) },
            modifier = Modifier.clickableNoRipple { newName = "" }, colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent))
        albums?.forEach { a ->
            ListItem(headlineContent = { Text(a.name) }, supportingContent = { Text("${a.count} 項") },
                leadingContent = {
                    Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
                        a.coverId?.let { coil3.compose.AsyncImage(Api.thumbUrl(it), null, contentScale = androidx.compose.ui.layout.ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
                    }
                },
                modifier = Modifier.clickableNoRipple { onPick(a.id) }, colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent))
        }
    }
    if (newName != null) NameDialog("新相簿", "相簿名稱", newName!!, onDismiss = { newName = null }) { name ->
        newName = null
        scope.launch { attempt { onPick(Api.createAlbum(name)) } }
    }
}

@Composable
fun NameDialog(title: String, label: String, initial: String, confirm: String = "建立", onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var text by remember { mutableStateOf(initial) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    GlassAlert(onDismissRequest = onDismiss, title = { Text(title) },
        text = { OutlinedTextField(text, { text = it }, label = { Text(label) }, singleLine = true, modifier = Modifier.focusRequester(focus),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { if (text.isNotBlank()) onDone(text.trim()) })) },
        confirmButton = { TextButton(onClick = { onDone(text.trim()) }, enabled = text.isNotBlank()) { Text(confirm) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}

// ---------- search ----------

private val suggestions = listOf("海邊", "夕陽", "山", "貓", "狗", "美食", "花", "雪", "生日蛋糕", "文件")

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SearchScreen(nav: NavHostController) {
    var q by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable { mutableIntStateOf(0) }
    var feed by remember { mutableStateOf<Feed?>(null) }
    var found by remember { mutableStateOf<SearchResult?>(null) }
    var searching by remember { mutableStateOf(false) }
    var folders by remember { mutableStateOf(listOf<Pair<Library, String>>()) }
    var people by remember { mutableStateOf<People?>(null) }
    var places by remember { mutableStateOf(listOf<Pair<String, Int>>()) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    val scope = rememberCoroutineScope()
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        if (q.isEmpty()) focus.requestFocus()
        runCatching { people = Api.people() }
        runCatching { places = Api.places().mapNotNull { it.place }.groupingBy { it }.eachCount().entries.sortedByDescending { it.value }.map { it.key to it.value }.take(12) }
    }
    LaunchedEffect(q, filter) {
        val t = q.trim()
        if (t.isEmpty()) { feed = null; found = null; folders = emptyList(); return@LaunchedEffect }
        kotlinx.coroutines.delay(350)
        searching = true
        val matched: List<Asset>
        if (filter == 0) {
            // Names, places, people and (with the ML service) what is in the photo.
            feed = null
            found = try { Api.search(t) } catch (e: ApiException) { Toast.show(e.message ?: "搜尋失敗"); null }
            matched = found?.assets.orEmpty()
        } else {
            found = null
            val f = Feed(kind = when (filter) { 1 -> "image"; 2 -> "video"; else -> null }, fav = filter == 3, q = t)
            feed = f
            f.more()
            matched = f.assets
        }
        searching = false
        // Folders whose name matches, derived from the matching photos' paths.
        val libs = runCatching { Api.libraries().associateBy { it.id } }.getOrDefault(emptyMap())
        folders = matched.mapNotNull { a ->
            val parts = a.folder.split('/')
            val i = parts.indexOfFirst { it.contains(t, ignoreCase = true) }
            if (i < 0) null else libs[a.libraryId]?.let { it to parts.take(i + 1).joinToString("/") }
        }.distinct().take(5)
    }
    val list = (found?.assets ?: feed?.visible).orEmpty().filter { it.id !in Marks.deleted }
    val matchedPeople = people?.people.orEmpty().filter { q.isNotBlank() && it.name.isNotEmpty() && it.name.contains(q.trim(), ignoreCase = true) }
    Box(Modifier.fillMaxSize()) {
        val topH = contentTop(48.dp)
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = topH, bottom = contentBottom(), columns = 3, byDay = false,
            onNearEnd = { scope.launch { feed?.more() } },
            header = {
                Column {
                    if (q.isBlank()) {
                        val ppl = people?.people.orEmpty().filter { !it.hidden }
                        if (ppl.isNotEmpty()) {
                            SectionTitle("人物", action = "全部") { nav.navigate("people") }
                            PeopleRow(ppl.take(12)) { nav.navigate("person/${it.id}") }
                        }
                        if (places.isNotEmpty()) {
                            SectionTitle("地點", action = "地圖") { nav.navigate("places") }
                            FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                places.forEach { (p, n) -> SuggestionChip({ nav.navigate("place/${android.net.Uri.encode(p)}") }, label = { Text("$p · $n") }, icon = { Icon(Icons.Outlined.LocationOn, null, Modifier.size(18.dp)) }) }
                            }
                        }
                        if (people?.enabled == true) {
                            SectionTitle("依內容搜尋")
                            FlowRow(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                suggestions.forEach { s -> SuggestionChip({ q = s }, label = { Text(s) }) }
                            }
                        }
                    }
                    if (matchedPeople.isNotEmpty()) {
                        SectionTitle("人物")
                        PeopleRow(matchedPeople) { nav.navigate("person/${it.id}") }
                    }
                    if (folders.isNotEmpty()) {
                        SectionTitle("資料夾")
                        folders.forEach { (lib, dir) ->
                            ListItem(headlineContent = { Text(dir.substringAfterLast('/')) }, supportingContent = { Text("${lib.name} › ${dir.substringBeforeLast('/', "").replace("/", " › ")}".trimEnd(' ', '›')) },
                                leadingContent = { FolderIcon() }, colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
                                modifier = Modifier.clickableNoRipple { nav.navigate("folder/${lib.id}?dir=${android.net.Uri.encode(dir)}") })
                        }
                    }
                    if (q.isNotBlank()) SectionTitle(if ((searching || feed?.loading == true) && list.isEmpty()) "搜尋中…" else "相片 · ${list.size}${if (list.size >= 300) "+" else ""} 項")
                    if (q.isNotBlank() && list.isEmpty() && !searching && feed?.loading != true) EmptyState(Icons.Outlined.SearchOff, "找不到「$q」",
                        if (people?.enabled == true) "搜尋會比對檔名、資料夾、地點、人物和相片內容。" else "搜尋會比對檔名、資料夾、地點和人物。")
                }
            })
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(bar = {
            Row(Modifier.padding(end = BarInset - BarEdge, top = 6.dp, bottom = 6.dp).fillMaxWidth().height(52.dp).clip(RoundedCornerShape(26.dp))
                .background(MaterialTheme.colorScheme.surfaceContainerHighest), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { nav.popBackStack() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "返回") }
                androidx.compose.foundation.text.BasicTextField(q, { q = it }, singleLine = true, modifier = Modifier.weight(1f).focusRequester(focus),
                    textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
                    cursorBrush = androidx.compose.ui.graphics.SolidColor(MaterialTheme.colorScheme.primary),
                    decorationBox = { inner -> if (q.isEmpty()) Text(if (people?.enabled == true) "搜尋人物、地點或相片內容" else "搜尋相片、地點和資料夾", color = MaterialTheme.colorScheme.outline); inner() })
                if (q.isNotEmpty()) IconButton(onClick = { q = "" }) { Icon(Icons.Filled.Close, "清除") }
            }
        }, below = {
            FilterChips(filter) { filter = it }
        }) }
    }
}

/** Photos taken in one town, from a search suggestion. */
@Composable
fun PlaceScreen(nav: NavHostController, place: String) {
    val feed = remember(place) { Feed(place = place) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(feed) { feed.more() }
    val list = feed.visible
    Box(Modifier.fillMaxSize()) {
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = contentTop(), bottom = contentBottom(),
            onNearEnd = { scope.launch { feed.more() } })
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(title = place, navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() }) }
    }
}

@Composable
fun FolderIcon() {
    Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
        Icon(Icons.Filled.Folder, null, tint = MaterialTheme.colorScheme.primary)
    }
}
