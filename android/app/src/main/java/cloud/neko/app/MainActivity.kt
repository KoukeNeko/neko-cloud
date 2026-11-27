package cloud.neko.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.CollectionsBookmark
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.outlined.CloudUpload
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.MusicNote
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge() // draw under the status and gesture bars; bars that float over content are glass
        takePairLink(intent)
        setContent { NekoTheme { Root() } }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        takePairLink(intent)
    }

    // The system camera opens nekocloud://pair links here; only meaningful while signed out.
    private fun takePairLink(i: android.content.Intent?) {
        val uri = i?.data?.toString() ?: return
        if (uri.startsWith("nekocloud://pair?") && Auth.session.value == null) PairIntent.uri.value = uri
    }
}

private data class Tab(val route: String, val label: String, val on: ImageVector, val off: ImageVector)
private val tabs = listOf(
    Tab("photos", "相片", Icons.Filled.PhotoLibrary, Icons.Outlined.PhotoLibrary),
    Tab("albums", "相簿", Icons.Filled.CollectionsBookmark, Icons.Outlined.CollectionsBookmark),
    Tab("music", "音樂", Icons.Filled.MusicNote, Icons.Outlined.MusicNote),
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
    val askLan = androidx.activity.compose.rememberLauncherForActivityResult(androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) { PairIntent.lanAnswered.value = true }
    LaunchedEffect(Unit) {
        val perm = "android.permission.ACCESS_LOCAL_NETWORK"
        if (android.os.Build.VERSION.SDK_INT >= 37 && ctx.checkSelfPermission(perm) != android.content.pm.PackageManager.PERMISSION_GRANTED) askLan.launch(perm)
        else PairIntent.lanAnswered.value = true
    }
    val bg = MaterialTheme.colorScheme.background
    val backdrop = rememberLayerBackdrop { drawRect(bg); drawContent() }
    val overlays = remember { mutableStateListOf<Overlay>() }
    CompositionLocalProvider(LocalBackdrop provides backdrop, LocalOverlays provides overlays) {
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            // Signing in or out cross-fades between the login page and the app.
            androidx.compose.animation.Crossfade(session == null, animationSpec = Motion.enter(Motion.LONG), label = "session") { out -> Box(Modifier.fillMaxSize()) {
            if (out) {
                LoginScreen()
            } else {
                val nav = rememberNavController()
                val entry = nav.currentBackStackEntryAsState().value
                val route = entry?.destination?.route
                val onTab = tabs.any { it.route == route }
                @OptIn(androidx.compose.animation.ExperimentalSharedTransitionApi::class)
                androidx.compose.animation.SharedTransitionLayout { CompositionLocalProvider(LocalShared provides this) { Box(Modifier.fillMaxSize()) {
                // The shared bars refract the whole page area, mid-transition included; each page's own glass refracts only that page.
                NavHost(nav, startDestination = if (Backup.asked) "photos" else "onboard", modifier = Modifier.fillMaxSize().layerBackdrop(backdrop),
                    enterTransition = PageMotion.enter, exitTransition = PageMotion.exit, popEnterTransition = PageMotion.popEnter, popExitTransition = PageMotion.popExit,
                    // A Back swipe would otherwise use the library's shrink-the-page preview instead of our Back motion.
                    predictivePopEnterTransition = { PageMotion.popEnter(this) }, predictivePopExitTransition = { PageMotion.popExit(this) }) {
                    page("onboard") { BackupOnboarding(onDone = { nav.navigate("photos") { popUpTo("onboard") { inclusive = true } } }) }
                    page("photos") { PhotosScreen(nav) }
                    page("albums") { AlbumsScreen(nav) }
                    page("music") { MusicScreen(nav) }
                    page("music-album/{id}") { MusicAlbumScreen(nav, it.arguments?.getString("id").orEmpty()) }
                    page("music-folders") { MusicFoldersScreen(nav) }
                    page("files") { FilesScreen(nav) }
                    page("drive?lib={lib}&dir={dir}") { DriveScreen(nav, it.arguments?.getString("lib").orEmpty(), it.arguments?.getString("dir").orEmpty()) }
                    page("backup") { BackupScreen(nav) }
                    page("backup-target") { BackupTargetScreen(nav) }
                    page("search") { SearchScreen(nav) }
                    page("album/{id}") { AlbumScreen(nav, it.arguments?.getString("id").orEmpty()) }
                    page("collection/{kind}") { CollectionScreen(nav, it.arguments?.getString("kind").orEmpty()) }
                    page("folder/{lib}?dir={dir}") { FolderScreen(nav, it.arguments?.getString("lib").orEmpty(), it.arguments?.getString("dir").orEmpty()) }
                    page("places") { PlacesScreen(nav) }
                    page("deleted") { DeletedScreen(nav) }
                    page("account") { AccountScreen(nav) }
                    page("story") { StoryScreen(nav) }
                    page("people") { PeopleScreen(nav) }
                    page("person/{id}") { PersonScreen(nav, it.arguments?.getString("id").orEmpty()) }
                    page("place/{name}") { PlaceScreen(nav, it.arguments?.getString("name").orEmpty()) }
                    page("shares") { SharesScreen(nav) }
                    page("duplicates") { DuplicatesScreen(nav) }
                    page("edit") { EditorScreen(nav) }
                }
                val onMusicRoute = route == "music" || route == "music-album/{id}" || route == "music-folders"
                androidx.compose.animation.AnimatedVisibility(
                    onMusicRoute && !MusicStore.nowPlayingOpen && !Viewer.open,
                    enter = fadeIn(Motion.enter()),
                    exit = fadeOut(Motion.exit()),
                    modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = if (onTab) navBarBottom() + NavBarHeight + 8.dp else navBarBottom() + 12.dp),
                ) {
                    FloatingMiniPlayer()
                }
                TabBar(onTab, Modifier.align(Alignment.BottomCenter)) { NavBar(nav) }
                // The photo viewer lies over the page it was opened from, which stays as it was underneath.
                // It steps aside while the editor (a page) is open and comes back after.
                androidx.compose.animation.AnimatedVisibility(Viewer.open && route != "edit", enter = fadeIn(Motion.enter(Motion.LONG)), exit = fadeOut(Motion.enter(Motion.LONG))) {
                    val own = rememberLayerBackdrop { drawRect(androidx.compose.ui.graphics.Color.Black); drawContent() }
                    CompositionLocalProvider(LocalPage provides this, LocalBackdrop provides own) { ViewerScreen(nav) }
                }
                androidx.compose.animation.AnimatedVisibility(
                    MusicStore.nowPlayingOpen,
                    enter = slideInVertically(Motion.enter(Motion.LONG)) { it } + fadeIn(Motion.enter(Motion.LONG)),
                    exit = slideOutVertically(Motion.exit()) { it } + fadeOut(Motion.exit()),
                ) {
                    NowPlayingOverlay()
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



/** A destination with its own glass backdrop, so its glass never waits for, or shows, another page. */
private fun androidx.navigation.NavGraphBuilder.page(route: String, content: @Composable (androidx.navigation.NavBackStackEntry) -> Unit) = composable(route) { e ->
    val bg = MaterialTheme.colorScheme.background
    val own = rememberLayerBackdrop { drawRect(bg); drawContent() }
    // Opaque, so a page sliding in covers the one it replaces instead of showing it through.
    CompositionLocalProvider(LocalBackdrop provides own) { Box(Modifier.fillMaxSize().background(bg)) { content(e) } }
}

/**
 * Bare tab buttons on the tab bar's fade: the open one gets a filled accent icon and a dot under its name.
 * Tap a tab, or slide a finger along the bar: a lens follows the finger from tab to tab with a tick on each,
 * and letting go opens the tab under it.
 */
@Composable
private fun NavBar(nav: NavHostController) {
    val route = nav.currentBackStackEntryAsState().value?.destination?.route
    // Keep the last tab lit while the bar leaves with a page that has none, so its highlight does not jump.
    var shown by remember { mutableStateOf(route) }
    if (tabs.any { it.route == route }) shown = route
    var hover by remember { mutableStateOf<Int?>(null) } // the tab under a sliding finger
    val lit = hover ?: tabs.indexOfFirst { it.route == shown }.coerceAtLeast(0)
    val haptic = androidx.compose.ui.platform.LocalHapticFeedback.current
    fun go(i: Int) { if (tabs[i].route != shown) nav.navigate(tabs[i].route) { popUpTo("photos") { saveState = true }; launchSingleTop = true; restoreState = true } }
    val cs = MaterialTheme.colorScheme
    val x by androidx.compose.animation.core.animateFloatAsState(lit.toFloat(), androidx.compose.animation.core.spring(0.75f, 600f), label = "lens x")
    val lens by androidx.compose.animation.core.animateFloatAsState(if (hover != null) 1f else 0f, Motion.enter(), label = "lens")
    BoxWithConstraints(Modifier.fillMaxWidth().windowInsetsPadding(WindowInsets.navigationBars).height(NavBarHeight)
        .pointerInput(Unit) {
            fun at(px: Float) = (px / (size.width / tabs.size)).toInt().coerceIn(0, tabs.lastIndex)
            detectHorizontalDragGestures(
                onDragStart = { hover = at(it.x); haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.GestureThresholdActivate) },
                onDragEnd = { hover?.let { haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.Confirm); go(it) }; hover = null },
                onDragCancel = { hover = null },
            ) { change, _ ->
                change.consume()
                val i = at(change.position.x)
                if (i != hover) { hover = i; haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.SegmentTick) }
            }
        }) {
        val w = maxWidth / tabs.size
        // The lens: shown only while sliding, it glides to the tab under the finger.
        Box(Modifier.offset { androidx.compose.ui.unit.IntOffset((x * w.toPx()).toInt(), 0) }.width(w).fillMaxHeight().padding(horizontal = 8.dp, vertical = 6.dp)
            .graphicsLayer { alpha = lens; scaleX = .8f + .2f * lens; scaleY = .8f + .2f * lens }
            .background(cs.onBackground.copy(alpha = .10f), androidx.compose.foundation.shape.RoundedCornerShape(22.dp)))
        Row(Modifier.fillMaxSize()) {
            tabs.forEachIndexed { i, t ->
                val on = i == lit
                val dot by androidx.compose.animation.core.animateFloatAsState(if (on) 1f else 0f, Motion.enter(), label = "dot")
                val lift by androidx.compose.animation.core.animateFloatAsState(if (hover == i) 1.18f else 1f, androidx.compose.animation.core.spring(0.5f, 700f), label = "lift")
                Column(Modifier.weight(1f).fillMaxHeight().selectable(on, interactionSource = null, indication = null, role = androidx.compose.ui.semantics.Role.Tab) { go(i) },
                    verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(if (on) t.on else t.off, null, tint = if (on) cs.primary else cs.onSurfaceVariant, modifier = Modifier.graphicsLayer { scaleX = lift; scaleY = lift })
                    Text(t.label, style = MaterialTheme.typography.labelMedium, color = if (on) cs.onBackground else cs.onSurfaceVariant,
                        fontWeight = if (on) androidx.compose.ui.text.font.FontWeight.Medium else null, modifier = Modifier.padding(top = 4.dp))
                    Box(Modifier.padding(top = 3.dp).size(4.dp).graphicsLayer { alpha = dot; scaleX = dot; scaleY = dot }.background(cs.primary, androidx.compose.foundation.shape.CircleShape))
                }
            }
        }
    }
}
