package cloud.neko.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.RequestBody
import okio.BufferedSink
import okio.source
import java.io.File

/** An upload started from the Files tab. Runs in the app scope, so it continues while you browse. */
class Upload(val name: String, val lib: String, val dir: String, val size: Long) {
    var sent by mutableLongStateOf(0L)
    var waiting by mutableStateOf(true)
    var job: kotlinx.coroutines.Job? = null
}

object Uploads {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val list = mutableStateListOf<Upload>()
    var changed by mutableIntStateOf(0) // bumps when an upload finishes, so the open folder reloads

    fun start(ctx: Context, lib: String, dir: String, uris: List<Uri>) {
        val res = ctx.contentResolver
        val items = uris.map { u ->
            var name = "upload"; var size = -1L
            res.query(u, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) { name = c.getString(0) ?: name; size = if (c.isNull(1)) -1 else c.getLong(1) }
            }
            Upload(name, lib, dir, size) to u
        }
        items.forEach { list += it.first }
        scope.launch {
            for ((up, uri) in items) {
                up.waiting = false
                val job = launch {
                    try {
                        val body = progressBody(ctx, uri, up.size, MimeTypeMap.getSingleton().getMimeTypeFromExtension(up.name.substringAfterLast('.', "").lowercase())?.toMediaTypeOrNull()) { up.sent = it }
                        val target = uniqueName(lib, dir, up.name)
                        Api.upload(lib, if (dir.isEmpty() || dir == ".") target else "$dir/$target", body, null)
                    } catch (e: Exception) { if (e !is kotlinx.coroutines.CancellationException) Toast.show("${up.name}：${e.message}") }
                }
                up.job = job
                job.join()
                withContext(Dispatchers.Main) { list -= up; changed++ }
            }
            if (list.isEmpty()) Toast.show("上傳完成")
        }
    }

    /** "a.jpg" -> "a (1).jpg" when the folder already has that name. */
    private suspend fun uniqueName(lib: String, dir: String, name: String): String {
        val taken = runCatching { Api.list(lib, dir.ifEmpty { "." }).map { it.name }.toSet() }.getOrDefault(emptySet())
        if (name !in taken) return name
        val base = name.substringBeforeLast('.'); val ext = name.substringAfterLast('.', "").let { if (it.isEmpty()) "" else ".$it" }
        var i = 1
        while ("$base ($i)$ext" in taken) i++
        return "$base ($i)$ext"
    }
}

fun progressBody(ctx: Context, uri: Uri, size: Long, type: MediaType?, onSent: (Long) -> Unit) = object : RequestBody() {
    override fun contentType() = type
    override fun contentLength() = size
    override fun writeTo(sink: BufferedSink) {
        ctx.contentResolver.openInputStream(uri)!!.source().use { src ->
            var total = 0L
            while (true) {
                val n = src.read(sink.buffer, 256 * 1024)
                if (n < 0) break
                total += n; sink.flush(); onSent(total)
            }
        }
    }
}

private fun keptFile(ctx: Context, lib: String, path: String) = ctx.filesDir.resolve("kept/$lib/$path")

private fun iconFor(name: String): Pair<ImageVector, Color> = when (name.substringAfterLast('.', "").lowercase()) {
    "pdf" -> Icons.Filled.PictureAsPdf to Color(0xFFE5534B)
    "xls", "xlsx", "csv", "numbers" -> Icons.Filled.TableChart to Color(0xFF2E9E5E)
    "doc", "docx", "txt", "md", "pages" -> Icons.Filled.Description to Color(0xFF4A8BEF)
    "mp4", "mov", "mkv", "avi", "webm", "m4v" -> Icons.Filled.Movie to Color(0xFF9B7BDC)
    "mp3", "m4a", "flac", "wav", "aac" -> Icons.Filled.AudioFile to Color(0xFFE08A2E)
    "zip", "7z", "rar", "tar", "gz" -> Icons.Filled.FolderZip to Color(0xFF8E969F)
    else -> Icons.AutoMirrored.Filled.InsertDriveFile to Color(0xFF8E969F)
}
private val imageExt = setOf("jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "avif")

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FilesScreen() {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var libs by remember { mutableStateOf<List<Library>?>(null) }
    var lib by rememberSaveableLib()
    var path by remember { mutableStateOf(".") }
    var entries by remember { mutableStateOf<List<Entry>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var sheetFor by remember { mutableStateOf<Entry?>(null) }
    var adding by remember { mutableStateOf(false) }
    var dialog by remember { mutableStateOf<String?>(null) } // "mkdir" | "rename" | "move"
    var keptTick by remember { mutableIntStateOf(0) }

    LaunchedEffect(Unit) { attempt { libs = Api.libraries(); if (lib.isEmpty()) lib = libs!!.firstOrNull()?.id.orEmpty() } }
    suspend fun load() {
        if (lib.isEmpty()) return
        try { entries = Api.list(lib, path).filter { !(path == "." && it.name.startsWith(".neko")) }; error = null } catch (e: Exception) { error = e.message; entries = emptyList() }
    }
    LaunchedEffect(lib, path, Uploads.changed) { load() }
    BackHandler(enabled = path != ".") { path = path.substringBeforeLast('/', ".") }

    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { if (it.isNotEmpty()) Uploads.start(ctx, lib, path, it) }
    val pickMedia = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { if (it.isNotEmpty()) Uploads.start(ctx, lib, path, it) }
    var shotUri by remember { mutableStateOf<Uri?>(null) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> if (ok) shotUri?.let { Uploads.start(ctx, lib, path, listOf(it)) } }

    fun open(e: Entry) {
        scope.launch { attempt {
            val kept = keptFile(ctx, lib, e.path)
            val f = if (kept.exists()) kept else { Toast.show("正在下載 ${e.name}…"); Api.downloadTo(lib, e.path, ctx.cacheDir.resolve("open/${e.name}")) }
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f)
            val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(e.name.substringAfterLast('.', "").lowercase()) ?: "*/*"
            ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), e.name))
        } }
    }

    val chipsH = 48.dp; val crumbsH = 30.dp
    val top = statusBarTop() + 64.dp + chipsH + crumbsH
    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize().layerBackdrop(LocalBackdrop.current), contentPadding = PaddingValues(top = top + 4.dp, bottom = navBarBottom() + NavBarHeight + 88.dp)) {
            items(Uploads.list.filter { it.lib == lib && it.dir == path }, key = { "up" + it.hashCode() }) { u ->
                ListItem(headlineContent = { Text(u.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = {
                        if (u.waiting) Text("等待上傳") else Column {
                            LinearProgressIndicator(progress = { if (u.size > 0) u.sent.toFloat() / u.size else 0f }, Modifier.fillMaxWidth().padding(vertical = 6.dp))
                            Text("${fmtBytes(u.sent)} / ${if (u.size > 0) fmtBytes(u.size) else "?"}")
                        }
                    },
                    leadingContent = { Lead(Icons.Outlined.Upload, MaterialTheme.colorScheme.primary) },
                    trailingContent = { IconButton(onClick = { u.job?.cancel(); Uploads.list -= u }) { Icon(Icons.Filled.Close, "取消") } },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            items(entries.orEmpty(), key = { it.path }) { e ->
                val kept = remember(e.path, keptTick) { keptFile(ctx, lib, e.path).exists() }
                ListItem(
                    headlineContent = { Text(if (e.path == ".neko-trash") "垃圾桶" else e.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text((if (e.dir) "" else fmtBytes(e.size) + " · ") + shortDate(e.mtime)) },
                    leadingContent = {
                        when {
                            e.dir -> FolderIcon()
                            e.name.substringAfterLast('.', "").lowercase() in imageExt -> Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
                                // shortcut: list thumbnails load the full file (cached by Coil); a files thumb endpoint would save data on big photos.
                                AsyncImage(Api.downloadUrl(lib, e.path), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                            }
                            else -> iconFor(e.name).let { (i, c) -> Lead(i, c) }
                        }
                    },
                    trailingContent = {
                        if (!e.dir) Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(if (kept) Icons.Filled.CheckCircle else Icons.Outlined.Cloud, if (kept) "已保留在手機上" else "只在 NAS 上",
                                tint = if (kept) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, modifier = Modifier.size(20.dp))
                            IconButton(onClick = { sheetFor = e }) { Icon(Icons.Filled.MoreVert, "更多動作") }
                        } else IconButton(onClick = { sheetFor = e }) { Icon(Icons.Filled.MoreVert, "更多動作") }
                    },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                    modifier = Modifier.combinedClickableCompat(onClick = { if (e.dir) path = e.path else open(e) }, onLong = { sheetFor = e }),
                )
            }
            if (entries?.isEmpty() == true && Uploads.list.none { it.lib == lib && it.dir == path }) item {
                EmptyState(if (error != null) Icons.Outlined.ErrorOutline else Icons.Outlined.FolderOpen, if (error != null) "無法開啟這個資料夾" else "這個資料夾是空的", error ?: "按「新增」上傳檔案或建立資料夾。")
            }
        }
        GlassTopBar(title = "檔案", actions = {
            Avatar(Auth.session.value?.username.orEmpty(), onClick = null)
        }, below = {
            Row(Modifier.height(chipsH).horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                libs.orEmpty().forEach { l ->
                    FilterChip(selected = l.id == lib, onClick = { lib = l.id; path = "." }, label = { Text(l.name) },
                        leadingIcon = { Icon(if (l.photos) Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder, null, Modifier.size(18.dp)) })
                }
            }
            Row(Modifier.height(crumbsH).horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                val name = libs?.firstOrNull { it.id == lib }?.name.orEmpty()
                val parts = if (path == ".") emptyList() else path.split('/')
                Crumb(name, parts.isEmpty()) { path = "." }
                parts.forEachIndexed { i, p ->
                    Icon(Icons.Filled.ChevronRight, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.outline)
                    Crumb(if (p == ".neko-trash") "垃圾桶" else p, i == parts.lastIndex) { path = parts.take(i + 1).joinToString("/") }
                }
            }
        })
        ExtendedFloatingActionButton(onClick = { adding = true }, containerColor = MaterialTheme.colorScheme.primary, contentColor = MaterialTheme.colorScheme.onPrimary, icon = { Icon(Icons.Filled.Add, null) }, text = { Text("新增") },
            modifier = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = navBarBottom() + NavBarHeight + 16.dp))
    }

    if (adding) ModalBottomSheet(onDismissRequest = { adding = false }, containerColor = Color.Transparent, dragHandle = null, contentWindowInsets = { WindowInsets(0) }) {
        Column(Modifier.glass(strong = true, shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).padding(bottom = navBarBottom() + 12.dp)) {
            BottomSheetDefaults.DragHandle(Modifier.align(Alignment.CenterHorizontally))
            Text("新增到「${if (path == ".") libs?.firstOrNull { it.id == lib }?.name.orEmpty() else path.substringAfterLast('/')}」", style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp))
            SheetAction(Icons.Outlined.UploadFile, "上傳檔案") { adding = false; pickFiles.launch(arrayOf("*/*")) }
            SheetAction(Icons.Outlined.AddPhotoAlternate, "上傳相片和影片") { adding = false; pickMedia.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) }
            SheetAction(Icons.Outlined.PhotoCamera, "拍照上傳") {
                adding = false
                val f = ctx.cacheDir.resolve("open/IMG_${System.currentTimeMillis()}.jpg").apply { parentFile?.mkdirs() }
                shotUri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f); takePhoto.launch(shotUri!!)
            }
            SheetAction(Icons.Outlined.CreateNewFolder, "新資料夾") { adding = false; dialog = "mkdir" }
        }
    }

    sheetFor?.let { e ->
        if (dialog == null) ModalBottomSheet(onDismissRequest = { sheetFor = null }, containerColor = Color.Transparent, dragHandle = null, contentWindowInsets = { WindowInsets(0) }) {
            val kept = keptFile(ctx, lib, e.path)
            Column(Modifier.glass(strong = true, shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).padding(bottom = navBarBottom() + 12.dp)) {
                BottomSheetDefaults.DragHandle(Modifier.align(Alignment.CenterHorizontally))
                Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (e.dir) FolderIcon() else iconFor(e.name).let { (i, c) -> Lead(i, c) }
                    Column(Modifier.padding(start = 16.dp)) {
                        Text(e.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(if (e.dir) "資料夾" else fmtBytes(e.size) + if (kept.exists()) " · 已保留在手機上" else " · 只在 NAS 上", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                    }
                }
                Spacer(Modifier.height(8.dp))
                if (!e.dir) {
                    SheetAction(Icons.Outlined.OpenInNew, "開啟") { sheetFor = null; open(e) }
                    SheetAction(if (kept.exists()) Icons.Outlined.CloudOff else Icons.Outlined.OfflinePin, if (kept.exists()) "不再保留在手機上" else "保留在手機上") {
                        sheetFor = null
                        scope.launch { attempt {
                            if (kept.exists()) { kept.delete(); Toast.show("已移除手機上的副本") } else { Api.downloadTo(lib, e.path, kept); Toast.show("${e.name} 已保留在手機上") }
                            keptTick++
                        } }
                    }
                    SheetAction(Icons.Outlined.Share, "分享") {
                        sheetFor = null
                        scope.launch { attempt {
                            val f = if (kept.exists()) kept else Api.downloadTo(lib, e.path, ctx.cacheDir.resolve("open/${e.name}"))
                            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f)
                            ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(MimeTypeMap.getSingleton().getMimeTypeFromExtension(e.name.substringAfterLast('.', "").lowercase()) ?: "*/*")
                                .putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null))
                        } }
                    }
                }
                SheetAction(Icons.Outlined.DriveFileRenameOutline, "重新命名") { dialog = "rename" }
                SheetAction(Icons.Outlined.DriveFileMove, "移動") { dialog = "move" }
                if (!e.path.startsWith(".neko-trash") ) SheetAction(Icons.Outlined.Delete, "刪除", bad = true) {
                    sheetFor = null
                    scope.launch { attempt { Api.deleteFile(lib, e.path); keptFile(ctx, lib, e.path).deleteRecursively(); Toast.show("已移到垃圾桶"); load() } }
                }
            }
        }
    }

    when (dialog) {
        "mkdir" -> NameDialog("新資料夾", "資料夾名稱", "", onDismiss = { dialog = null }) { name ->
            dialog = null
            scope.launch { attempt { Api.mkdir(lib, if (path == ".") name else "$path/$name"); load() } }
        }
        "rename" -> sheetFor?.let { e ->
            NameDialog("重新命名", "名稱", e.name, confirm = "重新命名", onDismiss = { dialog = null; sheetFor = null }) { name ->
                dialog = null; sheetFor = null
                scope.launch { attempt { Api.move(lib, e.path, e.path.substringBeforeLast('/', "").let { if (it.isEmpty()) name else "$it/$name" }); load() } }
            }
        }
        "move" -> sheetFor?.let { e ->
            FolderPicker(lib, e, onDismiss = { dialog = null; sheetFor = null }) { dest ->
                dialog = null; sheetFor = null
                scope.launch { attempt { Api.move(lib, e.path, if (dest == ".") e.name else "$dest/${e.name}"); Toast.show("已移動到「${if (dest == ".") "根目錄" else dest}」"); load() } }
            }
        }
    }
}

@Composable
private fun rememberSaveableLib() = androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf("") }

@Composable
private fun Crumb(text: String, last: Boolean, onClick: () -> Unit) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = if (last) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.outline,
        modifier = Modifier.clip(RoundedCornerShape(6.dp)).clickable(onClick = onClick).padding(horizontal = 2.dp, vertical = 2.dp))
}

@Composable
fun Lead(icon: ImageVector, tint: Color) {
    Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh), contentAlignment = Alignment.Center) { Icon(icon, null, tint = tint) }
}

@Composable
fun SheetAction(icon: ImageVector, label: String, bad: Boolean = false, onClick: () -> Unit) {
    val c = if (bad) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).height(52.dp).padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = if (bad) c else MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.width(20.dp))
        Text(label, style = MaterialTheme.typography.bodyLarge, color = c)
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableCompat(onClick: () -> Unit, onLong: () -> Unit) = this.then(Modifier.combinedClickable(onClick = onClick, onLongClick = onLong))

/** Pick a destination folder inside the same library. */
@Composable
private fun FolderPicker(lib: String, moving: Entry, onDismiss: () -> Unit, onPick: (String) -> Unit) {
    var at by remember { mutableStateOf(".") }
    var dirs by remember { mutableStateOf(listOf<Entry>()) }
    LaunchedEffect(at) { attempt { dirs = Api.list(lib, at).filter { it.dir && !it.name.startsWith(".neko") && it.path != moving.path } } }
    GlassAlert(onDismissRequest = onDismiss, title = { Text("移動「${moving.name}」") },
        text = {
            Column {
                Text(if (at == ".") "根目錄" else at.replace("/", " › "), color = MaterialTheme.colorScheme.outline, style = MaterialTheme.typography.bodySmall)
                Spacer(Modifier.height(8.dp))
                LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    if (at != ".") item { ListItem(headlineContent = { Text("上一層") }, leadingContent = { Icon(Icons.Filled.ArrowUpward, null) }, modifier = Modifier.clickable { at = at.substringBeforeLast('/', ".") }, colors = ListItemDefaults.colors(containerColor = Color.Transparent)) }
                    items(dirs, key = { it.path }) { d -> ListItem(headlineContent = { Text(d.name) }, leadingContent = { FolderIcon() }, modifier = Modifier.clickable { at = d.path }, colors = ListItemDefaults.colors(containerColor = Color.Transparent)) }
                }
            }
        },
        confirmButton = { TextButton(onClick = { onPick(at) }, enabled = at != moving.path.substringBeforeLast('/', ".")) { Text("移到這裡") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}
