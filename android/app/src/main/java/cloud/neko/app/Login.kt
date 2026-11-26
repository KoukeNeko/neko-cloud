package cloud.neko.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cloud
import androidx.compose.material.icons.outlined.Visibility
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch

@Composable
fun LoginScreen() {
    var server by remember { mutableStateOf(Auth.lastServer.removePrefix("http://")) }
    var user by remember { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    var show by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val go = {
        if (!busy && server.isNotBlank() && user.isNotBlank() && pass.isNotEmpty()) {
            busy = true; error = null
            scope.launch {
                try { Auth.set(Api.login(server, user.trim(), pass)) } catch (e: Exception) { error = e.message }
                busy = false
            }
        }
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).imePadding()
            .padding(top = statusBarTop() + 48.dp, bottom = navBarBottom() + 24.dp, start = 24.dp, end = 24.dp),
    ) {
        Box(Modifier.size(56.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.primaryContainer), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.Cloud, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(32.dp))
        }
        Spacer(Modifier.height(24.dp))
        Text("連線到你的 NAS", fontSize = 28.sp, lineHeight = 36.sp)
        Spacer(Modifier.height(8.dp))
        Text("用 Neko Cloud 的帳號登入，就能看全家的相片、開啟 NAS 上的檔案。", color = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(32.dp))
        OutlinedTextField(server, { server = it }, label = { Text("NAS 位址") }, placeholder = { Text("nas.local:8080") }, singleLine = true,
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
        if (error != null) shownError = error!!
        Appear(error != null, enter = Motion.expandEnter, exit = Motion.expandExit) { Text(shownError, color = MaterialTheme.colorScheme.error, modifier = Modifier.padding(top = 12.dp, start = 4.dp)) }
        Spacer(Modifier.height(32.dp))
        // Stays enabled while busy (go() ignores repeat taps) so the spinner keeps the button's colors.
        Button(onClick = go, modifier = Modifier.fillMaxWidth().height(52.dp)) {
            Swap(busy) { if (it) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.onPrimary) else Text("登入", fontSize = 15.sp) }
        }
    }
}
