package cloud.neko.app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrixColorFilter
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import androidx.compose.foundation.Canvas as DrawCanvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.exifinterface.media.ExifInterface
import androidx.navigation.NavHostController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.File
import java.time.OffsetDateTime
import kotlin.math.abs

object Editor { var asset: Asset? = null }

/** Colour edits as a 4x5 matrix, the same for the preview (Compose) and the saved file (android.graphics). */
data class Adjust(val bright: Float = 0f, val contrast: Float = 0f, val sat: Float = 0f, val warm: Float = 0f, val filter: Int = 0) {
    fun matrix(): FloatArray {
        val m = android.graphics.ColorMatrix()
        m.postConcat(android.graphics.ColorMatrix(filters[filter].second))
        m.postConcat(android.graphics.ColorMatrix().apply { setSaturation(1f + sat) })
        val k = 1f + contrast * 0.6f
        val off = 128f * (1 - k) + bright * 90f
        m.postConcat(android.graphics.ColorMatrix(floatArrayOf(k * (1 + warm * 0.12f), 0f, 0f, 0f, off, 0f, k, 0f, 0f, off, 0f, 0f, k * (1 - warm * 0.12f), 0f, off, 0f, 0f, 0f, 1f, 0f)))
        return m.array
    }
    val identity get() = this == Adjust()
}

private val ID = floatArrayOf(1f, 0f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 0f, 1f, 0f)
private val filters = listOf(
    "原始" to ID,
    "鮮豔" to android.graphics.ColorMatrix().apply { setSaturation(1.45f) }.array,
    "黑白" to android.graphics.ColorMatrix().apply { setSaturation(0f) }.array,
    "復古" to floatArrayOf(0.39f, 0.77f, 0.19f, 0f, 10f, 0.35f, 0.69f, 0.17f, 0f, 5f, 0.27f, 0.53f, 0.13f, 0f, -5f, 0f, 0f, 0f, 1f, 0f),
    "冷調" to floatArrayOf(0.95f, 0f, 0f, 0f, -6f, 0f, 1f, 0f, 0f, 2f, 0f, 0f, 1.12f, 0f, 14f, 0f, 0f, 0f, 1f, 0f),
    "暖調" to floatArrayOf(1.1f, 0f, 0f, 0f, 12f, 0f, 1.02f, 0f, 0f, 4f, 0f, 0f, 0.88f, 0f, -10f, 0f, 0f, 0f, 1f, 0f),
    "褪色" to floatArrayOf(0.85f, 0f, 0f, 0f, 30f, 0f, 0.85f, 0f, 0f, 30f, 0f, 0f, 0.85f, 0f, 34f, 0f, 0f, 0f, 1f, 0f),
)

private val ratios = listOf("自由" to 0f, "原始" to -1f, "1:1" to 1f, "4:3" to 4f / 3, "3:4" to 3f / 4, "16:9" to 16f / 9)

/**
 * Crop, rotate, light and colour, filters. Saves a copy next to the original (like Google Photos'
 * "save as copy"), keeping the original's date and location so it lands beside it in the timeline.
 */
@Composable
fun EditorScreen(nav: NavHostController) {
    val a = Editor.asset ?: run { LaunchedEffect(Unit) { nav.popBackStack() }; return }
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    var src by remember { mutableStateOf<File?>(null) }
    var base by remember { mutableStateOf<Bitmap?>(null) } // decoded original after rotations
    var crop by remember { mutableStateOf(Rect(0f, 0f, 1f, 1f)) } // fraction of base
    var ratio by remember { mutableFloatStateOf(0f) }
    var adj by remember { mutableStateOf(Adjust()) }
    var tab by remember { mutableIntStateOf(0) }
    var tool by remember { mutableIntStateOf(0) }
    var saving by remember { mutableStateOf(false) }
    var confirmLeave by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(a.id) {
        try {
            val f = Api.downloadOriginal(a, ctx.cacheDir.resolve("edit").apply { mkdirs() }.resolve(a.name))
            src = f
            base = decode(f)
        } catch (e: Exception) { error = "無法開啟這張相片（${e.message}）" }
    }
    var turned by remember { mutableStateOf(false) }
    val dirty = adj != Adjust() || crop != Rect(0f, 0f, 1f, 1f) || turned
    androidx.activity.compose.BackHandler(dirty) { confirmLeave = true }

    fun applyRatio(r: Float, b: Bitmap) {
        ratio = r
        val want = when { r == 0f -> return; r < 0 -> b.width.toFloat() / b.height; else -> r }
        val img = b.width.toFloat() / b.height
        crop = if (want > img) { val h = img / want; Rect(0f, (1 - h) / 2, 1f, (1 + h) / 2) } else { val w = want / img; Rect((1 - w) / 2, 0f, (1 + w) / 2, 1f) }
    }

    Column(Modifier.fillMaxSize().background(Color(0xFF0E1114))) {
        Row(Modifier.fillMaxWidth().padding(top = statusBarTop()).height(64.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { if (dirty) confirmLeave = true else nav.popBackStack() }) { Icon(Icons.Filled.Close, "取消", tint = Color.White) }
            Text("編輯", color = Color.White, style = MaterialTheme.typography.titleMedium, modifier = Modifier.weight(1f))
            Appear(dirty, enter = Motion.widthEnter, exit = Motion.widthExit) { TextButton(onClick = { adj = Adjust(); crop = Rect(0f, 0f, 1f, 1f); ratio = 0f; if (turned) scope.launch { src?.let { base = decode(it) }; turned = false } }) { Text("還原", color = Color.White) } }
            Button(enabled = dirty && !saving && base != null, onClick = {
                saving = true
                scope.launch {
                    attempt {
                        val name = saveCopy(a, src!!, base!!, crop, adj)
                        // The NAS makes the thumbnail in the background: wait for it, so the copy never shows as an empty tile.
                        var copy: Asset? = null
                        for (t in 0 until 30) {
                            copy = runCatching { Api.timeline(null, q = name, lib = a.libraryId).assets.firstOrNull { it.name == name && it.folder == a.folder } }.getOrNull()
                            if (copy?.thumbReady == true) break
                            kotlinx.coroutines.delay(500)
                        }
                        // Awaited here: launched on this page's scope they would be cancelled as the editor closes.
                        kotlinx.coroutines.coroutineScope { Home.feeds.forEach { f -> f?.let { launch { it.reload() } } } }
                        // The viewer we return to shows the copy right away, beside the original.
                        copy?.let { c -> if (Viewer.list.none { it.id == c.id }) {
                            val list = Viewer.list.toMutableList().apply { add(indexOfFirst { it.id == a.id } + 1, c) }
                            Viewer.list = list
                            Viewer.start = list.filter { it.id !in Marks.deleted || Viewer.deleted }.indexOfFirst { it.id == c.id }
                        } }
                        Toast.show("已另存為 $name")
                        nav.popBackStack()
                    }
                    saving = false
                }
            }, modifier = Modifier.padding(end = 8.dp)) { Swap(saving) { Text(if (it) "儲存中…" else "儲存副本") } }
        }
        Box(Modifier.weight(1f).fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
            val b = base
            // Keyed on the bitmap too, so a rotate or flip cross-fades instead of jumping.
            Swap(error ?: b ?: Unit, Modifier.fillMaxSize()) { s ->
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    when (s) {
                        is String -> Text(s, color = Color.White)
                        is Bitmap -> CropView(s, crop, ratio, adj, cropping = tab == 0) { crop = it }
                        else -> CircularProgressIndicator()
                    }
                }
            }
        }
        val b = base
        Column(Modifier.fillMaxWidth().padding(bottom = barBottom())) {
            if (b != null) Swap(tab) { tab -> when (tab) {
                0 -> Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { base = rotate(b, -90f); turned = true; crop = Rect(0f, 0f, 1f, 1f); if (ratio != 0f) applyRatio(ratio, base!!) }) { Icon(Icons.Outlined.RotateLeft, "向左旋轉", tint = Color.White) }
                    IconButton(onClick = { base = flip(b); turned = true }) { Icon(Icons.Outlined.Flip, "水平翻轉", tint = Color.White) }
                    ratios.forEach { (label, r) -> FilterChip(ratio == r, { applyRatio(r, b) }, label = { Text(label) }, colors = darkChip()) }
                }
                1 -> Column(Modifier.padding(horizontal = 20.dp)) {
                    val tools = listOf("亮度", "對比", "飽和度", "色溫")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { tools.forEachIndexed { i, t -> FilterChip(tool == i, { tool = i }, label = { Text(t) }, colors = darkChip()) } }
                    val v = when (tool) { 0 -> adj.bright; 1 -> adj.contrast; 2 -> adj.sat; else -> adj.warm }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Slider(v, { x -> adj = when (tool) { 0 -> adj.copy(bright = x); 1 -> adj.copy(contrast = x); 2 -> adj.copy(sat = x); else -> adj.copy(warm = x) } },
                            valueRange = -1f..1f, modifier = Modifier.weight(1f))
                        Text("%+d".format((v * 100).toInt()), color = Color.White, modifier = Modifier.width(48.dp).padding(start = 8.dp))
                    }
                }
                else -> Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    filters.forEachIndexed { i, (label, _) ->
                        Column(Modifier.clip(RoundedCornerShape(12.dp)).clickable { adj = adj.copy(filter = i) }.padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            Image(b.asImageBitmap(), label, contentScale = ContentScale.Crop, colorFilter = ColorFilter.colorMatrix(ColorMatrix(Adjust(filter = i).matrix())),
                                modifier = Modifier.size(64.dp).clip(RoundedCornerShape(10.dp)).then(if (adj.filter == i) Modifier.background(Color.White) .padding(2.dp) else Modifier))
                            Text(label, color = if (adj.filter == i) MaterialTheme.colorScheme.primary else Color.White, style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(top = 4.dp))
                        }
                    }
                }
            } }
            NavigationBar(containerColor = Color.Transparent) {
                listOf(Icons.Outlined.Crop to "裁切", Icons.Outlined.Tune to "調整", Icons.Outlined.AutoAwesome to "濾鏡").forEachIndexed { i, (ic, label) ->
                    NavigationBarItem(tab == i, { tab = i }, icon = { Icon(ic, null) }, label = { Text(label) },
                        colors = NavigationBarItemDefaults.colors(unselectedIconColor = Color.White, unselectedTextColor = Color.White))
                }
            }
        }
    }
    if (confirmLeave) GlassAlert(onDismissRequest = { confirmLeave = false }, title = { Text("捨棄編輯？") }, text = { Text("還沒儲存的變更會不見。") },
        confirmButton = { TextButton(onClick = { confirmLeave = false; nav.popBackStack() }) { Text("捨棄", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirmLeave = false }) { Text("繼續編輯") } })
}

@Composable
private fun darkChip() = FilterChipDefaults.filterChipColors(labelColor = Color.White, selectedContainerColor = MaterialTheme.colorScheme.primary, selectedLabelColor = MaterialTheme.colorScheme.onPrimary)

/** Decodes with EXIF orientation applied, capped at 4096 px on the long side to keep memory in check. */
private suspend fun decode(f: File): Bitmap = withContext(Dispatchers.Default) {
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(f)) { d, info, _ ->
        d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val l = maxOf(info.size.width, info.size.height)
        if (l > 4096) d.setTargetSampleSize((l + 4095) / 4096)
    }
}

private fun rotate(b: Bitmap, deg: Float): Bitmap = Bitmap.createBitmap(b, 0, 0, b.width, b.height, Matrix().apply { postRotate(deg) }, true)
private fun flip(b: Bitmap): Bitmap = Bitmap.createBitmap(b, 0, 0, b.width, b.height, Matrix().apply { postScale(-1f, 1f) }, true)

/** The photo with a draggable crop frame. Corners resize (keeping the ratio when one is set); the middle moves it. */
@Composable
private fun CropView(b: Bitmap, crop: Rect, ratio: Float, adj: Adjust, cropping: Boolean, onCrop: (Rect) -> Unit) {
    var box by remember { mutableStateOf(IntSize.Zero) }
    val img = b.width.toFloat() / b.height
    // Where the photo sits inside the box (ContentScale.Fit).
    val shown = remember(box, img) {
        if (box.width == 0) Rect.Zero else {
            val bw = box.width.toFloat(); val bh = box.height.toFloat()
            if (bw / bh > img) { val w = bh * img; Rect((bw - w) / 2, 0f, (bw + w) / 2, bh) } else { val h = bw / img; Rect(0f, (bh - h) / 2, bw, (bh + h) / 2) }
        }
    }
    val cur by rememberUpdatedState(crop)
    Box(Modifier.fillMaxSize().onSizeChanged { box = it }) {
        Image(b.asImageBitmap(), null, contentScale = ContentScale.Fit, colorFilter = if (adj.identity) null else ColorFilter.colorMatrix(ColorMatrix(adj.matrix())), modifier = Modifier.fillMaxSize())
        if (!cropping && crop == Rect(0f, 0f, 1f, 1f)) return@Box
        DrawCanvas(Modifier.fillMaxSize().then(if (!cropping) Modifier else Modifier.pointerInput(shown, ratio) {
            var mode = 0 // 1..4 corners (tl, tr, bl, br), 5 move
            detectDragGestures(onDragStart = { p ->
                val r = toPx(cur, shown)
                val corners = listOf(r.topLeft, r.topRight, r.bottomLeft, r.bottomRight)
                val near = corners.withIndex().minBy { (it.value - p).getDistance() }
                mode = if ((near.value - p).getDistance() < 48.dp.toPx()) near.index + 1 else if (r.contains(p)) 5 else 0
            }) { ch, d ->
                ch.consume()
                val dx = d.x / shown.width; val dy = d.y / shown.height
                var r = cur
                val min = 0.08f
                r = when (mode) {
                    5 -> { val mx = dx.coerceIn(-r.left, 1 - r.right); val my = dy.coerceIn(-r.top, 1 - r.bottom); r.translate(mx, my) }
                    1 -> Rect((r.left + dx).coerceIn(0f, r.right - min), (r.top + dy).coerceIn(0f, r.bottom - min), r.right, r.bottom)
                    2 -> Rect(r.left, (r.top + dy).coerceIn(0f, r.bottom - min), (r.right + dx).coerceIn(r.left + min, 1f), r.bottom)
                    3 -> Rect((r.left + dx).coerceIn(0f, r.right - min), r.top, r.right, (r.bottom + dy).coerceIn(r.top + min, 1f))
                    4 -> Rect(r.left, r.top, (r.right + dx).coerceIn(r.left + min, 1f), (r.bottom + dy).coerceIn(r.top + min, 1f))
                    else -> r
                }
                if (mode in 1..4 && ratio != 0f) r = keepRatio(r, mode, if (ratio < 0) img else ratio, img)
                onCrop(r)
            }
        })) {
            val r = toPx(crop, shown)
            val dim = Color(0xAA000000)
            drawRect(dim, Offset(shown.left, shown.top), Size(shown.width, r.top - shown.top))
            drawRect(dim, Offset(shown.left, r.bottom), Size(shown.width, shown.bottom - r.bottom))
            drawRect(dim, Offset(shown.left, r.top), Size(r.left - shown.left, r.height))
            drawRect(dim, Offset(r.right, r.top), Size(shown.right - r.right, r.height))
            if (cropping) {
                drawRect(Color.White, r.topLeft, r.size, style = Stroke(2.dp.toPx()))
                for (i in 1..2) {
                    drawLine(Color.White.copy(alpha = .45f), Offset(r.left + r.width * i / 3, r.top), Offset(r.left + r.width * i / 3, r.bottom), 1.dp.toPx())
                    drawLine(Color.White.copy(alpha = .45f), Offset(r.left, r.top + r.height * i / 3), Offset(r.right, r.top + r.height * i / 3), 1.dp.toPx())
                }
                val c = 18.dp.toPx(); val w = 4.dp.toPx()
                listOf(r.topLeft to Offset(1f, 1f), r.topRight to Offset(-1f, 1f), r.bottomLeft to Offset(1f, -1f), r.bottomRight to Offset(-1f, -1f)).forEach { (p, s) ->
                    drawLine(Color.White, p, p + Offset(c * s.x, 0f), w); drawLine(Color.White, p, p + Offset(0f, c * s.y), w)
                }
            }
        }
    }
}

private fun toPx(r: Rect, shown: Rect) = Rect(shown.left + r.left * shown.width, shown.top + r.top * shown.height, shown.left + r.right * shown.width, shown.top + r.bottom * shown.height)

/** Adjusts the moving corner so width/height (in pixels) equals [ratio]. */
private fun keepRatio(r: Rect, corner: Int, ratio: Float, img: Float): Rect {
    // In fractions, pixel ratio = (w * img) / h.
    var w = r.width; var h = r.height
    if (abs(w * img / h - ratio) < 1e-3) return r
    if (w * img / h > ratio) w = h * ratio / img else h = w * img / ratio
    return when (corner) {
        1 -> Rect(r.right - w, r.bottom - h, r.right, r.bottom)
        2 -> Rect(r.left, r.bottom - h, r.left + w, r.bottom)
        3 -> Rect(r.right - w, r.top, r.right, r.top + h)
        else -> Rect(r.left, r.top, r.left + w, r.top + h)
    }
}

/** Renders the edit at full decoded size, uploads it beside the original, and copies date and GPS over. */
private suspend fun saveCopy(a: Asset, src: File, base: Bitmap, crop: Rect, adj: Adjust): String = withContext(Dispatchers.Default) {
    val x = (crop.left * base.width).toInt().coerceIn(0, base.width - 1)
    val y = (crop.top * base.height).toInt().coerceIn(0, base.height - 1)
    val w = (crop.width * base.width).toInt().coerceIn(1, base.width - x)
    val h = (crop.height * base.height).toInt().coerceIn(1, base.height - y)
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    Canvas(out).drawBitmap(base, android.graphics.Rect(x, y, x + w, y + h), android.graphics.Rect(0, 0, w, h),
        Paint(Paint.FILTER_BITMAP_FLAG).apply { if (!adj.identity) colorFilter = ColorMatrixColorFilter(adj.matrix()) })
    val tmp = File(src.parentFile, "edited.jpg")
    tmp.outputStream().use { out.compress(Bitmap.CompressFormat.JPEG, 92, it) }
    out.recycle()
    runCatching {
        val from = ExifInterface(src)
        val to = ExifInterface(tmp)
        listOf(ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_DATETIME, ExifInterface.TAG_OFFSET_TIME_ORIGINAL, ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL,
            ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE, ExifInterface.TAG_GPS_LONGITUDE_REF, ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF)
            .forEach { t -> from.getAttribute(t)?.let { to.setAttribute(t, it) } }
        to.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString()) // pixels are already upright
        to.setAttribute(ExifInterface.TAG_SOFTWARE, "Neko Cloud")
        to.saveAttributes()
    }
    val stem = a.name.substringBeforeLast('.')
    val mtime = a.takenAt?.let { runCatching { OffsetDateTime.parse(it).toInstant().toEpochMilli() }.getOrNull() }
    val bytes = tmp.readBytes()
    var n = 1
    while (true) {
        val name = if (n == 1) "$stem-edited.jpg" else "$stem-edited-$n.jpg"
        val path = if (a.folder.isEmpty()) name else "${a.folder}/$name"
        val uploaded = Api.upload(a.libraryId, path, bytes.size.toLong(), mtime) { from, len -> bytes.toRequestBody("image/jpeg".toMediaType(), from.toInt(), len.toInt()) }
        if (uploaded) { tmp.delete(); return@withContext name }
        if (++n > 50) throw ApiException("找不到可用的檔名")
    }
    @Suppress("UNREACHABLE_CODE")
    error("unreachable")
}
