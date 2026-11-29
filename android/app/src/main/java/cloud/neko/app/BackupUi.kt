package cloud.neko.app

import android.Manifest
import android.content.Context
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.foundation.selection.selectable
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.CloudDone
import androidx.compose.material.icons.filled.CloudUpload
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
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import coil3.SingletonImageLoader
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

private val mediaPerms = buildList {
    add(Manifest.permission.READ_MEDIA_IMAGES); add(Manifest.permission.READ_MEDIA_VIDEO); add(Manifest.permission.ACCESS_MEDIA_LOCATION)
    if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
}.toTypedArray()

private fun bucketLabel(b: String) = when (b) { "Camera" -> "相機"; "Screenshots" -> "螢幕截圖"; "Download" -> "下載"; else -> b }

@Composable
fun BackupOnboarding(onDone: () -> Unit) {
    val ctx = LocalContext.current
    var granted by remember { mutableStateOf(false) }
    var buckets by remember { mutableStateOf<List<BucketInfo>?>(null) }
    var chosen by remember { mutableStateOf(Backup.buckets) }
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var lib by remember { mutableStateOf<Library?>(null) }
    var wifi by remember { mutableStateOf(Backup.wifiOnly) }
    var pickLib by remember { mutableStateOf(false) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r -> granted = r[Manifest.permission.READ_MEDIA_IMAGES] == true }
    LaunchedEffect(Unit) {
        ask.launch(mediaPerms)
        attempt { libs = Api.libraries(); lib = libs.firstOrNull { it.photos } ?: libs.firstOrNull() }
    }
    LaunchedEffect(granted) { if (granted) buckets = withContext(Dispatchers.IO) { Backup.bucketInfo(ctx) } }
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = statusBarTop() + 24.dp, bottom = contentBottom(FloatingBarHeight))) {
            Column(Modifier.padding(horizontal = 24.dp)) {
                Icon(Icons.Filled.CloudUpload, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(32.dp))
                Text("把手機的相片備份到 NAS？", fontSize = 24.sp, lineHeight = 32.sp, modifier = Modifier.padding(top = 16.dp, bottom = 8.dp))
                Text("新拍的相片會自動傳到 NAS。手機上的檔案不會被刪除。", color = MaterialTheme.colorScheme.outline)
            }
            SectionTitle("備份這些資料夾")
            Swap(when { !granted -> 0; buckets == null -> 1; else -> 2 }) { s -> Column {
            when {
                s == 0 -> Text("需要相片和影片的存取權，才能列出手機上的資料夾。", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 16.dp))
                s == 1 -> LinearProgressIndicator(Modifier.padding(16.dp).fillMaxWidth())
                buckets.orEmpty().isEmpty() -> Text("手機上沒有相片。", color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 16.dp))
            }
            if (s == 2) buckets?.forEach { b ->
                val on = b.name in chosen
                ListItem(headlineContent = { Text(bucketLabel(b.name)) }, supportingContent = { Text(listOfNotNull("${b.photos} 張相片", if (b.videos > 0) "${b.videos} 部影片" else null).joinToString(" · ")) },
                    leadingContent = { Checkbox(on, { chosen = if (on) chosen - b.name else chosen + b.name }) },
                    modifier = Modifier.clickable { chosen = if (on) chosen - b.name else chosen + b.name }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            } }
            SectionTitle("備份到")
            ListItem(headlineContent = { Text("${lib?.name ?: "（沒有儲存空間）"} › ${Backup.target.replace("/", " › ")}", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                supportingContent = { Text("可以之後在「備份」裡更改") }, leadingContent = { FolderIcon() }, trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                modifier = Modifier.clickable { pickLib = true }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            ListItem(headlineContent = { Text("只在連上 Wi-Fi 時備份") }, trailingContent = { Switch(wifi, { wifi = it }) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
        }
        Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(MaterialTheme.colorScheme.background).padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = barBottom()),
            horizontalArrangement = Arrangement.End) {
            TextButton(onClick = { Backup.asked = true; onDone() }) { Text("稍後再說") }
            Spacer(Modifier.width(8.dp))
            Button(onClick = {
                Backup.buckets = chosen; Backup.wifiOnly = wifi
                lib?.let { Backup.library = it.id; Backup.libraryName = it.name }
                Backup.enabled = granted && lib != null && chosen.isNotEmpty()
                Backup.asked = true
                Backup.schedule(ctx)
                onDone()
            }, enabled = granted && lib != null && chosen.isNotEmpty()) { Text("開始備份") }
        }
    }
    if (pickLib) LibraryPicker(libs, onDismiss = { pickLib = false }) { lib = it; pickLib = false }
}

@Composable
private fun LibraryPicker(libs: List<Library>, onDismiss: () -> Unit, onPick: (Library) -> Unit) {
    GlassAlert(onDismissRequest = onDismiss, title = { Text("備份到哪個儲存空間？") },
        text = {
            Column {
                Text("檔案會放在「${Backup.target}」資料夾。選有勾「索引相片與影片」的儲存空間，備份的相片才會出現在時間軸。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline)
                Spacer(Modifier.height(8.dp))
                libs.forEach { l ->
                    ListItem(headlineContent = { Text(l.name) }, supportingContent = { Text(if (l.photos) "相片儲存空間" else "一般儲存空間") },
                        leadingContent = { FolderIcon() }, modifier = Modifier.clickable { onPick(l) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
                }
            }
        }, confirmButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}

@Composable
fun BackupScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val progress by Backup.progress.collectAsState()
    val state by Backup.state.collectAsState()
    val tick by Backup.tick.collectAsState()
    var pending by remember { mutableStateOf<List<LocalItem>>(emptyList()) }
    var freeable by remember { mutableStateOf<List<LocalItem>>(emptyList()) }
    var verifying by remember { mutableStateOf(false) }
    var verificationMessage by remember { mutableStateOf<String?>(null) }
    var total by remember { mutableIntStateOf(0) }
    var editBuckets by remember { mutableStateOf(false) }
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var pickLib by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val freeUp = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { Backup.tick.value++ }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { Backup.tick.value++ }
    LaunchedEffect(Unit) { ask.launch(mediaPerms); attempt { libs = Api.libraries() } }
    LaunchedEffect(tick, progress?.done) {
        withContext(Dispatchers.IO) {
            val all = Backup.scan(ctx)
            val done = Backup.uploaded()
            total = all.size; pending = all.filter { it.key !in done }; freeable = all.filter { it.key in done }
        }
    }
    val doneCount = total - pending.size
    val done = smooth(if (total == 0) 0f else doneCount.toFloat() / total)
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().pageBackdrop().verticalScroll(rememberScrollState())
            .padding(top = contentTop(), bottom = contentBottom(NavBarHeight))) {
            Card(Modifier.padding(horizontal = 16.dp).fillMaxWidth(), shape = RoundedCornerShape(20.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer)) {
                Column(Modifier.padding(20.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        val all = pending.isEmpty() && total > 0
                        Box(Modifier.size(56.dp), contentAlignment = Alignment.Center) {
                            Swap(!all && Backup.enabled) { ring ->
                                if (ring) CircularProgressIndicator(progress = { done }, Modifier.fillMaxSize(), strokeWidth = 5.dp, trackColor = MaterialTheme.colorScheme.outlineVariant)
                                else Box(Modifier.fillMaxSize().clip(CircleShape).background(MaterialTheme.colorScheme.primaryContainer))
                            }
                            Swap(all) { Icon(if (it) Icons.Filled.CloudDone else Icons.Outlined.CloudUpload, null, tint = MaterialTheme.colorScheme.primary) }
                        }
                        Column(Modifier.padding(start = 16.dp).weight(1f).animateContentSize(Motion.enter())) {
                            Swap(when {
                                !Backup.enabled -> "自動備份已關閉"
                                total == 0 -> "沒有要備份的相片"
                                pending.isEmpty() -> "已全部備份"
                                state == "running" -> "正在備份 · 剩 ${pending.size} 項"
                                state == "waiting-wifi" -> "等待連上 Wi-Fi · 剩 ${pending.size} 項"
                                state == "paused" -> "已暫停 · 剩 ${pending.size} 項"
                                else -> "剩 ${pending.size} 項等待備份"
                            }) { Text(it, style = MaterialTheme.typography.titleMedium) }
                            Text(when {
                                Backup.lastError != null && state == "error" -> Backup.lastError!!
                                pending.isEmpty() && Backup.lastRun > 0 -> "$total 項 · 最後一次 ${java.text.SimpleDateFormat("M/d HH:mm").format(java.util.Date(Backup.lastRun))}"
                                (progress?.waitingCharge ?: 0) > 0 -> "${progress!!.waitingCharge} 部影片等到充電時再傳"
                                Backup.wifiOnly -> "只透過 Wi-Fi"
                                else -> "透過 Wi-Fi 或行動網路"
                            }, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, maxLines = 2)
                        }
                    }
                    Appear(Backup.enabled && pending.isNotEmpty(), enter = Motion.expandEnter, exit = Motion.expandExit) { Column {
                        LinearProgressIndicator(progress = { done }, Modifier.fillMaxWidth().padding(top = 16.dp, bottom = 8.dp))
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("$doneCount / $total 項已在 NAS 上", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, modifier = Modifier.weight(1f))
                            Swap(state == "running") { running ->
                                if (running) FilledTonalButton(onClick = { Backup.stop(ctx) }) { Icon(Icons.Outlined.Pause, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("暫停") }
                                else FilledTonalButton(onClick = { Backup.runNow(ctx) }) { Icon(Icons.Outlined.PlayArrow, null, Modifier.size(18.dp)); Spacer(Modifier.width(6.dp)); Text("立即備份") }
                            }
                        }
                    } }
                    Appear(!Backup.enabled, enter = Motion.expandEnter, exit = Motion.expandExit) { Button(onClick = { if (Backup.library.isEmpty()) pickLib = true else { Backup.enabled = true; Backup.schedule(ctx) } }, modifier = Modifier.padding(top = 16.dp)) { Text("開啟自動備份") } }
                }
            }
            Appear(Backup.enabled && pending.isEmpty() && freeable.isNotEmpty(), enter = Motion.expandEnter, exit = Motion.expandExit) {
                Card(Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp).fillMaxWidth(), shape = RoundedCornerShape(20.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer)) {
                    Column(Modifier.padding(20.dp)) {
                        Text("騰出手機空間", style = MaterialTheme.typography.titleSmall)
                        Text(verificationMessage ?: "刪除前會重新確認 NAS 上的原始檔案。每次最多刪除 2,000 個項目。", style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(top = 4.dp, bottom = 16.dp))
                        FilledTonalButton(enabled = !verifying, onClick = {
                            val candidates = freeable
                            val session = Auth.session.value
                            verifying = true
                            verificationMessage = null
                            scope.launch {
                                try {
                                    val verified = Backup.verifyFreeable(ctx, candidates)
                                    if (Auth.session.value != session) {
                                        verificationMessage = "登入已變更，請重新驗證"
                                    } else if (verified.isEmpty()) {
                                        verificationMessage = "無法確認 NAS 上有相同的原始檔案。手機上的檔案已保留。"
                                    } else {
                                        if (verified.size < candidates.size) {
                                            verificationMessage = "本次確認了 ${verified.size} 個項目，其餘檔案仍保留在手機上。"
                                        }
                                        val pi = android.provider.MediaStore.createDeleteRequest(ctx.contentResolver, verified.map { it.uri })
                                        freeUp.launch(IntentSenderRequest.Builder(pi.intentSender).build())
                                    }
                                } catch (e: ApiException) {
                                    verificationMessage = e.message
                                } catch (_: IllegalArgumentException) {
                                    verificationMessage = "無法開啟系統刪除確認，請重試。"
                                } catch (_: SecurityException) {
                                    verificationMessage = "沒有刪除這些檔案的權限。"
                                } finally {
                                    verifying = false
                                }
                            }
                        }) { Text(if (verifying) "正在驗證 NAS 備份…" else "驗證並檢視") }
                    }
                }
            }
            Appear(Backup.enabled && pending.isNotEmpty(), enter = Motion.expandEnter, exit = Motion.expandExit) { Column(Modifier.animateContentSize(Motion.enter())) {
                Swap(state == "running") { SectionTitle(if (it) "正在上傳" else "等待備份") }
                Swap(pending.take(3)) { shown -> Column { shown.forEach { it ->
                    val current = progress?.current == it.name && state == "running"
                    ListItem(headlineContent = { Text(it.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        supportingContent = {
                            val sending = current && (progress?.size ?: 0) > 0
                            val f = smooth(if (sending) progress!!.sent.toFloat() / progress!!.size else 0f)
                            Swap(sending) { s -> if (s) LinearProgressIndicator(progress = { f }, Modifier.fillMaxWidth().padding(top = 8.dp))
                            else Text(if (it.video && Backup.videosOnCharge && !Backup.charging(ctx)) "等到充電時再上傳" else fmtBytes(it.size)) }
                        },
                        leadingContent = { coil3.compose.AsyncImage(it.uri, null, contentScale = androidx.compose.ui.layout.ContentScale.Crop, modifier = Modifier.size(40.dp).clip(RoundedCornerShape(10.dp))) },
                        trailingContent = if (it.video && Backup.videosOnCharge && !Backup.charging(ctx)) ({ Icon(Icons.Outlined.Bolt, null) }) else null,
                        colors = ListItemDefaults.colors(containerColor = Color.Transparent))
                } } }
            } }
            SectionTitle("設定")
            SettingRow("備份的資料夾", Backup.buckets.joinToString("、") { bucketLabel(it) }.ifEmpty { "未選擇" }) { editBuckets = true }
            SettingRow("備份位置", "${Backup.libraryName.ifEmpty { "未選擇" }} › ${Backup.target.replace("/", " › ")}") { nav.navigate("backup-target") }
            SwitchRow("只在連上 Wi-Fi 時備份", Backup.wifiOnly) { Backup.wifiOnly = it; Backup.schedule(ctx) }
            SwitchRow("影片等到充電時再傳", Backup.videosOnCharge) { Backup.videosOnCharge = it }
            Appear(Backup.enabled, enter = Motion.expandEnter, exit = Motion.expandExit) { SettingRow("關閉自動備份", "已上傳的相片會留在 NAS 上") { Backup.enabled = false; Backup.schedule(ctx); Backup.state.value = "idle" } }
        }
        GlassTopBar(title = "備份", actions = { BarAvatar { nav.navigate("account") } })
    }
    if (editBuckets) BucketDialog(onDismiss = { editBuckets = false })
    if (pickLib) LibraryPicker(libs, onDismiss = { pickLib = false }) { l ->
        pickLib = false; Backup.library = l.id; Backup.libraryName = l.name; Backup.enabled = true; Backup.schedule(ctx)
    }
}

/** Where backups go: device name, library, folder and how files are organised. Same options as the Windows app. */
@Composable
fun BackupTargetScreen(nav: NavHostController) {
    val tick by Backup.tick.collectAsState() // Backup's settings are prefs; this re-reads them after each change
    val scope = rememberCoroutineScope()
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var pickLib by remember { mutableStateOf(false) }
    var editName by remember { mutableStateOf(false) }
    var editFolder by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { attempt { libs = Api.libraries() } }
    fun save(change: () -> Unit) { change(); scope.launch { attempt { Backup.syncDevice() } } }
    key(tick) {
        Box(Modifier.fillMaxSize()) {
            Column(Modifier.fillMaxSize().pageBackdrop().verticalScroll(rememberScrollState())
                .padding(top = contentTop(), bottom = contentBottom())) {
                Card(Modifier.padding(horizontal = 16.dp).fillMaxWidth(), shape = RoundedCornerShape(20.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer)) {
                    Row(Modifier.padding(20.dp), verticalAlignment = Alignment.Top) {
                        FolderIcon()
                        Column(Modifier.padding(start = 16.dp).weight(1f)) {
                            Text("新相片會存到", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.outline)
                            Text(Backup.preview(), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 4.dp))
                        }
                    }
                }
                SectionTitle("這支手機")
                SettingRow("裝置名稱", Backup.deviceName) { editName = true }
                SectionTitle("備份到")
                SettingRow("儲存空間", Backup.libraryName.ifEmpty { "未選擇" }) { pickLib = true }
                ChoiceRow("預設資料夾", Backup.defaultFolder, Backup.folder.isEmpty()) { save { Backup.folder = "" } }
                ChoiceRow("自訂", Backup.folder.ifEmpty { "選擇儲存空間裡的資料夾" }, Backup.folder.isNotEmpty()) { if (Backup.library.isNotEmpty()) editFolder = true }
                SectionTitle("整理方式")
                ToggleRow("自動建立年／月資料夾", "依拍攝日期放進 2026 › 11 這樣的資料夾", Backup.byMonth) { v -> save { Backup.byMonth = v } }
                ToggleRow("依拍攝日期改名", "例如 IMG_20261126_095412.jpg，同一秒的會加上 _1、_2", Backup.rename) { v -> save { Backup.rename = v } }
                Text("更改只影響之後備份的檔案，已經在 NAS 上的不會搬動。Windows 版的備份也用相同的規則。", style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp))
            }
            GlassTopBar(title = "備份位置", navIcon = Icons.AutoMirrored.Filled.ArrowBack, onNav = { nav.popBackStack() })
        }
    }
    if (pickLib) LibraryPicker(libs, onDismiss = { pickLib = false }) { l -> pickLib = false; save { Backup.library = l.id; Backup.libraryName = l.name } }
    if (editName) TextDialog("裝置名稱", Backup.deviceName, "會用在預設資料夾的名稱，方便在 NAS 上分辨是哪支手機。", path = false, onDismiss = { editName = false }) { v ->
        editName = false; save { Backup.deviceName = v }
    }
    if (editFolder) FolderPicker(
        lib = Backup.library,
        libName = Backup.libraryName.ifEmpty { "儲存空間" },
        title = "選擇備份資料夾",
        confirmLabel = "選擇",
        initialPath = Backup.folder.ifEmpty { "." },
        allowRoot = false,
        rootHint = "請先點進一個資料夾或建立新資料夾作為備份位置。",
        onDismiss = { editFolder = false },
    ) { dest ->
        editFolder = false
        save { Backup.folder = dest }
    }
}

@Composable
private fun ChoiceRow(title: String, sub: String, selected: Boolean, onClick: () -> Unit) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(sub, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        trailingContent = if (selected) ({ Icon(Icons.Filled.Check, "已選擇", tint = MaterialTheme.colorScheme.primary) }) else null,
        modifier = Modifier.selectable(selected, onClick = onClick, role = androidx.compose.ui.semantics.Role.RadioButton), colors = ListItemDefaults.colors(containerColor = Color.Transparent))
}

@Composable
private fun ToggleRow(title: String, sub: String, on: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(sub) }, trailingContent = { Switch(on, onChange) },
        modifier = Modifier.clickable { onChange(!on) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
}

@Composable
private fun TextDialog(title: String, initial: String, hint: String, path: Boolean, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var v by remember { mutableStateOf(initial) }
    // Mirrors nekod's checks; a path may contain / but a device name may not.
    val bad = v.isBlank() || v.trim().startsWith(".") || v.any { it in "\\:*?\"<>|" } || (!path && ('/' in v || v.trim().codePointCount(0, v.trim().length) > 64))
    GlassAlert(onDismissRequest = onDismiss, title = { Text(title) },
        text = {
            Column {
                OutlinedTextField(v, { v = it }, singleLine = true, isError = bad && v.isNotEmpty(), modifier = Modifier.fillMaxWidth())
                Text(if (bad && v.isNotEmpty()) if (path) "不能有 \\ : * ? \" < > |，也不能以 . 開頭" else "最多 64 個字，不能有 / \\ : * ? \" < > |，也不能以 . 開頭" else hint, style = MaterialTheme.typography.bodySmall,
                    color = if (bad && v.isNotEmpty()) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.outline, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = { TextButton(onClick = { onSave(v.trim()) }, enabled = !bad) { Text("儲存") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}

@Composable
private fun BucketDialog(onDismiss: () -> Unit) {
    val ctx = LocalContext.current
    var buckets by remember { mutableStateOf<List<BucketInfo>?>(null) }
    var chosen by remember { mutableStateOf(Backup.buckets) }
    LaunchedEffect(Unit) { buckets = withContext(Dispatchers.IO) { Backup.bucketInfo(ctx) } }
    GlassAlert(onDismissRequest = onDismiss, title = { Text("備份的資料夾") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Appear(buckets == null, enter = Motion.expandEnter, exit = Motion.expandExit) { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                buckets?.forEach { b ->
                    val on = b.name in chosen
                    Row(Modifier.fillMaxWidth().clickable { chosen = if (on) chosen - b.name else chosen + b.name }.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(on, { chosen = if (on) chosen - b.name else chosen + b.name })
                        Column { Text(bucketLabel(b.name)); Text("${b.photos + b.videos} 項", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline) }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { Backup.buckets = chosen; Backup.schedule(ctx); onDismiss() }) { Text("儲存") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } })
}

@Composable
private fun SettingRow(title: String, sub: String, onClick: () -> Unit) {
    ListItem(headlineContent = { Text(title) }, supportingContent = { Text(sub, maxLines = 1, overflow = TextOverflow.Ellipsis) }, trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
        modifier = Modifier.clickable(onClick = onClick), colors = ListItemDefaults.colors(containerColor = Color.Transparent))
}

@Composable
private fun SwitchRow(title: String, on: Boolean, onChange: (Boolean) -> Unit) {
    var v by remember { mutableStateOf(on) }
    ListItem(headlineContent = { Text(title) }, trailingContent = { Switch(v, { v = it; onChange(it) }) },
        modifier = Modifier.clickable { v = !v; onChange(v) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
}

private fun dirSize(f: java.io.File): Long = if (!f.exists()) 0 else f.walkBottomUp().filter { it.isFile }.sumOf { it.length() }

/** The counts from GET /music this screen shows; the rest of the summary is ignored. */
@Serializable private data class MusicIndex(val tracks: Int = 0, val files: Int? = null, val scanning: Boolean = false)

/** Indexed / files on disk; the total is "—" until the NAS has counted them. */
private fun indexCount(indexed: Int, total: Int?) = "%,d / %s".format(indexed, total?.let { "%,d".format(it) } ?: "—")

@Composable
fun AccountScreen(nav: NavHostController) {
    val ctx = LocalContext.current
    val s = Auth.session.value ?: return
    var online by remember { mutableStateOf<Boolean?>(null) }
    var isAdmin by remember(s.token) { mutableStateOf(false) }
    var libs by remember { mutableStateOf(listOf<Library>()) }
    var photoIndex by remember { mutableStateOf<PhotoIndexStatus?>(null) }
    var musicIndex by remember { mutableStateOf<MusicIndex?>(null) }
    var kept by remember { mutableLongStateOf(0L) }
    var keptN by remember { mutableIntStateOf(0) }
    var cache by remember { mutableLongStateOf(0L) }
    var confirmOut by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(s.token) { attempt { isAdmin = Api.get<User>(ApiPaths.ME).isAdmin } }
    LaunchedEffect(Unit) {
        online = Api.reachable()
        attempt { libs = Api.libraries() }
        // A NAS older than 0.0.17 has neither count: the rows stay hidden instead of showing an error.
        runCatching { photoIndex = Api.get<PhotoIndexStatus>(ApiPaths.PHOTOS_STATUS) }
        runCatching { musicIndex = Api.get<MusicIndex>(ApiPaths.MUSIC) }
        withContext(Dispatchers.IO) {
            val k = ctx.filesDir.resolve("kept"); kept = dirSize(k); keptN = if (k.exists()) k.walk().count { it.isFile } else 0
            cache = dirSize(ctx.cacheDir)
        }
    }
    Box(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().pageBackdrop().verticalScroll(rememberScrollState()).padding(top = contentTop(), bottom = contentBottom())) {
            Row(Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                Avatar(s.username, size = 64.dp)
                Column(Modifier.padding(start = 12.dp)) {
                    Text(s.username, fontSize = 22.sp)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(8.dp).clip(CircleShape).background(when (online) { true -> Color(0xFF2E9E5E); false -> MaterialTheme.colorScheme.error; null -> MaterialTheme.colorScheme.outline }))
                        Spacer(Modifier.width(6.dp))
                        Text((when (online) { true -> "已連線 "; false -> "連不上 "; null -> "檢查中 " }) + s.server.removePrefix("http://"), color = MaterialTheme.colorScheme.outline, style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
            SectionTitle("NAS 儲存空間")
            libs.forEach { l ->
                ListItem(headlineContent = { Text(l.name) }, supportingContent = { Text(if (l.photos) "相片儲存空間" else "一般儲存空間") }, leadingContent = { FolderIcon() },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            SectionTitle("索引狀態")
            photoIndex?.let { p ->
                ListItem(headlineContent = { Text("相片") }, supportingContent = if (p.scanning) ({ Text("掃描中") }) else null,
                    leadingContent = { Icon(Icons.Outlined.PhotoLibrary, null) }, trailingContent = { Text(indexCount(p.indexed, p.total)) },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            musicIndex?.let { m ->
                ListItem(headlineContent = { Text("音樂") }, supportingContent = if (m.scanning) ({ Text("掃描中") }) else null,
                    leadingContent = { Icon(Icons.Outlined.MusicNote, null) }, trailingContent = { Text(indexCount(m.tracks, m.files)) },
                    colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            }
            SectionTitle("這支手機")
            ListItem(headlineContent = { Text("保留在手機上的檔案") }, supportingContent = { Text("$keptN 個檔案 · ${fmtBytes(kept)}") }, leadingContent = { Icon(Icons.Outlined.OfflinePin, null) },
                trailingContent = if (keptN > 0) ({ TextButton(onClick = { ctx.filesDir.resolve("kept").deleteRecursively(); kept = 0; keptN = 0 }) { Text("全部移除") } }) else null,
                colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            ListItem(headlineContent = { Text("縮圖快取") }, supportingContent = { Text(fmtBytes(cache)) }, leadingContent = { Icon(Icons.Outlined.PhotoSizeSelectLarge, null) },
                trailingContent = { TextButton(onClick = {
                    scope.launch { withContext(Dispatchers.IO) { SingletonImageLoader.get(ctx).diskCache?.clear(); ctx.cacheDir.resolve("open").deleteRecursively() }; SingletonImageLoader.get(ctx).memoryCache?.clear(); cache = dirSize(ctx.cacheDir) }
                }) { Text("清除") } }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            ListItem(headlineContent = { Text("關於 Neko Cloud") }, supportingContent = { Text("版本 0.1.0 · 地圖 © OpenStreetMap 貢獻者") }, leadingContent = { Icon(Icons.Outlined.Info, null) },
                colors = ListItemDefaults.colors(containerColor = Color.Transparent))
            if (isAdmin) ServerUpdateAction()
            ListItem(headlineContent = { Text("登出", color = MaterialTheme.colorScheme.error) }, supportingContent = { Text("會停止自動備份") },
                leadingContent = { Icon(Icons.AutoMirrored.Outlined.Logout, null, tint = MaterialTheme.colorScheme.error) },
                modifier = Modifier.clickable { confirmOut = true }, colors = ListItemDefaults.colors(containerColor = Color.Transparent))
        }
        GlassTopBar(title = "帳號", navIcon = Icons.Filled.Close, onNav = { nav.popBackStack() })
    }
    if (confirmOut) GlassAlert(onDismissRequest = { confirmOut = false }, title = { Text("登出？") }, text = { Text("自動備份會停止。已經在 NAS 上的相片不受影響。") },
        confirmButton = { TextButton(onClick = {
            confirmOut = false
            scope.launch {
                runCatching { Api.send("POST", "/logout") }
                Backup.enabled = false; Backup.schedule(ctx); Backup.asked = false
                Home.feeds.fill(null); Marks.favs.clear(); Marks.favsLoaded = false
                Auth.set(null)
            }
        }) { Text("登出", color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton(onClick = { confirmOut = false }) { Text("取消") } })
}
