package cloud.neko.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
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
    val bg = MaterialTheme.colorScheme.background
    val backdrop = rememberLayerBackdrop { drawRect(bg); drawContent() }
    val overlays = remember { mutableStateListOf<Overlay>() }
    val bar = remember { TopBarSlot() }
    CompositionLocalProvider(LocalBackdrop provides backdrop, LocalOverlays provides overlays, LocalTopBar provides bar) {
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            if (session == null) {
                LoginScreen()
            } else {
                val nav = rememberNavController()
                val route = nav.currentBackStackEntryAsState().value?.destination?.route
                NavHost(nav, startDestination = if (Backup.asked) "photos" else "onboard", modifier = Modifier.fillMaxSize(),
                    enterTransition = PageMotion.enter, exitTransition = PageMotion.exit, popEnterTransition = PageMotion.popEnter, popExitTransition = PageMotion.popExit) {
                    composable("onboard") { BackupOnboarding(onDone = { nav.navigate("photos") { popUpTo("onboard") { inclusive = true } } }) }
                    composable("photos") { PhotosScreen(nav) }
                    composable("albums") { AlbumsScreen(nav) }
                    composable("files") { FilesScreen() }
                    composable("backup") { BackupScreen(nav) }
                    composable("backup-target") { BackupTargetScreen(nav) }
                    composable("search") { SearchScreen(nav) }
                    composable("viewer") { ViewerScreen(nav) }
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
                SharedTopBar(bar, nav.currentBackStackEntryAsState().value)
                Appear(tabs.any { it.route == route }, Modifier.align(Alignment.BottomCenter), Motion.bottomEnter, Motion.bottomExit) { NavBar(nav, route) }
            }
            SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).padding(bottom = contentBottom(NavBarHeight), start = 12.dp, end = 12.dp))
            overlays.forEach { o -> key(o) {
                androidx.compose.animation.AnimatedVisibility(o.shown, enter = Motion.fadeEnter, exit = Motion.fadeExit) { o.content(this) }
                if (o.shown.isIdle && !o.shown.currentState) LaunchedEffect(Unit) { overlays -= o }
            } }
        }
    }
}

@Composable
private fun NavBar(nav: NavHostController, route: String?) {
    // Keep the last tab lit while the bar slides away, so its highlight does not jump.
    var shown by remember { mutableStateOf(route) }
    if (tabs.any { it.route == route }) shown = route
    NavigationBar(Modifier.glass(), containerColor = androidx.compose.ui.graphics.Color.Transparent, tonalElevation = 0.dp) {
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
