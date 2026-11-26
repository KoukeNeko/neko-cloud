package cloud.neko.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.CollectionsBookmark
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.outlined.CloudUpload
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.kyant.backdrop.backdrops.rememberLayerBackdrop

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge() // draw under the status and gesture bars; bars that float over content are glass
        setContent { NekoTheme { Root() } }
    }
}

private data class Tab(val route: String, val label: String, val on: ImageVector, val off: ImageVector)
private val tabs = listOf(
    Tab("photos", "相片", Icons.Filled.PhotoLibrary, Icons.Outlined.PhotoLibrary),
    Tab("albums", "相簿", Icons.Filled.CollectionsBookmark, Icons.Outlined.CollectionsBookmark),
    Tab("files", "檔案", Icons.Filled.Folder, Icons.Outlined.Folder),
    Tab("backup", "備份", Icons.Filled.CloudUpload, Icons.Outlined.CloudUpload),
)

@Composable
fun Root() {
    val session by Auth.session.collectAsState()
    val snack = remember { SnackbarHostState() }
    LaunchedEffect(Unit) { Toast.flow.collect { snack.showSnackbar(it) } }
    // Android 17 blocks connections to the home network (where the NAS is) until the user allows it.
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val askLan = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) {}
    LaunchedEffect(Unit) {
        val perm = "android.permission.ACCESS_LOCAL_NETWORK"
        if (android.os.Build.VERSION.SDK_INT >= 37 && ctx.checkSelfPermission(perm) != android.content.pm.PackageManager.PERMISSION_GRANTED) askLan.launch(perm)
    }
    val bg = MaterialTheme.colorScheme.background
    val backdrop = rememberLayerBackdrop { drawRect(bg); drawContent() }
    val overlays = remember { mutableStateListOf<Overlay>() }
    val topBar = remember { BarSlot() }
    val bottomBar = remember { BarSlot() }
    CompositionLocalProvider(LocalBackdrop provides backdrop, LocalOverlays provides overlays, LocalTopBar provides topBar, LocalBottomBar provides bottomBar) {
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            // Signing in or out cross-fades between the login page and the app.
            androidx.compose.animation.Crossfade(session == null, animationSpec = Motion.enter(Motion.LONG), label = "session") { out -> Box(Modifier.fillMaxSize()) {
            if (out) {
                LoginScreen()
            } else {
                val nav = rememberNavController()
                val entry = nav.currentBackStackEntryAsState().value
                val route = entry?.destination?.route
                val navBar = remember { BarSlot.Entry(null).apply { content = { NavBar(nav) } } }
                val onTab = tabs.any { it.route == route }
                @OptIn(androidx.compose.animation.ExperimentalSharedTransitionApi::class)
                androidx.compose.animation.SharedTransitionLayout { CompositionLocalProvider(LocalShared provides this) { Box(Modifier.fillMaxSize()) {
                NavHost(nav, startDestination = if (Backup.asked) "photos" else "onboard", modifier = Modifier.fillMaxSize(),
                    enterTransition = PageMotion.enter, exitTransition = PageMotion.exit, popEnterTransition = PageMotion.popEnter, popExitTransition = PageMotion.popExit,
                    // A Back swipe would otherwise use the library's shrink-the-page preview instead of our Back motion.
                    predictivePopEnterTransition = { PageMotion.popEnter(this) }, predictivePopExitTransition = { PageMotion.popExit(this) }) {
                    composable("onboard") { BackupOnboarding(onDone = { nav.navigate("photos") { popUpTo("onboard") { inclusive = true } } }) }
                    composable("photos") { PhotosScreen(nav) }
                    composable("albums") { AlbumsScreen(nav) }
                    composable("files") { FilesScreen() }
                    composable("backup") { BackupScreen(nav) }
                    composable("backup-target") { BackupTargetScreen(nav) }
                    composable("search") { SearchScreen(nav) }
                    composable("album/{id}") { AlbumScreen(nav, it.arguments?.getString("id").orEmpty()) }
                    composable("collection/{kind}") { CollectionScreen(nav, it.arguments?.getString("kind").orEmpty()) }
                    composable("folder/{lib}?dir={dir}") { FolderScreen(nav, it.arguments?.getString("lib").orEmpty(), it.arguments?.getString("dir").orEmpty()) }
                    composable("places") { PlacesScreen(nav) }
                    composable("deleted") { DeletedScreen(nav) }
                    composable("account") { AccountScreen(nav) }
                    composable("story") { StoryScreen(nav) }
                    composable("people") { PeopleScreen(nav) }
                    composable("person/{id}") { PersonScreen(nav, it.arguments?.getString("id").orEmpty()) }
                    composable("place/{name}") { PlaceScreen(nav, it.arguments?.getString("name").orEmpty()) }
                    composable("shares") { SharesScreen(nav) }
                    composable("duplicates") { DuplicatesScreen(nav) }
                    composable("edit") { EditorScreen(nav) }
                }
                SharedBar(topBar, entry, top = true, shown = route !in topBarlessRoutes)
                SharedBar(bottomBar, entry, top = false, shown = onTab, Modifier.align(Alignment.BottomCenter), fixed = if (onTab) navBar else null)
                // The photo viewer lies over the page it was opened from, which stays as it was underneath.
                // It steps aside while the editor (a page) is open and comes back after.
                androidx.compose.animation.AnimatedVisibility(Viewer.open && route != "edit", enter = fadeIn(Motion.enter(Motion.LONG)), exit = fadeOut(Motion.enter(Motion.LONG))) {
                    CompositionLocalProvider(LocalPage provides this) { ViewerScreen(nav) }
                }
                } } }
            }
            } }
            SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).padding(bottom = contentBottom(NavBarHeight), start = 12.dp, end = 12.dp))
            overlays.forEach { o -> key(o) {
                androidx.compose.animation.AnimatedVisibility(o.shown, enter = Motion.fadeEnter, exit = Motion.fadeExit) { o.content(this) }
                if (o.shown.isIdle && !o.shown.currentState) LaunchedEffect(Unit) { overlays -= o }
            } }
        }
    }
}



/** Tab buttons inside the shared bottom bar. */
@Composable
private fun NavBar(nav: NavHostController) {
    val route = nav.currentBackStackEntryAsState().value?.destination?.route
    // Keep the last tab lit while the bar changes to another page's actions, so its highlight does not jump.
    var shown by remember { mutableStateOf(route) }
    if (tabs.any { it.route == route }) shown = route
    NavigationBar(containerColor = androidx.compose.ui.graphics.Color.Transparent, tonalElevation = 0.dp) {
        tabs.forEach { t ->
            val on = t.route == shown
            NavigationBarItem(
                selected = on,
                onClick = { if (!on) nav.navigate(t.route) { popUpTo("photos") { saveState = true }; launchSingleTop = true; restoreState = true } },
                icon = { Icon(if (on) t.on else t.off, null) },
                label = { Text(t.label) },
            )
        }
    }
}
