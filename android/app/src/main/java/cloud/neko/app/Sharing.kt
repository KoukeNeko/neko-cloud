package cloud.neko.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import kotlinx.coroutines.launch

fun copyText(ctx: Context, text: String) {
    ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("連結", text))
}

fun shareText(ctx: Context, title: String, text: String) {
    ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, title).putExtra(Intent.EXTRA_TEXT, text), null)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

private val expiries = listOf(0 to "永不過期", 7 to "7 天", 30 to "30 天")

/**
 * Creates a public link. Anyone with it can view and download these photos without an account,
 * so the dialog says so and offers an expiry before creating it.
 */
@Composable
fun ShareLinkDialog(title: String, onDismiss: () -> Unit, create: suspend (days: Int) -> String) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var days by remember { mutableIntStateOf(0) }
    var url by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    GlassAlert(onDismissRequest = onDismiss,
        icon = { Icon(Icons.Outlined.Link, null) },
        title = { Swap(url == null) { Text(if (it) "建立分享連結" else "連結已建立") } },
        text = {
            Swap(url) { url -> Column {
                if (url == null) {
                    Text("知道連結的人不用登入就能查看和下載「$title」。之後可以在「分享連結」取消。", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(16.dp))
                    Text("連結有效期", style = MaterialTheme.typography.labelLarge)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 8.dp)) {
                        expiries.forEach { (d, label) -> FilterChip(days == d, { days = d }, label = { Text(label) }) }
                    }
                } else {
                    Text(url, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.clip(RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.surfaceContainerHighest).padding(12.dp))
                    Text("這個網址要能從對方的網路連到你的 NAS。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(top = 8.dp))
                }
            } }
        },
        confirmButton = { Swap(url == null) { new ->
            if (new) TextButton(enabled = !busy, onClick = {
                busy = true
                scope.launch { attempt { url = create(days) }; busy = false }
            }) { Swap(busy) { Text(if (it) "建立中…" else "建立連結") } }
            else TextButton(onClick = { url?.let { shareText(ctx, title, it) }; onDismiss() }) { Text("分享") }
        } },
        dismissButton = { Swap(url == null) { new ->
            if (new) TextButton(onClick = onDismiss) { Text("取消") }
            else TextButton(onClick = { url?.let { copyText(ctx, it) }; Toast.show("已複製連結") }) { Text("複製") }
        } })
}

/** Owner's view of a shared album's members: add people from the NAS user list, remove them. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MembersSheet(album: AlbumDetail, onDismiss: () -> Unit, onChanged: () -> Unit) {
    val scope = rememberCoroutineScope()
    var users by remember { mutableStateOf<List<String>?>(null) }
    LaunchedEffect(Unit) { attempt { users = Api.users() } }
    GlassSheet(onDismissRequest = onDismiss) {
        Text("共享相簿", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp))
        Text("成員可以查看這本相簿，也能加入自己的相片。只有你能移除相片或刪除相簿。", style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp))
        val clear = ListItemDefaults.colors(containerColor = Color.Transparent)
        ListItem(headlineContent = { Text(album.owner.ifEmpty { Auth.session.value?.username.orEmpty() }) }, supportingContent = { Text("擁有者") },
            leadingContent = { Avatar(album.owner.ifEmpty { "?" }) }, colors = clear)
        album.members.forEach { u ->
            ListItem(headlineContent = { Text(u) }, supportingContent = { Text("成員") }, leadingContent = { Avatar(u) }, colors = clear,
                trailingContent = { IconButton(onClick = { scope.launch { attempt { Api.removeMember(album.id, u); onChanged() } } }) { Icon(Icons.Filled.Close, "移除 $u") } })
        }
        val others = users.orEmpty().filter { it !in album.members && it != album.owner }
        if (others.isNotEmpty()) {
            SectionTitle("加入成員")
            others.forEach { u ->
                ListItem(headlineContent = { Text(u) }, leadingContent = { Avatar(u) }, colors = clear,
                    trailingContent = { Icon(Icons.Filled.Add, null) },
                    modifier = Modifier.clickable { scope.launch { attempt { Api.addMember(album.id, u); Toast.show("已和 $u 共享"); onChanged() } } })
            }
        } else if (users != null && album.members.isEmpty()) {
            Text("NAS 上沒有其他使用者。管理員可以在網頁管理介面新增帳號。", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(24.dp))
        }
    }
}

private val levels = listOf(false to "可以檢視", true to "可以編輯")

/** Owner's view of who else can open a library: set each member's level, remove them, add people from the NAS user list. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryMembersSheet(lib: Library, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    var data by remember { mutableStateOf<LibraryMembers?>(null) }
    var users by remember { mutableStateOf<List<String>?>(null) }
    var pick by remember { mutableStateOf<String?>(null) }
    var pickEdit by remember { mutableStateOf(false) }
    suspend fun load() { attempt { data = Api.libraryMembers(lib.id) } }
    LaunchedEffect(Unit) { load(); attempt { users = Api.users() } }
    fun change(block: suspend () -> Unit) { scope.launch { attempt { block() }; load() } }
    GlassSheet(onDismissRequest = onDismiss) {
        Text("共用「${lib.name}」", style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(horizontal = 24.dp))
        val clear = ListItemDefaults.colors(containerColor = Color.Transparent)
        data?.let { d ->
        ListItem(headlineContent = { Text(d.owner ?: "管理員") }, supportingContent = { Text("擁有者") }, leadingContent = { Avatar(d.owner ?: "管") }, colors = clear)
        d.members.forEach { m ->
            ListItem(headlineContent = { Text(m.username) }, leadingContent = { Avatar(m.username) }, colors = clear,
                supportingContent = {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        levels.forEach { (edit, label) -> FilterChip(m.canEdit == edit, { if (m.canEdit != edit) change { Api.putLibraryMember(lib.id, m.username, edit) } }, label = { Text(label) }) }
                    }
                },
                trailingContent = { IconButton(onClick = { change { Api.removeLibraryMember(lib.id, m.id) } }) { Icon(Icons.Filled.Close, "移除 ${m.username}") } })
        }
        val others = users.orEmpty().filter { u -> u != d.owner && d.members.none { it.username == u } }
        val chosen = pick?.takeIf { it in others }
        SectionTitle("加入成員")
        if (users != null && others.isEmpty()) Text("沒有其他可以加入的使用者。", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 24.dp))
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 24.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            others.forEach { u -> FilterChip(chosen == u, { pick = if (chosen == u) null else u }, label = { Text(u) }) }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 24.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            levels.forEach { (edit, label) -> FilterChip(pickEdit == edit, { pickEdit = edit }, label = { Text(label) }) }
            Spacer(Modifier.weight(1f))
            Button(enabled = chosen != null, onClick = {
                val u = chosen ?: return@Button
                pick = null
                change { Api.putLibraryMember(lib.id, u, pickEdit); Toast.show("已和 $u 共用") }
            }) { Text("加入") }
        }
        }
    }
}

/** Every link the user has created, with copy, share and revoke. */
@Composable
fun SharesScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<Share>?>(null) }
    var revoke by remember { mutableStateOf<Share?>(null) }
    suspend fun load() { attempt { list = Api.shares() } }
    LaunchedEffect(Unit) { load() }
    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(top = contentTop(), bottom = contentBottom())) {
            item { Text("知道連結的人不用登入就能查看和下載。取消後連結會立刻失效。", color = MaterialTheme.colorScheme.outline,
                style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) }
            items(list.orEmpty(), key = { it.token }) { sh ->
                val expired = sh.expiresAt?.let { runCatching { java.time.OffsetDateTime.parse(it).isBefore(java.time.OffsetDateTime.now()) }.getOrDefault(false) } ?: false
                ListItem(
                    headlineContent = { Text(sh.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = {
                        Text(listOfNotNull(if (sh.albumId != null) "相簿" else null, "${sh.count} 項", "建立於 ${shortDate(sh.createdAt)}",
                            sh.expiresAt?.let { if (expired) "已過期" else "${shortDate(it)} 到期" } ?: "永不過期").joinToString(" · "))
                    },
                    leadingContent = {
                        Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
                            Icon(if (sh.albumId != null) Icons.Outlined.PhotoAlbum else Icons.Outlined.Link, null, tint = MaterialTheme.colorScheme.primary)
                        }
                    },
                    trailingContent = {
                        Row {
                            IconButton(onClick = { copyText(ctx, Api.shareUrl(sh)); Toast.show("已複製連結") }) { Icon(Icons.Outlined.ContentCopy, "複製連結") }
                            IconButton(onClick = { revoke = sh }) { Icon(Icons.Outlined.LinkOff, "取消分享") }
                        }
                    },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                    modifier = Modifier.animateItem().clickable { shareText(ctx, sh.title, Api.shareUrl(sh)) })
            }
        }
        if (list?.isEmpty() == true) EmptyState(Icons.Outlined.Link, "沒有分享連結", "在相簿或選取的相片上按「分享連結」就會建立。", Modifier.align(Alignment.Center))
        GlassTopBar(title = "分享連結", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() })
    }
    revoke?.let { sh ->
        GlassAlert(onDismissRequest = { revoke = null }, title = { Text("取消分享「${sh.title}」？") },
            text = { Text("連結會立刻失效。相片本身不受影響。") },
            confirmButton = { TextButton(onClick = { revoke = null; scope.launch { attempt { Api.deleteShare(sh.token); load() } } }) { Text("取消分享", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton(onClick = { revoke = null }) { Text("保留") } })
    }
}
