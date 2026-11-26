package cloud.neko.app

import androidx.compose.animation.*
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.navigation.NavBackStackEntry

/**
 * Shared motion. Enter decelerates over [MEDIUM]; exit accelerates over [SHORT] (about 65% of enter),
 * so things arrive gently and leave out of the way. Compose follows the system animator scale,
 * so "Remove animations" turns all of this off.
 */
object Motion {
    const val SHORT = 200
    const val MEDIUM = 300
    const val LONG = 400
    private val decelerate = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1f)
    private val accelerate = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)
    fun <T> enter(ms: Int = MEDIUM): FiniteAnimationSpec<T> = tween(ms, easing = decelerate)
    fun <T> exit(ms: Int = SHORT): FiniteAnimationSpec<T> = tween(ms, easing = accelerate)

    val fadeEnter = fadeIn(enter())
    val fadeExit = fadeOut(exit())
    /** Bars pinned to the top: drop in from above. */
    val topEnter = fadeEnter + slideInVertically(enter()) { -it / 3 }
    val topExit = fadeExit + slideOutVertically(exit()) { -it / 3 }
    /** Bars pinned to the bottom: rise from below. */
    val bottomEnter = fadeEnter + slideInVertically(enter()) { it }
    val bottomExit = fadeExit + slideOutVertically(exit()) { it }
    /** Rows that open inside a column (banners). */
    val expandEnter = fadeEnter + expandVertically(enter())
    val expandExit = fadeExit + shrinkVertically(exit())
    /** Centered surfaces (alerts, empty states): a small scale so large panels barely overshoot. */
    val popEnter = fadeEnter + scaleIn(enter(), initialScale = 0.92f)
    val popExit = fadeExit + scaleOut(exit(), targetScale = 0.96f)
}

private val tabRoutes = listOf("photos", "albums", "files", "backup")
private val fullScreen = setOf("viewer", "story", "edit")
private fun AnimatedContentTransitionScope<NavBackStackEntry>.between(): String? {
    val from = initialState.destination.route; val to = targetState.destination.route
    return when {
        from in tabRoutes && to in tabRoutes -> "tab"
        to in fullScreen || from in fullScreen -> "full"
        else -> null
    }
}
/** +1 when the target tab is to the right of the current one. */
private fun AnimatedContentTransitionScope<NavBackStackEntry>.tabDir() =
    if (tabRoutes.indexOf(targetState.destination.route) > tabRoutes.indexOf(initialState.destination.route)) 1 else -1

/**
 * Tabs slide sideways toward the tab picked; the photo viewer and other full-screen pages slide in
 * over the page and back out; other pages slide in from the end with a fade.
 * Both pages of a slide share one duration so they move as one strip.
 */
object PageMotion {
    private fun <T> slide() = Motion.enter<T>(Motion.LONG)
    val enter: AnimatedContentTransitionScope<NavBackStackEntry>.() -> EnterTransition = {
        when (between()) {
            "tab" -> { val d = tabDir(); slideInHorizontally(slide()) { it * d } }
            "full" -> slideInHorizontally(slide()) { it }
            else -> fadeIn(Motion.enter()) + slideInHorizontally(slide()) { it / 4 }
        }
    }
    val exit: AnimatedContentTransitionScope<NavBackStackEntry>.() -> ExitTransition = {
        when (between()) {
            "tab" -> { val d = tabDir(); slideOutHorizontally(slide()) { -it * d } }
            "full" -> slideOutHorizontally(slide()) { -it / 4 }
            else -> fadeOut(Motion.exit()) + slideOutHorizontally(Motion.exit(Motion.MEDIUM)) { -it / 8 }
        }
    }
    val popEnter: AnimatedContentTransitionScope<NavBackStackEntry>.() -> EnterTransition = {
        when (between()) {
            "tab" -> { val d = tabDir(); slideInHorizontally(slide()) { it * d } }
            "full" -> slideInHorizontally(slide()) { -it / 4 }
            else -> fadeIn(Motion.enter()) + slideInHorizontally(slide()) { -it / 8 }
        }
    }
    val popExit: AnimatedContentTransitionScope<NavBackStackEntry>.() -> ExitTransition = {
        when (between()) {
            "tab" -> { val d = tabDir(); slideOutHorizontally(slide()) { -it * d } }
            "full" -> slideOutHorizontally(slide()) { it }
            else -> fadeOut(Motion.exit()) + slideOutHorizontally(Motion.exit(Motion.MEDIUM)) { it / 4 }
        }
    }
}

/** Shows [content] with [enter] and keeps it on screen through [exit] after [visible] turns false. */
@Composable
fun Appear(visible: Boolean, modifier: Modifier = Modifier, enter: EnterTransition = Motion.fadeEnter, exit: ExitTransition = Motion.fadeExit, content: @Composable AnimatedVisibilityScope.() -> Unit) =
    AnimatedVisibility(visible, modifier, enter, exit, content = content)

/** Cross-fades when [target] changes (loading → content, one label for another) and eases any size change. */
@Composable
fun <T> Swap(target: T, modifier: Modifier = Modifier, content: @Composable AnimatedContentScope.(T) -> Unit) =
    AnimatedContent(target, modifier, transitionSpec = {
        (Motion.fadeEnter togetherWith Motion.fadeExit).using(SizeTransform(clip = false) { _, _ -> Motion.enter() })
    }, label = "swap", content = content)

/** A progress value that glides to each new reading instead of jumping. */
@Composable
fun smooth(value: Float) = androidx.compose.animation.core.animateFloatAsState(value, Motion.enter(Motion.LONG), label = "progress").value

/** Rows that slide open sideways inside a row (a button that comes and goes next to a title). */
val Motion.widthEnter get() = fadeEnter + expandHorizontally(enter())
val Motion.widthExit get() = fadeExit + shrinkHorizontally(exit())

/** Animates in the first time it is composed (things that only exist once loaded: empty states, results). */
@Composable
fun Arrive(modifier: Modifier = Modifier, enter: EnterTransition = Motion.popEnter, content: @Composable AnimatedVisibilityScope.() -> Unit) {
    val state = remember { MutableTransitionState(false).apply { targetState = true } }
    AnimatedVisibility(state, modifier, enter, ExitTransition.None, content = content)
}
