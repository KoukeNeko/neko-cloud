package cloud.neko.app

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlinx.coroutines.launch

@Composable
fun FaceAvatar(p: Person, size: Dp) {
    Box(Modifier.size(size).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
        AsyncImage(Api.faceUrl(p.id), p.name, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
    }
}

/** Faces with names, for the search page and the albums tab. */
@Composable
fun PeopleRow(people: List<Person>, onOpen: (Person) -> Unit) {
    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        items(people, key = { it.id }) { p ->
            Column(Modifier.animateItem().width(72.dp).clickable { onOpen(p) }, horizontalAlignment = Alignment.CenterHorizontally) {
                FaceAvatar(p, 68.dp)
                Text(p.name.ifEmpty { "新增名字" }, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = if (p.name.isEmpty()) MaterialTheme.colorScheme.outline else MaterialTheme.colorScheme.onSurface, modifier = Modifier.padding(top = 6.dp))
            }
        }
    }
}

@Composable
fun PeopleScreen(nav: NavHostController) {
    var data by remember { mutableStateOf<People?>(null) }
    var showHidden by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { attempt { data = Api.people() } }
    val list = data?.people.orEmpty().filter { it.hidden == showHidden }
    Box(Modifier.fillMaxSize()) {
        LazyVerticalGrid(GridCells.Adaptive(96.dp), Modifier.fillMaxSize().layerBackdrop(LocalBackdrop.current),
            contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = contentTop(), bottom = contentBottom()),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            items(list, key = { it.id }) { p ->
                Column(Modifier.animateItem().clickable { nav.navigate("person/${p.id}") }.padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    FaceAvatar(p, 84.dp)
                    Text(p.name.ifEmpty { "新增名字" }, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium,
                        color = if (p.name.isEmpty()) MaterialTheme.colorScheme.outline else MaterialTheme.colorScheme.onSurface, modifier = Modifier.padding(top = 6.dp))
                    Text("${p.count} 項", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                }
            }
            if (data?.people.orEmpty().any { it.hidden }) item(span = { GridItemSpan(maxLineSpan) }) {
                TextButton(onClick = { showHidden = !showHidden }) { Text(if (showHidden) "顯示人物" else "顯示已隱藏的人物") }
            }
        }
        val d = data
        if (d != null && d.people.isEmpty()) EmptyState(Icons.Outlined.Face, if (d.enabled) "還沒有找到人物" else "人物辨識沒有開啟",
            if (d.enabled) "NAS 分析完相片後，同一個人的相片會自動歸在一起。" else "請管理員啟動機器學習服務（ml），NAS 才能辨識人物和相片內容。", Modifier.align(Alignment.Center))
        GlassTopBar(title = if (showHidden) "已隱藏的人物" else "人物", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() })
    }
}

/** One person's photos, with rename, merge ("same person as…") and hide. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PersonScreen(nav: NavHostController, id: String) {
    val feed = remember(id) { Feed(person = id) }
    var person by remember { mutableStateOf<Person?>(null) }
    var everyone by remember { mutableStateOf(listOf<Person>()) }
    var selected by remember { mutableStateOf(setOf<String>()) }
    var menu by remember { mutableStateOf(false) }
    var naming by remember { mutableStateOf(false) }
    var merging by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    suspend fun loadPerson() { attempt { everyone = Api.people().people; person = everyone.firstOrNull { it.id == id } } }
    LaunchedEffect(id) { feed.more(); loadPerson() }
    val list = feed.visible
    Box(Modifier.fillMaxSize()) {
        PhotoGrid(list, selected, { selected = it }, { openViewer(nav, list, it) }, top = contentTop(), bottom = contentBottom(),
            onNearEnd = { scope.launch { feed.more() } },
            header = {
                Swap(person, Modifier.fillMaxWidth()) { person -> Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    person?.let { FaceAvatar(it, 96.dp) }
                    Text(person?.name?.ifEmpty { null } ?: "這是誰？", style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 12.dp))
                    if (person?.name.isNullOrEmpty()) TextButton(onClick = { naming = true }) { Text("新增名字") }
                    else Text("${person?.count ?: 0} 項", color = MaterialTheme.colorScheme.outline)
                } }
            })
        Appear(selected.isNotEmpty(), enter = Motion.topEnter, exit = Motion.topExit) { SelectionBar(selected, list, onClear = { selected = emptySet() }) }
        Appear(selected.isEmpty()) { GlassTopBar(navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() }, title = "", actions = {
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, "更多") }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text(if (person?.name.isNullOrEmpty()) "新增名字" else "編輯名字") }, leadingIcon = { Icon(Icons.Outlined.Edit, null) }, onClick = { menu = false; naming = true })
                    DropdownMenuItem(text = { Text("與其他人合併") }, leadingIcon = { Icon(Icons.Outlined.MergeType, null) }, onClick = { menu = false; merging = true })
                    DropdownMenuItem(text = { Text(if (person?.hidden == true) "取消隱藏" else "隱藏這個人") }, leadingIcon = { Icon(Icons.Outlined.VisibilityOff, null) }, onClick = {
                        menu = false
                        scope.launch { attempt { Api.hidePerson(id, person?.hidden != true); nav.popBackStack() } }
                    })
                }
            }
        }) }
    }
    if (naming) NameDialog("名字", "這個人叫什麼？", person?.name.orEmpty(), confirm = "完成", onDismiss = { naming = false }) { name ->
        naming = false
        scope.launch { attempt { Api.renamePerson(id, name); loadPerson() } }
    }
    if (merging) GlassSheet(onDismissRequest = { merging = false }) {
        Text("和誰是同一個人？", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp))
        Text("這個人的相片會併到你選的人底下。", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp))
        LazyVerticalGrid(GridCells.Adaptive(88.dp), contentPadding = PaddingValues(12.dp), modifier = Modifier.heightIn(max = 420.dp)) {
            items(everyone.filter { it.id != id }, key = { it.id }) { p ->
                Column(Modifier.animateItem().clickable {
                    merging = false
                    scope.launch { attempt { Api.mergePerson(id, p.id); Toast.show("已合併"); nav.popBackStack(); nav.navigate("person/${p.id}") } }
                }.padding(6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    FaceAvatar(p, 64.dp)
                    Text(p.name.ifEmpty { "${p.count} 項" }, style = MaterialTheme.typography.bodySmall, maxLines = 1, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
    }
}

/** Groups of identical files; keep the first of each and move the rest to Recently deleted. */
@Composable
fun DuplicatesScreen(nav: NavHostController) {
    val scope = rememberCoroutineScope()
    var groups by remember { mutableStateOf<List<List<Asset>>?>(null) }
    var confirm by remember { mutableStateOf<List<List<Asset>>?>(null) }
    suspend fun load() { attempt { groups = Api.duplicates() } }
    LaunchedEffect(Unit) { load() }
    val list = groups.orEmpty().map { g -> g.filter { it.id !in Marks.deleted } }.filter { it.size > 1 }
    val extra = list.sumOf { it.size - 1 }
    Box(Modifier.fillMaxSize()) {
        androidx.compose.foundation.lazy.LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = contentTop(), bottom = contentBottom(FloatingBarHeight))) {
            item {
                Text("內容完全相同的檔案。每組保留一份，其餘會移到「最近刪除」。", color = MaterialTheme.colorScheme.outline,
                    style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
            }
            items(list.size) { gi ->
                val g = list[gi]
                Column(Modifier.padding(vertical = 10.dp)) {
                    Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("${g.size} 份 · ${fmtBytes(g[0].size)}", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                        TextButton(onClick = { confirm = listOf(g) }) { Text("只保留一份") }
                    }
                    LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        items(g, key = { it.id }) { a ->
                            Column(Modifier.animateItem().width(120.dp).clickable { openViewer(nav, g, g.indexOf(a)) }) {
                                Thumb(a, Modifier.size(120.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(12.dp)))
                                Text(if (a == g[0]) "保留" else a.folder.ifEmpty { "（根目錄）" }, style = MaterialTheme.typography.bodySmall,
                                    color = if (a == g[0]) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
                                Text(a.name, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
        if (groups != null && list.isEmpty()) EmptyState(Icons.Outlined.ContentCopy, "沒有重複的相片", "內容完全相同的檔案會出現在這裡。", Modifier.align(Alignment.Center))
        if (list.isNotEmpty()) Button(onClick = { confirm = list }, modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = contentBottom())) {
            Text("清理全部 $extra 份重複項目")
        }
        GlassTopBar(title = "重複的相片", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() })
    }
    confirm?.let { gs ->
        val n = gs.sumOf { it.size - 1 }
        GlassAlert(onDismissRequest = { confirm = null }, title = { Text("移除 $n 份重複項目？") },
            text = { Text("每組保留第一份，其餘移到「最近刪除」，之後可以還原。") },
            confirmButton = { TextButton(onClick = { confirm = null; scope.launch { attempt { deleteAll(gs.flatMap { it.drop(1) }.map { it.id }) } } }) { Text("移除") } },
            dismissButton = { TextButton(onClick = { confirm = null }) { Text("取消") } })
    }
}
