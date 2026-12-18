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
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.carousel.HorizontalMultiBrowseCarousel
import androidx.compose.material3.carousel.rememberCarouselState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.navigation.NavHostController
import coil3.compose.AsyncImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.RequestBody
import okio.BufferedSink
import okio.buffer
import okio.source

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
                var done: FileRef? = null
                val job = launch {
                    try {
                        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(up.name.substringAfterLast('.', "").lowercase())?.toMediaTypeOrNull()
                        val target = uniqueName(lib, dir, up.name)
                        val path = if (dir.isEmpty() || dir == ".") target else "$dir/$target"
                        Api.upload(lib, path, up.size, null) { from, len -> progressBody(ctx, uri, from, len, type) { up.sent = it } }
                        done = FileRef(lib, path, target, up.size.coerceAtLeast(0))
                    } catch (e: Exception) { if (e !is kotlinx.coroutines.CancellationException) Toast.show("${up.name}：${e.message}") }
                }
                up.job = job
                job.join()
                withContext(Dispatchers.Main) { list -= up; changed++; done?.let(FileShelf::opened) }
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

/** Bytes [from, from + len) of [uri] (len -1: to the end); onSent gets the bytes of the whole file sent so far. */
fun progressBody(ctx: Context, uri: Uri, from: Long, len: Long, type: MediaType?, onSent: (Long) -> Unit) = object : RequestBody() {
    override fun contentType() = type
    override fun contentLength() = len
    override fun writeTo(sink: BufferedSink) {
        ctx.contentResolver.openInputStream(uri)!!.source().buffer().use { src ->
            src.skip(from)
            var total = 0L
            while (len < 0 || total < len) {
                val n = src.read(sink.buffer, if (len < 0) 256 * 1024L else minOf(256 * 1024L, len - total))
                if (n < 0) break
                total += n; sink.flush(); onSent(from + total)
            }
        }
    }
}

/** A file or folder remembered on this phone: recently opened or uploaded files, and folders pinned to the Files home. */
@Serializable data class FileRef(val lib: String, val path: String, val name: String, val size: Long = 0)

object FileShelf {
    private lateinit var ctx: Context
    private val prefs get() = ctx.getSharedPreferences("files", Context.MODE_PRIVATE)
    val recent = mutableStateListOf<FileRef>()
    val pinned = mutableStateListOf<FileRef>()

    fun init(c: Context) { ctx = c.applicationContext; recent += load("recent"); pinned += load("pinned") }
    private fun load(key: String) = runCatching { json.decodeFromString<List<FileRef>>(prefs.getString(key, null) ?: "[]") }.getOrDefault(emptyList())
    private fun save() = prefs.edit().putString("recent", json.encodeToString(recent.toList())).putString("pinned", json.encodeToString(pinned.toList())).apply()

    fun opened(r: FileRef) { recent.removeAll { it.lib == r.lib && it.path == r.path }; recent.add(0, r); while (recent.size > 20) recent.removeAt(recent.lastIndex); save() }
    fun isPinned(lib: String, path: String) = pinned.any { it.lib == lib && it.path == path }
    fun togglePin(r: FileRef) { if (!pinned.removeAll { it.lib == r.lib && it.path == r.path }) pinned += r; save() }
    /** Drop what sat at or under [path]: it was moved, renamed or deleted. */
    fun forget(lib: String, path: String) {
        val gone = { r: FileRef -> r.lib == lib && (r.path == path || r.path.startsWith("$path/")) }
        recent.removeAll(gone); pinned.removeAll(gone); save()
    }
}

private fun keptFile(ctx: Context, lib: String, path: String) = ctx.filesDir.resolve("kept/$lib/$path")

/** Opens a file in another app, from the phone's kept copy when there is one. */
private suspend fun openFile(ctx: Context, lib: String, path: String, name: String, size: Long) {
    val kept = keptFile(ctx, lib, path)
    val f = if (kept.exists()) kept else { Toast.show("正在下載 $name…"); Api.downloadTo(lib, path, ctx.cacheDir.resolve("open/$name")) }
    FileShelf.opened(FileRef(lib, path, name, size))
    val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f)
    val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "*/*"
    ctx.startActivity(Intent.createChooser(Intent(Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), name))
}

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
private fun isImage(name: String) = name.substringAfterLast('.', "").lowercase() in imageExt

/** The type chips on the Files home; null is 全部. */
private val kinds = listOf("文件" to Icons.Outlined.Description, "圖片" to Icons.Outlined.Image, "影片" to Icons.Outlined.Movie, "壓縮檔" to Icons.Outlined.FolderZip)
private fun kindOf(name: String) = when (name.substringAfterLast('.', "").lowercase()) {
    in imageExt -> "圖片"
    "mp4", "mov", "mkv", "avi", "webm", "m4v" -> "影片"
    "pdf", "doc", "docx", "txt", "md", "pages", "xls", "xlsx", "csv", "numbers", "ppt", "pptx", "key", "rtf", "odt" -> "文件"
    "zip", "7z", "rar", "tar", "gz" -> "壓縮檔"
    else -> null
}

/** The file pickers that feed an upload into [lib]/[path]; they live on the page so their results arrive after the sheet is gone. */
private class Adder(val files: () -> Unit, val media: () -> Unit, val camera: () -> Unit)

@Composable
private fun rememberAdder(lib: String, path: String): Adder {
    val ctx = LocalContext.current
    val pickFiles = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { if (it.isNotEmpty()) Uploads.start(ctx, lib, path, it) }
    val pickMedia = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { if (it.isNotEmpty()) Uploads.start(ctx, lib, path, it) }
    var shotUri by remember { mutableStateOf<Uri?>(null) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok -> if (ok) shotUri?.let { Uploads.start(ctx, lib, path, listOf(it)) } }
    return Adder(
        files = { pickFiles.launch(arrayOf("*/*")) },
        media = { pickMedia.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)) },
        camera = {
            val f = ctx.cacheDir.resolve("open/IMG_${System.currentTimeMillis()}.jpg").apply { parentFile?.mkdirs() }
            shotUri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.files", f); takePhoto.launch(shotUri!!)
        })
}

@Composable
private fun AddSheet(into: String, adder: Adder, onDismiss: () -> Unit, onMkdir: () -> Unit) = GlassSheet(onDismissRequest = onDismiss) {
    Text("新增到「$into」", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp))
    SheetAction(Icons.Outlined.UploadFile, "上傳檔案") { onDismiss(); adder.files() }
    SheetAction(Icons.Outlined.AddPhotoAlternate, "上傳相片和影片") { onDismiss(); adder.media() }
    SheetAction(Icons.Outlined.PhotoCamera, "拍照上傳") { onDismiss(); adder.camera() }
    SheetAction(Icons.Outlined.CreateNewFolder, "新資料夾") { onDismiss(); onMkdir() }
}

private fun driveRoute(lib: String, dir: String = "") = "drive?lib=${Uri.encode(lib)}&dir=${Uri.encode(dir)}"

/** Two tones per library, so its card and its folders read as one. */
private val libTints = listOf(Color(0xFF60CDFF), Color(0xFFFFB74D), Color(0xFF81C995), Color(0xFFC58AF9))

private data class Hit(val lib: Library, val e: Entry)

/**
 * The Files tab: a home of search, storage, recent files, pinned folders, offline copies and transfers.
 * The full folder browser is [DriveScreen], one tap away.
 */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun FilesScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val cs = MaterialTheme.colorScheme
    var libs by remember { mutableStateOf<List<Library>>(emptyList()) }
    LaunchedEffect(Unit) { attempt { libs = Api.libraries() } }
    val libName = { id: String -> libs.firstOrNull { it.id == id }?.name.orEmpty() }
    val tintOf = { id: String -> libTints[libs.indexOfFirst { it.id == id }.coerceAtLeast(0) % libTints.size] }
    var kind by rememberSaveable { mutableStateOf<String?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var hits by remember { mutableStateOf<List<Hit>?>(null) }
    var searching by remember { mutableStateOf(false) }
    var adding by remember { mutableStateOf(false) }
    var mkdir by remember { mutableStateOf(false) }
    var unpin by remember { mutableStateOf<FileRef?>(null) }
    BackHandler(query.isNotEmpty()) { query = "" }

    // shortcut: search walks folders from the phone (up to 300 per library), names only; a server search endpoint would scale to big drives.
    LaunchedEffect(query, libs) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) { hits = null; searching = false; return@LaunchedEffect }
        delay(300)
        searching = true
        val found = mutableListOf<Hit>()
        hits = found.toList()
        for (l in libs) {
            val queue = ArrayDeque(listOf(".")); var walked = 0
            while (queue.isNotEmpty() && walked++ < 300) {
                val es = runCatching { Api.list(l.id, queue.removeFirst()) }.getOrNull() ?: continue
                for (e in es) {
                    if (e.name.startsWith(".neko")) continue
                    if (e.dir) queue += e.path
                    if (q in e.name.lowercase()) found += Hit(l, e)
                }
                hits = found.toList()
            }
        }
        searching = false
    }

    val kept by produceState(emptyList<FileRef>()) {
        value = withContext(Dispatchers.IO) {
            val root = ctx.filesDir.resolve("kept")
            root.walkTopDown().filter { it.isFile }.map { f ->
                val rel = f.relativeTo(root).invariantSeparatorsPath
                FileRef(rel.substringBefore('/'), rel.substringAfter('/'), f.name, f.length())
            }.toList()
        }
    }
    val writable = libs.filter { it.role != "view" }
    val target = writable.firstOrNull { !it.photos } ?: writable.firstOrNull()
    val adder = rememberAdder(target?.id.orEmpty(), ".")
    fun open(lib: String, path: String, name: String, size: Long) { scope.launch { attempt { openFile(ctx, lib, path, name, size) } } }
    val fits = { name: String -> kind == null || kindOf(name) == kind }

    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize().pageBackdrop(), contentPadding = PaddingValues(top = contentTop(), bottom = contentBottom(NavBarHeight + FloatingBarHeight))) {
            item("search") {
                Row(Modifier.padding(horizontal = 16.dp).fillMaxWidth().height(56.dp).clip(CircleShape).background(cs.surfaceContainerHigh).padding(start = 18.dp, end = 6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.Search, null, tint = cs.onSurfaceVariant)
                    Spacer(Modifier.width(14.dp))
                    BasicTextField(query, { query = it }, Modifier.weight(1f), singleLine = true, textStyle = MaterialTheme.typography.bodyLarge.copy(color = cs.onSurface), cursorBrush = SolidColor(cs.primary),
                        decorationBox = { inner -> Box { if (query.isEmpty()) Text("在 NAS 上搜尋檔案", style = MaterialTheme.typography.bodyLarge, color = cs.onSurfaceVariant); inner() } })
                    if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Filled.Close, "清除") }
                    else Avatar(Auth.session.value?.username.orEmpty(), onClick = { nav.navigate("account") })
                }
            }
            item("kinds") {
                Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(kind == null, { kind = null }, { Text("全部") }, leadingIcon = if (kind == null) { { Icon(Icons.Filled.Check, null, Modifier.size(18.dp)) } } else null)
                    kinds.forEach { (k, icon) ->
                        FilterChip(kind == k, { kind = if (kind == k) null else k }, { Text(k) }, leadingIcon = { Icon(if (kind == k) Icons.Filled.Check else icon, null, Modifier.size(18.dp)) })
                    }
                }
            }

            hits?.let { all ->
                val shown = all.filter { if (kind == null) true else !it.e.dir && fits(it.e.name) }
                item("hits-title") { SectionTitle(if (searching) "搜尋中…" else "找到 ${shown.size} 項") }
                itemsIndexed(shown, key = { _, h -> "hit" + h.lib.id + h.e.path }) { i, h ->
                    GroupRow(i, shown.size, h.e.name,
                        supporting = { Text(h.lib.name + h.e.path.substringBeforeLast('/', "").let { if (it.isEmpty()) "" else " › " + it.replace("/", " › ") }, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        lead = { if (h.e.dir) FolderIcon() else iconFor(h.e.name).let { (ic, c) -> Lead(ic, c) } }) {
                        if (h.e.dir) nav.navigate(driveRoute(h.lib.id, h.e.path)) else open(h.lib.id, h.e.path, h.e.name, h.e.size)
                    }
                }
                if (!searching && shown.isEmpty()) item("hits-none") { EmptyState(Icons.Outlined.SearchOff, "找不到「${query.trim()}」", "試試檔名中的其他字。") }
                return@LazyColumn
            }

            if (libs.isNotEmpty()) {
                item("storage") {
                    // Libraries on one disk share its numbers; count each disk once.
                    val disks = libs.filter { it.total > 0 }.distinctBy { it.total to it.free }
                    val total = disks.sumOf { it.total }; val used = total - disks.sumOf { it.free }
                    SectionTitle("儲存空間", action = if (total > 0) "共 ${fmtBytes(used)} / ${fmtBytes(total)}" else null)
                    BoxWithConstraints {
                        val w = (maxWidth - 40.dp) / 2
                        Row(Modifier.horizontalScroll(rememberScrollState()).height(IntrinsicSize.Max).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            libs.forEachIndexed { i, l ->
                                val tint = libTints[i % libTints.size]
                                Column(Modifier.width(w).fillMaxHeight().clip(RoundedCornerShape(24.dp)).background(cs.surfaceContainer).clickable { nav.navigate(driveRoute(l.id)) }.padding(16.dp)) {
                                    Tinted(if (l.photos) Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder, tint,
                                        (if (i % 2 == 0) MaterialShapes.Cookie9Sided else MaterialShapes.Clover4Leaf).toShape(), 48.dp)
                                    Text(l.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 14.dp))
                                    if (l.total > 0) {
                                        Text("${fmtBytes(l.total - l.free)} / ${fmtBytes(l.total)}", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Spacer(Modifier.weight(1f))
                                        LinearWavyProgressIndicator(progress = { (l.total - l.free).toFloat() / l.total }, Modifier.fillMaxWidth().padding(top = 12.dp), color = tint)
                                    } else {
                                        Text(if (l.photos) "相片庫" else "資料夾", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        Spacer(Modifier.weight(1f))
                                        Row(Modifier.padding(top = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                            Box(Modifier.size(6.dp).clip(CircleShape).background(Color(0xFFE8A33A)))
                                            Text("無法讀取容量", style = MaterialTheme.typography.labelSmall, color = cs.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                item("all") {
                    ListItem(headlineContent = { Text("所有檔案和資料夾", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) },
                        supportingContent = { Text("${libs.size} 個儲存空間") },
                        leadingContent = {
                            Box(Modifier.size(48.dp).clip(MaterialShapes.Cookie9Sided.toShape()).background(cs.primary), contentAlignment = Alignment.Center) { Icon(Icons.Outlined.FolderOpen, null, tint = cs.onPrimary) }
                        },
                        trailingContent = { FilledIconButton(onClick = { nav.navigate(driveRoute("")) }) { Icon(Icons.AutoMirrored.Filled.ArrowForward, "開啟") } },
                        colors = ListItemDefaults.colors(containerColor = cs.primaryContainer, headlineColor = cs.onPrimaryContainer),
                        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp).clip(RoundedCornerShape(24.dp)).clickable { nav.navigate(driveRoute("")) })
                }
            }

            val recent = FileShelf.recent.filter { fits(it.name) }.take(12)
            if (recent.isNotEmpty()) item("recent") {
                SectionTitle("最近")
                HorizontalMultiBrowseCarousel(rememberCarouselState { recent.size }, preferredItemWidth = 210.dp, itemSpacing = 8.dp,
                    contentPadding = PaddingValues(horizontal = 16.dp), modifier = Modifier.fillMaxWidth().height(200.dp)) { i ->
                    val r = recent[i]
                    Box(Modifier.fillMaxSize().maskClip(MaterialTheme.shapes.extraLarge).clickable { open(r.lib, r.path, r.name, r.size) }) {
                        if (isImage(r.name)) AsyncImage(Api.downloadUrl(r.lib, r.path), null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                        else iconFor(r.name).let { (ic, c) -> Box(Modifier.fillMaxSize().background(c.copy(alpha = .2f)), contentAlignment = Alignment.Center) { Icon(ic, null, Modifier.size(48.dp), tint = c) } }
                        Text(r.name, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.align(Alignment.BottomStart).padding(12.dp).clip(RoundedCornerShape(12.dp)).background(cs.background.copy(alpha = .72f)).padding(horizontal = 10.dp, vertical = 6.dp))
                    }
                }
            }

            if (hits == null && libs.isNotEmpty()) {
                item("pinned-title") { SectionTitle("常用資料夾") }
                val pins = FileShelf.pinned
                if (pins.isEmpty()) item("pinned-none") {
                    GroupRow(0, 1, "還沒有常用資料夾", supporting = { Text("在資料夾的「更多動作」選「加到常用」") }, lead = { Tinted(Icons.Outlined.PushPin, cs.onSurfaceVariant) }) { nav.navigate(driveRoute("")) }
                }
                itemsIndexed(pins.toList(), key = { _, p -> "pin" + p.lib + p.path }) { i, p ->
                    GroupRow(i, pins.size, p.name, supporting = { Text(libName(p.lib)) }, lead = { Tinted(Icons.Filled.Folder, tintOf(p.lib)) },
                        trailing = { Icon(Icons.Filled.ChevronRight, null, tint = cs.onSurfaceVariant) }, onLong = { unpin = p }) { nav.navigate(driveRoute(p.lib, p.path)) }
                }
            }

            val offline = kept.filter { fits(it.name) }
            if (offline.isNotEmpty()) {
                item("kept-title") { SectionTitle("離線可用") }
                itemsIndexed(offline, key = { _, k -> "kept" + k.lib + k.path }) { i, k ->
                    GroupRow(i, offline.size, k.name, supporting = { Text("${fmtBytes(k.size)} · ${libName(k.lib)}") },
                        lead = {
                            if (isImage(k.name)) AsyncImage(keptFile(ctx, k.lib, k.path), null, contentScale = ContentScale.Crop, modifier = Modifier.size(44.dp).clip(RoundedCornerShape(14.dp)))
                            else iconFor(k.name).let { (ic, c) -> Tinted(ic, c) }
                        },
                        trailing = { Icon(Icons.Filled.OfflinePin, "已保留在手機上", tint = Color(0xFF7CE3A0)) }) { open(k.lib, k.path, k.name, k.size) }
                }
                item("kept-size") {
                    Row(Modifier.padding(start = 20.dp, top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Outlined.Smartphone, null, Modifier.size(18.dp), tint = cs.onSurfaceVariant)
                        Text("佔用手機空間 ${fmtBytes(kept.sumOf { it.size })}", style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant, modifier = Modifier.padding(start = 8.dp))
                    }
                }
            }

            if (Uploads.list.isNotEmpty()) {
                item("up-title") { SectionTitle("傳輸") }
                itemsIndexed(Uploads.list.toList(), key = { _, u -> "up" + u.hashCode() }) { i, u ->
                    GroupRow(i, Uploads.list.size, u.name,
                        supporting = {
                            Column {
                                Text(if (u.waiting) "等待上傳" else "上傳到 ${libName(u.lib)} · ${fmtBytes(u.sent)} / ${if (u.size > 0) fmtBytes(u.size) else "?"}")
                                val f = smooth(if (u.size > 0) u.sent.toFloat() / u.size else 0f)
                                LinearWavyProgressIndicator(progress = { f }, Modifier.fillMaxWidth().padding(top = 8.dp))
                            }
                        },
                        lead = { iconFor(u.name).let { (ic, c) -> Tinted(ic, c) } },
                        trailing = { IconButton(onClick = { u.job?.cancel(); Uploads.list -= u }) { Icon(Icons.Filled.Close, "取消") } }) {}
                }
            }
        }
        GlassTopBar(title = "檔案")
        if (target != null) ExtendedFloatingActionButton(onClick = { adding = true }, containerColor = cs.primary, contentColor = cs.onPrimary, icon = { Icon(Icons.Filled.Add, null) }, text = { Text("新增") },
            modifier = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = contentBottom(NavBarHeight)))
    }

    if (adding && target != null) AddSheet(target.name, adder, onDismiss = { adding = false }, onMkdir = { mkdir = true })
    if (mkdir && target != null) NameDialog("新資料夾", "資料夾名稱", "", onDismiss = { mkdir = false }) { name ->
        mkdir = false
        scope.launch { attempt { Api.mkdir(target.id, name); Toast.show("已在「${target.name}」建立「$name」") } }
    }
    unpin?.let { p ->
        GlassSheet(onDismissRequest = { unpin = null }) {
            Text(p.name, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp))
            SheetAction(Icons.Outlined.FolderOpen, "開啟") { unpin = null; nav.navigate(driveRoute(p.lib, p.path)) }
            SheetAction(Icons.Outlined.PushPin, "從常用移除") { unpin = null; FileShelf.togglePin(p) }
        }
    }
}

/** The full folder browser: every library, its folders and files. Opened at [startLib]/[startDir], or the first library. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun DriveScreen(nav: NavHostController, startLib: String, startDir: String) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val start = startDir.ifEmpty { "." }
    var libs by remember { mutableStateOf<List<Library>?>(null) }
    var lib by rememberSaveable { mutableStateOf(startLib) }
    var path by rememberSaveable { mutableStateOf(start) }
    var entries by remember { mutableStateOf<List<Entry>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var sheetFor by remember { mutableStateOf<Entry?>(null) }
    var adding by remember { mutableStateOf(false) }
    var dialog by remember { mutableStateOf<String?>(null) } // "mkdir" | "rename" | "move"
    var keptTick by remember { mutableIntStateOf(0) }
    var picking by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { attempt { libs = Api.libraries(); if (lib.isEmpty()) lib = libs!!.firstOrNull()?.id.orEmpty() } }
    val cur = libs?.firstOrNull { it.id == lib }
    val canWrite = cur?.role != "view"
    suspend fun load() {
        if (lib.isEmpty()) return
        try { entries = Api.list(lib, path).filter { !(path == "." && it.name.startsWith(".neko")) }; error = null } catch (e: Exception) { error = e.message; entries = emptyList() }
    }
    LaunchedEffect(lib, path, Uploads.changed) { load() }
    // Back climbs to the folder this page opened at, then leaves.
    BackHandler(enabled = path != start && path != ".") { path = path.substringBeforeLast('/', ".") }

    val adder = rememberAdder(lib, path)
    fun open(e: Entry) { scope.launch { attempt { openFile(ctx, lib, e.path, e.name, e.size) } } }

    val crumbsH = 30.dp
    val top = contentTop(crumbsH)
    Box(Modifier.fillMaxSize()) {
        val listState = androidx.compose.foundation.lazy.rememberLazyListState()
        // Upload rows sit at the top; glide there when one starts so its progress is in view.
        val uploading = Uploads.list.count { it.lib == lib && it.dir == path }
        LaunchedEffect(uploading) { if (uploading > 0) listState.animateScrollToItem(0) }
        LazyColumn(Modifier.fillMaxSize().pageBackdrop(), state = listState, contentPadding = PaddingValues(top = top, bottom = contentBottom(FloatingBarHeight))) {
            items(Uploads.list.filter { it.lib == lib && it.dir == path }, key = { "up" + it.hashCode() }) { u ->
                ListItem(headlineContent = { Text(u.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = {
                        Swap(u.waiting) { waiting -> if (waiting) Text("等待上傳") else Column {
                            val f = smooth(if (u.size > 0) u.sent.toFloat() / u.size else 0f)
                            LinearWavyProgressIndicator(progress = { f }, Modifier.fillMaxWidth().padding(vertical = 6.dp))
                            Text("${fmtBytes(u.sent)} / ${if (u.size > 0) fmtBytes(u.size) else "?"}")
                        } }
                    },
                    leadingContent = { Lead(Icons.Outlined.Upload, MaterialTheme.colorScheme.primary) },
                    trailingContent = { IconButton(onClick = { u.job?.cancel(); Uploads.list -= u }) { Icon(Icons.Filled.Close, "取消") } },
                    modifier = Modifier.animateItem(), colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            items(entries.orEmpty(), key = { it.path }) { e ->
                val kept = remember(e.path, keptTick) { keptFile(ctx, lib, e.path).exists() }
                ListItem(
                    headlineContent = { Text(if (e.path == ".neko-trash") "垃圾桶" else e.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text((if (e.dir) "" else fmtBytes(e.size) + " · ") + shortDate(e.mtime)) },
                    leadingContent = {
                        when {
                            e.dir -> FolderIcon()
                            isImage(e.name) -> Box(Modifier.size(40.dp).clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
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
                    modifier = Modifier.animateItem().combinedClickableCompat(onClick = { if (e.dir) path = e.path else open(e) }, onLong = { sheetFor = e }),
                )
            }
            if (entries?.isEmpty() == true && Uploads.list.none { it.lib == lib && it.dir == path }) item {
                EmptyState(if (error != null) Icons.Outlined.ErrorOutline else Icons.Outlined.FolderOpen, if (error != null) "無法開啟這個資料夾" else "這個資料夾是空的", error ?: if (canWrite) "按「新增」上傳檔案或建立資料夾。" else "你只能檢視這個儲存空間。")
            }
        }
        GlassTopBar(title = "所有檔案", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() }, actions = {
            if (cur?.role == "owner") BarButton(Icons.Outlined.Group, "共用") { sharing = true }
            if (libs.orEmpty().size > 1) BarButton(Icons.Outlined.Storage, "切換儲存空間") { picking = true }
        }, below = {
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
        if (canWrite) ExtendedFloatingActionButton(onClick = { adding = true }, containerColor = MaterialTheme.colorScheme.primary, contentColor = MaterialTheme.colorScheme.onPrimary, icon = { Icon(Icons.Filled.Add, null) }, text = { Text("新增") },
            modifier = Modifier.align(Alignment.BottomEnd).padding(end = 16.dp, bottom = contentBottom()))
    }

    if (sharing && cur != null) LibraryMembersSheet(cur, onDismiss = { sharing = false })

    if (picking) GlassSheet(onDismissRequest = { picking = false }) {
        Text("儲存空間", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 24.dp, vertical = 4.dp))
        libs.orEmpty().forEach { l ->
            Row(Modifier.fillMaxWidth().clickable { picking = false; if (l.id != lib) { lib = l.id; path = "." } }.height(56.dp).padding(horizontal = 24.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(if (l.photos) Icons.Outlined.PhotoLibrary else Icons.Outlined.Folder, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(l.name, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f).padding(start = 20.dp))
                if (l.id == lib) Icon(Icons.Filled.Check, "目前的儲存空間", tint = MaterialTheme.colorScheme.primary)
            }
        }
    }

    if (adding) AddSheet(if (path == ".") libs?.firstOrNull { it.id == lib }?.name.orEmpty() else path.substringAfterLast('/'), adder, onDismiss = { adding = false }, onMkdir = { dialog = "mkdir" })

    sheetFor?.let { e ->
        if (dialog == null) GlassSheet(onDismissRequest = { sheetFor = null }) {
            val kept = keptFile(ctx, lib, e.path)
            Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                if (e.dir) FolderIcon() else iconFor(e.name).let { (i, c) -> Lead(i, c) }
                Column(Modifier.padding(start = 16.dp)) {
                    Text(e.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(if (e.dir) "資料夾" else fmtBytes(e.size) + if (kept.exists()) " · 已保留在手機上" else " · 只在 NAS 上", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                }
            }
            Spacer(Modifier.height(8.dp))
            if (e.dir) {
                val pinned = FileShelf.isPinned(lib, e.path)
                SheetAction(Icons.Outlined.PushPin, if (pinned) "從常用移除" else "加到常用") { sheetFor = null; FileShelf.togglePin(FileRef(lib, e.path, e.name)) }
            } else {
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
            if (canWrite) SheetAction(Icons.Outlined.DriveFileRenameOutline, "重新命名") { dialog = "rename" }
            if (canWrite) SheetAction(Icons.Outlined.DriveFileMove, "移動") { dialog = "move" }
            if (canWrite && !e.path.startsWith(".neko-trash") ) SheetAction(Icons.Outlined.Delete, "刪除", bad = true) {
                sheetFor = null
                scope.launch { attempt { Api.deleteFile(lib, e.path); keptFile(ctx, lib, e.path).deleteRecursively(); FileShelf.forget(lib, e.path); Toast.show("已移到垃圾桶"); load() } }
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
                scope.launch { attempt { Api.move(lib, e.path, e.path.substringBeforeLast('/', "").let { if (it.isEmpty()) name else "$it/$name" }); FileShelf.forget(lib, e.path); load() } }
            }
        }
        "move" -> sheetFor?.let { e ->
            FolderPicker(
                lib = lib,
                libName = libs?.firstOrNull { it.id == lib }?.name.orEmpty().ifEmpty { "根目錄" },
                title = "移動「${e.name}」",
                confirmLabel = "移到這裡",
                excludedPath = e.path,
                cannotConfirm = { it == e.path.substringBeforeLast('/', ".") },
                onDismiss = { dialog = null; sheetFor = null },
            ) { dest ->
                dialog = null; sheetFor = null
                scope.launch { attempt { Api.move(lib, e.path, if (dest == ".") e.name else "$dest/${e.name}"); FileShelf.forget(lib, e.path); Toast.show("已移動到「${if (dest == ".") "根目錄" else dest}」"); load() } }
            }
        }
    }
}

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

/** Pick (and optionally create) a destination folder inside one storage library. */
@Composable
internal fun FolderPicker(
    lib: String,
    libName: String,
    title: String,
    confirmLabel: String,
    initialPath: String = ".",
    excludedPath: String? = null,
    allowRoot: Boolean = true,
    rootHint: String? = null,
    cannotConfirm: (String) -> Boolean = { false },
    onDismiss: () -> Unit,
    onPick: (String) -> Unit,
) {
    var at by remember(lib, initialPath) { mutableStateOf(initialPath.trim().trim('/').ifEmpty { "." }) }
    var dirs by remember { mutableStateOf(listOf<Entry>()) }
    var creating by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(at) {
        try {
            dirs = Api.list(lib, at).filter { it.dir && !it.name.startsWith(".neko") && it.path != excludedPath }
        } catch (e: Exception) {
            if (at != ".") at = at.substringBeforeLast('/', ".")
            else Toast.show(e.message ?: "載入資料夾失敗")
        }
    }
    GlassAlert(onDismissRequest = onDismiss, title = { Text(title) },
        text = {
            Column {
                Text(if (at == ".") libName else "$libName › ${at.replace("/", " › ")}", color = MaterialTheme.colorScheme.outline, style = MaterialTheme.typography.bodySmall)
                Spacer(Modifier.height(8.dp))
                LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    if (at != ".") item { ListItem(headlineContent = { Text("上一層") }, leadingContent = { Icon(Icons.Filled.ArrowUpward, null) }, modifier = Modifier.clickable { at = at.substringBeforeLast('/', ".") }, colors = ListItemDefaults.colors(containerColor = Color.Transparent)) }
                    if (dirs.isEmpty()) item { Text("沒有子資料夾", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(vertical = 8.dp)) }
                    items(dirs, key = { it.path }) { d -> ListItem(headlineContent = { Text(d.name) }, leadingContent = { FolderIcon() }, modifier = Modifier.animateItem().clickable { at = d.path }, colors = ListItemDefaults.colors(containerColor = Color.Transparent)) }
                }
                TextButton(onClick = { creating = true }, contentPadding = PaddingValues(horizontal = 4.dp)) {
                    Icon(Icons.Outlined.CreateNewFolder, null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("新增資料夾")
                }
                if (!allowRoot && at == "." && rootHint != null) {
                    Text(rootHint, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                }
            }
        },
        confirmButton = { TextButton(onClick = { onPick(at) }, enabled = (allowRoot || at != ".") && !cannotConfirm(at)) { Text(confirmLabel) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
    if (creating) {
        NameDialog("新資料夾", "名稱（可用 / 建立多層）", "", onDismiss = { creating = false }) { raw ->
            creating = false
            val n = raw.trim().trim('/')
            val invalid = n.isEmpty() || n.split('/').any { it.isEmpty() || it.startsWith(".") || it.any { c -> c in "\\:*?\"<>|" } }
            if (invalid) {
                Toast.show("資料夾名稱格式不正確")
            } else {
                val target = if (at == ".") n else "$at/$n"
                scope.launch {
                    attempt {
                        Api.mkdir(lib, target)
                        at = target
                    }
                }
            }
        }
    }
}
