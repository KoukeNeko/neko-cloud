package cloud.neko.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/**
 * QR pairing, kept outside the composition: the one-time code is spent on claim, so a rotation or
 * Activity restart while waiting for web approval must not drop the polling.
 */
object PairIntent {
    /** A nekocloud://pair link that opened the app (scanned with the system camera). */
    val uri = MutableStateFlow<String?>(null)
    /** The local-network permission prompt is settled; claiming before that would fail to reach the NAS. */
    val lanAnswered = MutableStateFlow(false)
    val waiting = MutableStateFlow<Api.Pairing.Waiting?>(null)
    val busy = MutableStateFlow(false)
    val error = MutableStateFlow<String?>(null)
    private val scope = kotlinx.coroutines.MainScope()
    private var job: Job? = null

    fun start(raw: String) {
        if (busy.value) return
        busy.value = true; error.value = null
        job = scope.launch {
            try {
                var r = Api.claimPair(raw)
                // The web approves within the code's 3-minute life; poll every 2 s until then.
                repeat(90) {
                    val w = r as? Api.Pairing.Waiting ?: return@repeat
                    waiting.value = w
                    delay(2000)
                    r = Api.pollPair(w)
                }
                when (val done = r) {
                    is Api.Pairing.Done -> Auth.set(done.session)
                    is Api.Pairing.Waiting -> error.value = "等待網頁核准逾時，請重新產生 QR Code。"
                }
            } catch (e: Exception) {
                if (e !is kotlinx.coroutines.CancellationException) error.value = e.message
            } finally {
                busy.value = false; waiting.value = null
            }
        }
    }

    fun cancel() { job?.cancel() }
}

@Composable
fun LoginScreen() {
    var server by remember { mutableStateOf(Auth.lastServer.removePrefix("http://")) }
    var user by remember { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    var show by remember { mutableStateOf(false) }
    var loggingIn by remember { mutableStateOf(false) }
    var loginError by remember { mutableStateOf<String?>(null) }
    val pairing by PairIntent.busy.collectAsState()
    val pairError by PairIntent.error.collectAsState()
    val waiting by PairIntent.waiting.collectAsState()
    val busy = loggingIn || pairing
    val error = loginError ?: pairError
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    val go = {
        if (!busy && server.isNotBlank() && user.isNotBlank() && pass.isNotEmpty()) {
            loggingIn = true; loginError = null; PairIntent.error.value = null
            scope.launch {
                try { Auth.set(Api.login(server, user.trim(), pass)) } catch (e: Exception) { loginError = e.message }
                loggingIn = false
            }
        }
    }
    val pair: (String) -> Unit = { raw -> if (!loggingIn) { loginError = null; PairIntent.start(raw) } }
    val scan = {
        GmsBarcodeScanning.getClient(ctx, GmsBarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build())
            .startScan()
            .addOnSuccessListener { b -> b.rawValue?.let(pair) }
            .addOnFailureListener { loginError = "無法開啟掃描器：${it.message}" }
        Unit
    }
    val incoming by PairIntent.uri.collectAsState()
    val lanAnswered by PairIntent.lanAnswered.collectAsState()
    LaunchedEffect(incoming, lanAnswered) { if (lanAnswered) incoming?.let { PairIntent.uri.value = null; pair(it) } }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).imePadding()
            .padding(top = statusBarTop() + 48.dp, bottom = navBarBottom() + 24.dp, start = 24.dp, end = 24.dp),
    ) {
        Box(Modifier.size(56.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.Cloud, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(32.dp))
        }
        Spacer(Modifier.height(24.dp))
        val w = waiting
        if (w != null) {
            Text("等待網頁核准", fontSize = 28.sp, lineHeight = 36.sp)
            Spacer(Modifier.height(8.dp))
            Text("請確認電腦網頁上顯示相同的核對碼，再按「核准並登入」。", color = MaterialTheme.colorScheme.outline)
            Spacer(Modifier.height(32.dp))
            Text(w.verifyCode, fontSize = 44.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.align(Alignment.CenterHorizontally))
            Spacer(Modifier.height(32.dp))
            OutlinedButton(onClick = { PairIntent.cancel() }, modifier = Modifier.fillMaxWidth().height(52.dp)) { Text("取消", fontSize = 15.sp) }
            return@Column
        }
        Text("連線到你的 NAS", fontSize = 28.sp, lineHeight = 36.sp)
        Spacer(Modifier.height(8.dp))
        Text("在電腦開 Neko Cloud 網頁，從右上角選「掃碼配對手機」，再掃描畫面上的 QR Code。", color = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(24.dp))
        Button(onClick = scan, modifier = Modifier.fillMaxWidth().height(52.dp)) {
            Icon(Icons.Outlined.QrCodeScanner, null, Modifier.size(20.dp)); Spacer(Modifier.width(8.dp)); Text("掃描 QR Code 登入", fontSize = 15.sp)
        }
        Spacer(Modifier.height(32.dp))
        Text("或用帳號密碼登入", color = MaterialTheme.colorScheme.outline, fontSize = 13.sp)
        Spacer(Modifier.height(12.dp))
        OutlinedTextField(server, { if (it.trim().startsWith("nekocloud://pair?")) pair(it) else server = it }, label = { Text("NAS 位址") }, placeholder = { Text("nas.local:8080") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next), modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(16.dp))
        OutlinedTextField(user, { user = it }, label = { Text("帳號") }, singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next), modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(16.dp))
        OutlinedTextField(pass, { pass = it }, label = { Text("密碼") }, singleLine = true,
            visualTransformation = if (show) VisualTransformation.None else PasswordVisualTransformation(),
            trailingIcon = { IconButton(onClick = { show = !show }) { Icon(if (show) Icons.Outlined.VisibilityOff else Icons.Outlined.Visibility, if (show) "隱藏密碼" else "顯示密碼") } },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go),
            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onGo = { go() }), modifier = Modifier.fillMaxWidth())
        var shownError by remember { mutableStateOf("") }
        if (error != null) shownError = error
        Appear(error != null, enter = Motion.expandEnter, exit = Motion.expandExit) { Text(shownError, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 12.dp, start = 4.dp)) }
        Spacer(Modifier.height(32.dp))
        // Stays enabled while busy (go() ignores repeat taps) so the spinner keeps the button's colors.
        OutlinedButton(onClick = go, modifier = Modifier.fillMaxWidth().height(52.dp)) {
            Swap(busy) { if (it) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) else Text("登入", fontSize = 15.sp) }
        }
    }
}
