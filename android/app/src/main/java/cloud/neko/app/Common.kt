package cloud.neko.app

import androidx.compose.material.icons.outlined.Place
import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.togetherWith
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.clickable
import androidx.compose.material.icons.filled.Close
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.outlined.RadioButtonUnchecked
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import com.kyant.backdrop.backdrops.layerBackdrop
import kotlinx.coroutines.flow.MutableSharedFlow
import java.time.LocalDate

/** Height of the floating bottom navigation bar, not counting the gesture inset. */
val NavBarHeight = 80.dp

/** Height of GlassTopBar's title row (or a home screen's search row), below the status bar. */
val TopBarHeight = 64.dp
/** Bar content sits this far from the screen sides, measured to what you see (an icon glyph, a field edge), not to touch targets. */
val BarInset = 16.dp
/** Row padding at a bar end that holds a 48dp icon button: its 24dp glyph leaves 12dp, so the glyph lands on [BarInset]. */
val BarEdge = BarInset - 12.dp

/** Where scrolling content starts under GlassTopBar, one gap below it; [below] is the bar's extra rows (chips, crumbs). */
@Composable
fun contentTop(below: Dp = 0.dp) = statusBarTop() + TopBarHeight + below + 12.dp

/** Room a floating action row (FAB, selection bar, bottom button) takes over the end of a list. */
val FloatingBarHeight = 72.dp

/**
 * Bottom offset for anything that must clear the gesture bar and [above] (NavBarHeight, FloatingBarHeight…)
 * by one gap: the end of scrolling content, and floating elements (FAB, snackbar, buttons, map controls).
 */
@Composable
fun contentBottom(above: Dp = 0.dp) = navBarBottom() + above + 16.dp

/** Bottom padding inside a bar pinned to the screen bottom (selection bar, viewer actions, sheets). */
@Composable
fun barBottom() = navBarBottom() + 12.dp

/** Something Root draws above everything in the activity window; it stays through its exit animation. */
class Overlay(val content: @Composable AnimatedVisibilityScope.() -> Unit) {
    val shown = MutableTransitionState(false).apply { targetState = true }
}

/** Alerts on screen, drawn by Root. */
val LocalOverlays = staticCompositionLocalOf<MutableList<Overlay>> { error("LocalOverlays not provided") }

/**
 * Material's AlertDialog layout on liquid glass. It is drawn in the activity window, not a Dialog
 * window: glass in another window cannot see the screen, so it would just show it through, unblurred.
 */
@Composable
fun GlassAlert(
    onDismissRequest: () -> Unit,
    confirmButton: @Composable () -> Unit,
    dismissButton: (@Composable () -> Unit)? = null,
    icon: (@Composable () -> Unit)? = null,
    title: (@Composable () -> Unit)? = null,
    text: (@Composable () -> Unit)? = null,
) {
    val body by rememberUpdatedState<@Composable AnimatedVisibilityScope.() -> Unit> {
        // Once dismissed it only plays its exit: no more back presses, taps or button clicks.
        val live = transition.targetState == EnterExitState.Visible
        androidx.activity.compose.BackHandler(enabled = live, onBack = onDismissRequest)
        Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.32f))
            .then(if (live) Modifier.clickableNoRipple(onDismissRequest)
                else Modifier.pointerInput(Unit) { awaitEachGesture { awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() } } })
            .imePadding().padding(24.dp),
            contentAlignment = Alignment.Center) {
            Column(Modifier.animateEnterExit(Motion.popEnter, Motion.popExit).widthIn(280.dp, 560.dp).glass(strong = true, shape = AlertDialogDefaults.shape)
                .pointerInput(Unit) { awaitEachGesture { awaitPointerEvent().changes.forEach { it.consume() } } } // taps on the card don't dismiss
                .padding(24.dp)) {
                icon?.let { CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.secondary) {
                    Box(Modifier.align(Alignment.CenterHorizontally).padding(bottom = 16.dp)) { it() } } }
                title?.let { ProvideTextStyle(MaterialTheme.typography.headlineSmall) {
                    Box(Modifier.padding(bottom = 16.dp).align(if (icon == null) Alignment.Start else Alignment.CenterHorizontally)) { it() } } }
                text?.let { CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.onSurfaceVariant) {
                    ProvideTextStyle(MaterialTheme.typography.bodyMedium) { Box(Modifier.weight(1f, fill = false).padding(bottom = 24.dp)) { it() } } } }
                Row(Modifier.align(Alignment.End), horizontalArrangement = Arrangement.spacedBy(8.dp)) { dismissButton?.invoke(); confirmButton() }
            }
        }
    }
    val overlays = LocalOverlays.current
    DisposableEffect(overlays) {
        val entry = Overlay { body() }
        overlays += entry
        onDispose { entry.shown.targetState = false }
    }
}

/** Material's bottom sheet on liquid glass, running under the gesture bar to the screen edge. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GlassSheet(onDismissRequest: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismissRequest, containerColor = Color.Transparent, dragHandle = null, contentWindowInsets = { WindowInsets(0) }) {
        Column(Modifier.glass(strong = true, shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)).padding(bottom = barBottom())) {
            BottomSheetDefaults.DragHandle(Modifier.align(Alignment.CenterHorizontally))
            content()
        }
    }
}

/** One-line messages shown in the shared snackbar. */
object Toast {
    val flow = MutableSharedFlow<String>(extraBufferCapacity = 8)
    fun show(msg: String) { flow.tryEmit(msg) }
}

/** Runs a suspending action and reports its error in the snackbar. */
suspend fun attempt(block: suspend () -> Unit) {
    try { block() } catch (e: Exception) { Toast.show(e.message ?: "發生錯誤") }
}

@Composable fun statusBarTop(): Dp = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
@Composable fun navBarBottom(): Dp = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

/**
 * A bar Root draws once (the app bar on top, the nav bar or viewer actions at the bottom). Pages fill it
 * instead of drawing their own, so the glass stays put while pages change and only the contents swap.
 */
class BarSlot {
    class Entry(val owner: Any?) {
        var content by mutableStateOf<@Composable ColumnScope.() -> Unit>({})
        var photo by mutableStateOf(false)
        var hidden by mutableStateOf(false)
    }
    val entries = mutableStateListOf<Entry>()
}
val LocalTopBar = staticCompositionLocalOf<BarSlot> { error("LocalTopBar not provided") }
val LocalBottomBar = staticCompositionLocalOf<BarSlot> { error("LocalBottomBar not provided") }

/** Puts [content] in a shared bar while this page is current. [photo] tints it dark; [hidden] slides it away. */
@Composable
fun BarContent(slot: BarSlot, photo: Boolean = false, hidden: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    val owner = androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner.current // the page's back stack entry
    val entry = remember { BarSlot.Entry(owner) }
    SideEffect { entry.content = content; entry.photo = photo; entry.hidden = hidden }
    DisposableEffect(slot) { slot.entries += entry; onDispose { slot.entries -= entry } }
}

/**
 * Fills the shared glass app bar: one [TopBarHeight] row, the same on every page, so it never resizes
 * between pages. [bar] replaces the title row (a search field). Extra rows (chips, crumbs) in [below] belong
 * to the page: a glass strip under the bar, drawn here, that slides in and out with the page.
 */
@Composable
fun GlassTopBar(
    title: String? = null,
    navIcon: ImageVector? = null,
    onNav: () -> Unit = {},
    actions: @Composable RowScope.() -> Unit = {},
    bar: (@Composable RowScope.() -> Unit)? = null,
    below: (@Composable ColumnScope.() -> Unit)? = null,
) {
    BarContent(LocalTopBar.current) { TopBarContent(title, navIcon, onNav, actions, bar) }
    // Runs up behind the shared bar to the screen top, so the fade under the bar ends below these rows instead.
    if (below != null) Column(Modifier.fillMaxWidth().background(barScrim()).padding(top = statusBarTop() + TopBarHeight, bottom = BarFade), content = below)
}

/** How far the fade under the app bar runs past its row, so titles never sit on bare photo. */
private val BarFade = 24.dp

/** The app bar's backing: the fade of the page colour from the screen top, with room for the status bar. */
@Composable
fun Modifier.appBarBacking(): Modifier = background(barScrim()).padding(top = statusBarTop(), bottom = BarFade)

/** The app bar's one row; [nav] when it starts with a back or close button. */
@Composable
fun BarRow(nav: Boolean, content: @Composable RowScope.() -> Unit) =
    Row(Modifier.height(TopBarHeight).fillMaxWidth().padding(start = if (nav) 8.dp else BarInset, end = 8.dp), verticalAlignment = Alignment.CenterVertically, content = content)

/** The app bar has no panel: content scrolls up under a fade of the page colour. */
@Composable
private fun barScrim(): androidx.compose.ui.graphics.Brush {
    val bg = MaterialTheme.colorScheme.background
    // Dense only behind the status bar, then easing off through the title row, like iOS.
    return androidx.compose.ui.graphics.Brush.verticalGradient(0f to bg.copy(alpha = .92f), 0.28f to bg.copy(alpha = .78f), 0.55f to bg.copy(alpha = .45f), 0.8f to bg.copy(alpha = .15f), 1f to Color.Transparent)
}

/** The app bar's title: large on a tab's top page, smaller beside a back or close button. */
@Composable
fun BarTitle(text: String, modifier: Modifier = Modifier, small: Boolean = false) =
    Text(text, fontSize = if (small) 22.sp else 28.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)

/** A round glass button in the app bar. */
@Composable
fun BarButton(icon: ImageVector, label: String, tint: Color = androidx.compose.material3.LocalContentColor.current, onClick: () -> Unit) =
    Box(Modifier.padding(4.dp).size(40.dp).glass(shape = CircleShape).clip(CircleShape)
        .background(MaterialTheme.colorScheme.onBackground.copy(alpha = .08f)).clickable(onClick = onClick), contentAlignment = Alignment.Center) { // a faint fill: over the bar's solid fade, glass alone would not show
        Icon(icon, label, tint = tint)
    }

/** Pages that draw their own top controls instead of the shared app bar. */
val topBarlessRoutes = setOf("onboard", "story", "edit", "album/{id}", "places")

/**
 * Root's shared bar. [shown] says whether the current page has one; [fixed] is content Root owns (the nav bar).
 * Contents cross-fade between pages and it resizes smoothly. When a page without the bar comes in, the bar
 * drifts away with the page beneath; when a page hides it (viewer chrome), it slides off its edge.
 */
@Composable
fun SharedBar(slot: BarSlot, owner: androidx.navigation.NavBackStackEntry?, top: Boolean, shown: Boolean, modifier: Modifier = Modifier, fixed: BarSlot.Entry? = null) {
    val current = fixed ?: slot.entries.lastOrNull { it.owner == owner }
    var last by remember { mutableStateOf(current) }
    if (current != null) last = current
    val hidden = shown && current?.hidden == true
    val routeHid = remember { booleanArrayOf(false) } // whether the bar last left because of a page change
    val drift = Motion.enter<androidx.compose.ui.unit.IntOffset>(Motion.LONG)
    val enter = if (routeHid[0]) fadeIn(Motion.enter(Motion.LONG)) + slideInHorizontally(drift) { -it / 4 } else if (top) Motion.topEnter else Motion.bottomEnter
    val exit = if (!shown) fadeOut(Motion.exit()) + slideOutHorizontally(drift) { -it / 4 } else if (top) Motion.topExit else Motion.bottomExit
    if (!shown) routeHid[0] = true else if (!hidden) SideEffect { routeHid[0] = false }
    Appear(shown && !hidden && last != null, modifier, enter, exit) {
        Column(Modifier.fillMaxWidth().then(if (top) Modifier.appBarBacking() else Modifier.glass(photo = last?.photo == true))) {
            // The app bar is one fixed row; the bottom bar may differ (nav bar vs viewer actions) and resizes smoothly.
            androidx.compose.animation.AnimatedContent(last, if (top) Modifier.height(TopBarHeight) else Modifier, transitionSpec = {
                (Motion.fadeEnter togetherWith Motion.fadeExit).using(androidx.compose.animation.SizeTransform(clip = false) { _, _ -> Motion.enter() })
            }, label = "bar") { e -> Column(Modifier.fillMaxWidth()) { e?.content?.invoke(this) } }
        }
    }
}
@Composable
private fun TopBarContent(title: String?, navIcon: ImageVector?, onNav: () -> Unit, actions: @Composable RowScope.() -> Unit, bar: (@Composable RowScope.() -> Unit)?) {
    Column(Modifier.fillMaxWidth()) {
        if (bar != null) Row(Modifier.height(TopBarHeight).fillMaxWidth().padding(start = BarInset, end = BarEdge), verticalAlignment = Alignment.CenterVertically, content = bar)
        else if (title != null || navIcon != null) {
            BarRow(nav = navIcon != null) {
                if (navIcon != null) BarButton(navIcon, if (navIcon == Icons.Filled.Close) "關閉" else "返回", onClick = onNav)
                if (title != null) BarTitle(title, Modifier.weight(1f).padding(start = if (navIcon != null) 8.dp else 0.dp), small = navIcon != null)
                Row(verticalAlignment = Alignment.CenterVertically, content = actions)
            }
        }
    }
}

/** The signed-in user's avatar at the end of an app bar, padded so the circle lands on [BarInset] like an icon glyph. */
@Composable
fun BarAvatar(progress: Float? = null, onClick: (() -> Unit)? = null) =
    Box(Modifier.padding(horizontal = 7.dp)) { Avatar(Auth.session.value?.username.orEmpty(), progress = progress, onClick = onClick) } // 4dp row + 7 + 5dp ring room = 16

@Composable
fun Avatar(name: String, size: Dp = 32.dp, progress: Float? = null, onClick: (() -> Unit)? = null) {
    val ring = MaterialTheme.colorScheme.primary
    val track = MaterialTheme.colorScheme.outlineVariant
    Box(Modifier.size(size + 10.dp).then(if (onClick != null) Modifier.clip(CircleShape).combinedClickable(onClick = onClick) else Modifier), contentAlignment = Alignment.Center) {
        val eased = smooth(progress ?: 1f)
        Appear(progress != null) { CircularProgressIndicator(progress = { eased }, modifier = Modifier.size(size + 8.dp), strokeWidth = 2.5.dp, color = ring, trackColor = track) }
        Box(Modifier.size(size).clip(CircleShape).background(Color(0xFF3D6B86)), contentAlignment = Alignment.Center) {
            Text(name.take(1).uppercase(), color = Color.White, fontWeight = FontWeight.Medium, fontSize = (size.value * 0.44f).sp)
        }
    }
}

@Composable
fun Thumb(a: Asset, modifier: Modifier = Modifier, dim: Boolean = false) {
    Box(modifier.background(MaterialTheme.colorScheme.surfaceContainerHigh)) {
        // A still copy stays in the cell while the shared one flies to or from the viewer, so the cell never shows as an empty box.
        AsyncImage(model = Api.thumbUrl(a.id), contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize(), alpha = if (dim) 0.3f else 1f)
        // While the viewer is up only the thumb it opened from stays linked: a thumb scrolled into view underneath would
        // overwrite where the flight back starts, so it joins only on close and then flies from the viewer.
        val linked = !Viewer.open || a.id == Viewer.from
        AsyncImage(model = Api.thumbUrl(a.id), contentDescription = a.name, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize().then(if (linked) Modifier.sharedPhoto(a.id, visible = !Viewer.open) else Modifier), alpha = if (dim) 0.3f else 1f)
        if (a.isVideo) Row(Modifier.align(Alignment.TopEnd).padding(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.PlayArrow, null, tint = Color.White, modifier = Modifier.size(14.dp))
            Text(fmtDuration(a.durationMs), color = Color.White, style = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.Medium, shadow = Shadow(Color(0xAA000000), blurRadius = 4f)))
        }
    }
}

/** How the timeline groups photos under headers. */
const val GROUP_YEAR = 0
const val GROUP_MONTH = 1
const val GROUP_DAY = 2

/** A grid item: a group header, a photo, or a day's lead block (one big photo with smaller ones beside it). */
sealed interface Cell {
    data class Header(val day: LocalDate?, val place: String, val ids: List<String>, val group: Int = GROUP_DAY) : Cell
    data class Photo(val a: Asset, val index: Int) : Cell
    data class Lead(val photos: List<Photo>) : Cell
}

/** [lead] > 0 puts each group's first [lead] photos in one [Cell.Lead] (groups smaller than that stay plain). */
fun cells(assets: List<Asset>, byDay: Boolean, lead: Int = 0, group: Int = GROUP_DAY): List<Cell> {
    if (!byDay) return assets.mapIndexed { i, a -> Cell.Photo(a, i) }
    fun key(a: Asset) = a.day?.let { when (group) { GROUP_YEAR -> it.withDayOfYear(1); GROUP_MONTH -> it.withDayOfMonth(1); else -> it } }
    val out = ArrayList<Cell>(assets.size + 64)
    var i = 0
    while (i < assets.size) {
        val d = key(assets[i])
        var j = i
        while (j < assets.size && key(assets[j]) == d) j++
        val run = assets.subList(i, j)
        // Name the group after the town most photos were taken in, else the folder most of them sit in.
        val place = (run.mapNotNull { it.place }.ifEmpty { null } ?: run.map { it.folder.substringAfterLast('/') })
            .groupingBy { it }.eachCount().maxByOrNull { it.value }?.key.orEmpty()
        out += Cell.Header(d, place, run.map { it.id }, group)
        val photos = run.mapIndexed { k, a -> Cell.Photo(a, i + k) }
        if (lead > 0 && photos.size >= lead) { out += Cell.Lead(photos.take(lead)); out += photos.drop(lead) } else out += photos
        i = j
    }
    return out
}

/**
 * The photo grid used by the timeline, search, albums and folders. Long-press starts selection;
 * while selecting, a tap toggles. [top] and [bottom] are the heights of the floating bars.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun PhotoGrid(
    assets: List<Asset>,
    selected: Set<String>,
    onSelect: (Set<String>) -> Unit,
    onOpen: (Int) -> Unit,
    top: Dp,
    bottom: Dp,
    modifier: Modifier = Modifier,
    columns: Int = 4,
    byDay: Boolean = true,
    state: LazyGridState = rememberLazyGridState(),
    dimmed: (Asset) -> Boolean = { false },
    onNearEnd: () -> Unit = {},
    onPinch: ((Int) -> Unit)? = null, // +1 = pinch in (more columns), -1 = spread (fewer)
    header: (@Composable () -> Unit)? = null,
    lead: Int = 0, // see cells()
    group: Int = GROUP_DAY,
    bigHeaders: Boolean = false, // the timeline's large-number date headers
) {
    val list = remember(assets, byDay, lead, group) { cells(assets, byDay, lead, group) }
    val selecting = selected.isNotEmpty()
    // Back clears the selection first instead of leaving the page.
    androidx.activity.compose.BackHandler(selecting) { onSelect(emptySet()) }
    LaunchedEffect(state, list.size) {
        snapshotFlow { state.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }.collect { if (it > list.size - 60) onNearEnd() }
    }
    // While the viewer lies on top, keep its photo on screen underneath, so closing it always flies back to the thumb.
    LaunchedEffect(state, list) {
        snapshotFlow { if (Viewer.open) Viewer.list.getOrNull(Viewer.start)?.id else null }.collect { id ->
            val i = list.indexOfFirst { c -> (c is Cell.Photo && c.a.id == id) || (c is Cell.Lead && c.photos.any { it.a.id == id }) }
            if (id == null || i < 0) return@collect
            val at = i + if (header != null) 1 else 0
            val info = state.layoutInfo
            val item = info.visibleItemsInfo.firstOrNull { it.index == at }
            val room = info.viewportSize.height - info.beforeContentPadding - info.afterContentPadding // between the bars
            if (item == null || item.offset.y < 0 || item.offset.y + item.size.height > room) state.scrollToItem(at)
        }
    }
    val pinch = if (onPinch == null) Modifier else Modifier.pointerInput(Unit) {
        // Two fingers change the grid density, like Google Photos. Watch on the Initial pass so the grid doesn't scroll meanwhile.
        awaitEachGesture {
            var acc = 1f
            do {
                val ev = awaitPointerEvent(PointerEventPass.Initial)
                if (ev.changes.count { it.pressed } >= 2) {
                    acc *= ev.calculateZoom()
                    if (acc > 1.3f) { onPinch(-1); acc = 1f } else if (acc < 0.77f) { onPinch(1); acc = 1f }
                    ev.changes.forEach { it.consume() }
                }
            } while (ev.changes.any { it.pressed })
        }
    }
    LazyVerticalGrid(
        GridCells.Fixed(columns), state = state,
        modifier = modifier.fillMaxSize().then(pinch).pageBackdrop(),
        contentPadding = PaddingValues(top = top, bottom = bottom),
        horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        if (header != null) item(span = { GridItemSpan(maxLineSpan) }) { header() }
        items(list, key = { c -> when (c) { is Cell.Header -> "h${c.group}" + c.day + c.ids.first(); is Cell.Photo -> c.a.id; is Cell.Lead -> "l" + c.photos.first().a.id } },
            span = { c -> GridItemSpan(if (c is Cell.Photo) 1 else maxLineSpan) }) { c ->
            when (c) {
                is Cell.Header -> Row(Modifier.animateItem().fillMaxWidth().padding(start = 16.dp, end = 12.dp, top = if (bigHeaders) 20.dp else 16.dp, bottom = if (bigHeaders) 10.dp else 6.dp),
                    verticalAlignment = if (bigHeaders) Alignment.Bottom else Alignment.CenterVertically) {
                    if (bigHeaders) BigHeader(c, Modifier.weight(1f))
                    else {
                        Text(dayLabel(c.day), style = MaterialTheme.typography.titleSmall)
                        Spacer(Modifier.width(8.dp))
                        Text(listOfNotNull(c.day?.let { if (it >= LocalDate.now().minusDays(1)) "${it.monthValue}月${it.dayOfMonth}日 ${weekday(it)}" else weekday(it) }, c.place.ifEmpty { null }).joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.outline, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    }
                    if (selecting) {
                        val all = c.ids.all { it in selected }
                        IconButton(onClick = { onSelect(if (all) selected - c.ids.toSet() else selected + c.ids) }, modifier = Modifier.size(32.dp)) {
                            Icon(if (all) Icons.Filled.CheckCircle else Icons.Outlined.RadioButtonUnchecked, "選取這一天", tint = if (all) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline)
                        }
                    }
                }
                is Cell.Photo -> GridPhoto(c, selected, onSelect, onOpen, dimmed, Modifier.animateItem().aspectRatio(1f))
                // One photo across two columns and two rows, the rest of the block filling the columns beside it.
                is Cell.Lead -> Row(Modifier.animateItem().fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                    GridPhoto(c.photos[0], selected, onSelect, onOpen, dimmed, Modifier.weight(2f).aspectRatio(1f))
                    val side = columns - 2
                    Column(Modifier.weight(side.toFloat()), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        c.photos.drop(1).chunked(side).forEach { row -> Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                            row.forEach { GridPhoto(it, selected, onSelect, onOpen, dimmed, Modifier.weight(1f).aspectRatio(1f)) }
                        } }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun GridPhoto(c: Cell.Photo, selected: Set<String>, onSelect: (Set<String>) -> Unit, onOpen: (Int) -> Unit, dimmed: (Asset) -> Boolean, modifier: Modifier) {
    val selecting = selected.isNotEmpty()
    val picked = c.a.id in selected
    val anim by androidx.compose.animation.core.animateFloatAsState(if (picked) 0.86f else 1f, label = "pick")
    Box(modifier.combinedClickable(
        onClick = { if (selecting) onSelect(if (picked) selected - c.a.id else selected + c.a.id) else onOpen(c.index) },
        onLongClick = { onSelect(selected + c.a.id) },
    )) {
        Thumb(c.a, Modifier.fillMaxSize().scale(anim).clip(RoundedCornerShape(if (picked) 12.dp else 0.dp)), dim = dimmed(c.a))
        Appear(selecting, enter = Motion.popEnter, exit = Motion.popExit) { Box(Modifier.padding(6.dp).size(22.dp).clip(CircleShape)
            .then(if (picked) Modifier.background(MaterialTheme.colorScheme.primary) else Modifier.background(Color(0x33000000)).border(2.dp, Color(0xDDFFFFFF), CircleShape)),
            contentAlignment = Alignment.Center) {
            Appear(picked, enter = Motion.popEnter, exit = Motion.popExit) { Icon(Icons.Filled.Check, null, tint = MaterialTheme.colorScheme.onPrimary, modifier = Modifier.size(16.dp)) }
        } }
    }
}

/** The timeline's group header: a big day number (or the month / year) with the place on the right. */
@Composable
private fun BigHeader(c: Cell.Header, modifier: Modifier) = Row(modifier, verticalAlignment = Alignment.Bottom) {
    val d = c.day; val today = LocalDate.now()
    when (c.group) {
        GROUP_YEAR -> Text(d?.let { "${it.year}年" } ?: "日期不明", fontSize = 28.sp, fontWeight = FontWeight.Bold)
        GROUP_MONTH -> Text(d?.let { if (it.year == today.year) "${it.monthValue}月" else "${it.year}年${it.monthValue}月" } ?: "日期不明", fontSize = 26.sp, fontWeight = FontWeight.Bold)
        else -> {
            Text(d?.dayOfMonth?.toString() ?: "?", fontSize = 34.sp, lineHeight = 34.sp, fontWeight = FontWeight.Black)
            Spacer(Modifier.width(10.dp))
            val recent = d != null && d >= today.minusDays(1)
            Column {
                Text(if (d == null || recent) dayLabel(d) else weekday(d), fontSize = 14.sp, fontWeight = FontWeight.Medium)
                if (d != null) Text((if (d.year != today.year) "${d.year}年" else "") + "${d.monthValue}月" + (if (recent) " · ${weekday(d)}" else ""),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    Spacer(Modifier.weight(1f))
    if (c.place.isNotEmpty()) Row(Modifier.padding(start = 8.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Outlined.Place, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(c.place, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun SectionTitle(text: String, action: String? = null, onAction: () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 20.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
        if (action != null) TextButton(onClick = onAction) { Text(action) }
    }
}

@Composable
fun EmptyState(icon: ImageVector, title: String, body: String, modifier: Modifier = Modifier) = Arrive(modifier) {
    Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(icon, null, Modifier.size(48.dp), tint = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(16.dp))
        Text(title, style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(4.dp))
        Text(body, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.outline)
    }
}
