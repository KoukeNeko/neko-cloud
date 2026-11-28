package cloud.neko.app

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

@Composable
fun ServerUpdateAction() {
    var visible by remember { mutableStateOf(false) }
    var info by remember { mutableStateOf<ServerUpdateStatus?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var confirmation by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val active = info?.state in listOf("queued", "running")

    suspend fun refresh(check: Boolean = false) {
        try {
            info = Api.get(ApiPaths.SERVER_UPDATE_STATUS, "check" to if (check) "1" else null)
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = if (info?.state in listOf("queued", "running")) "正在等待伺服器重新啟動…" else e.message ?: "無法取得更新狀態"
        }
    }

    ListItem(
        modifier = Modifier.clickable { visible = true },
        colors = ListItemDefaults.colors(containerColor = Color.Transparent),
    ) { Text("伺服器更新") }

    LaunchedEffect(visible) { if (visible) refresh() }
    LaunchedEffect(visible, active) {
        if (visible && active) while (info?.state in listOf("queued", "running")) {
            delay(3000)
            refresh()
        }
    }

    if (!visible) return
    val update = info
    val state = error ?: when (update?.state) {
        "queued" -> "已排程更新至 v${update.target}"
        "running" -> "正在更新至 v${update.target}"
        "done" -> "已完成 v${update.target} 更新"
        "failed" -> "更新至 v${update.target} 失敗。請查看 updater 日誌。"
        else -> when {
            update == null -> "正在讀取…"
            !update.ready -> "Compose 更新服務尚未啟用"
            update.available -> "有可用更新 v${update.latest}"
            update.latest.isNotEmpty() -> "沒有可直接套用的穩定版更新"
            else -> ""
        }
    }
    AlertDialog(
        onDismissRequest = { visible = false },
        title = { Text("伺服器更新") },
        text = {
            Column {
                Text("目前版本 ${update?.current ?: "—"}")
                Text("最新穩定版 ${update?.latest?.ifEmpty { "—" } ?: "—"}")
                if (state.isNotEmpty()) Text(state)
                TextButton(enabled = !busy && !active, onClick = {
                    scope.launch { busy = true; try { refresh(true) } finally { busy = false } }
                }) { Text("檢查更新") }
            }
        },
        confirmButton = {
            if (update?.ready == true && update.available && !active && error == null) {
                TextButton(enabled = !busy, onClick = { confirmation = update.latest }) { Text("更新伺服器") }
            }
        },
        dismissButton = { TextButton(onClick = { visible = false }) { Text("關閉") } },
    )
    confirmation?.let { target ->
        AlertDialog(
            onDismissRequest = { confirmation = null },
            title = { Text("更新伺服器至 v$target？") },
            text = { Text("更新期間，Neko Cloud 與 ML 服務可能暫時無法連線。") },
            confirmButton = {
                TextButton(onClick = {
                    confirmation = null
                    scope.launch {
                        busy = true
                        try {
                            Api.send("POST", ApiPaths.SERVER_UPDATE_APPLY, buildJsonObject { put("target", target) })
                            info = update?.copy(available = false, state = "queued", target = target)
                            refresh()
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            error = e.message ?: "無法排程更新"
                        } finally {
                            busy = false
                        }
                    }
                }) { Text("更新伺服器") }
            },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text("取消") } },
        )
    }
}
