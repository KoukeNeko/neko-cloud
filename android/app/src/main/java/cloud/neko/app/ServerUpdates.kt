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
    // Update scope awaiting confirmation: "" for everything, "api" or "background".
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
    // A separate worker process lets the API update alone and the background work follow later.
    val split = update?.background?.isNotEmpty() == true
    val behind = split && update?.background != update?.current
    val canApply = update?.ready == true && !active && error == null
    val state = error ?: when (update?.state) {
        "queued" -> "已排程更新至 v${update.target}"
        "running" -> "正在更新至 v${update.target}"
        "done" -> "已完成 v${update.target} 更新"
        "failed" -> "更新至 v${update.target} 失敗。請查看 updater 日誌。"
        else -> when {
            update == null -> "正在讀取…"
            !update.ready -> "Compose 更新服務尚未啟用"
            update.available -> "有可用更新 v${update.latest}"
            behind -> "背景工作仍是 v${update.background}"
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
                if (split) Text("背景工作版本 ${update?.background}")
                if (state.isNotEmpty()) Text(state)
                TextButton(enabled = !busy && !active, onClick = {
                    scope.launch { busy = true; try { refresh(true) } finally { busy = false } }
                }) { Text("檢查更新") }
                if (canApply && split && update?.available == true) {
                    TextButton(enabled = !busy, onClick = { confirmation = "api" }) { Text("只更新 API 與網頁") }
                }
                if (canApply && behind) {
                    TextButton(enabled = !busy, onClick = { confirmation = "background" }) { Text("更新背景工作") }
                }
            }
        },
        confirmButton = {
            if (canApply && update?.available == true) {
                TextButton(enabled = !busy, onClick = { confirmation = "" }) { Text(if (split) "全部更新" else "更新伺服器") }
            }
        },
        dismissButton = { TextButton(onClick = { visible = false }) { Text("關閉") } },
    )
    confirmation?.let { updateScope ->
        val target = (if (updateScope == "background") update?.current else update?.latest).orEmpty()
        val label = when (updateScope) {
            "api" -> "只更新 API 與網頁"
            "background" -> "更新背景工作"
            else -> if (split) "全部更新" else "更新伺服器"
        }
        AlertDialog(
            onDismissRequest = { confirmation = null },
            title = { Text("${label}至 v$target？") },
            text = {
                Text(
                    when (updateScope) {
                        "api" -> "背景工作繼續執行舊版本，之後可在這裡更新。"
                        "background" -> "進行中的掃描與索引會中斷，之後從頭開始。"
                        else -> if (split) "會重新啟動 API、背景工作與 ML 服務，進行中的掃描會從頭開始。" else "更新期間，Neko Cloud 與 ML 服務可能暫時無法連線。"
                    },
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirmation = null
                    scope.launch {
                        busy = true
                        try {
                            Api.send("POST", ApiPaths.SERVER_UPDATE_APPLY, buildJsonObject { put("target", target); put("scope", updateScope) })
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
                }) { Text(label) }
            },
            dismissButton = { TextButton(onClick = { confirmation = null }) { Text("取消") } },
        )
    }
}
