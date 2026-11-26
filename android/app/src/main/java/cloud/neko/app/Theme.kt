package cloud.neko.app

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.geometry.Size
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.findRootCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.layout.positionOnScreen
import android.os.Build
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shape
import com.kyant.backdrop.backdrops.LayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import androidx.compose.runtime.collectAsState
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens

/** Same tokens as design/android/index.html (th-dark / th-light). */
private val Dark = darkColorScheme(
    primary = Color(0xFF60CDFF), onPrimary = Color(0xFF00283A),
    primaryContainer = Color(0x2960CDFF), onPrimaryContainer = Color(0xFF60CDFF),
    secondaryContainer = Color(0x2960CDFF), onSecondaryContainer = Color(0xFF60CDFF),
    background = Color(0xFF0F1113), surface = Color(0xFF0F1113), onBackground = Color(0xFFE8EAED), onSurface = Color(0xFFE8EAED),
    surfaceContainerLowest = Color(0xFF0B0C0E), surfaceContainerLow = Color(0xFF14171A),
    surfaceContainer = Color(0xFF181B1E), surfaceContainerHigh = Color(0xFF22262A), surfaceContainerHighest = Color(0xFF2C3136),
    surfaceVariant = Color(0xFF22262A), onSurfaceVariant = Color(0xFFBAC1C8),
    outline = Color(0xFF8E969F), outlineVariant = Color(0x38FFFFFF),
    error = Color(0xFFFF8A80), onError = Color(0xFF3A0905),
    inverseSurface = Color(0xFFE8EAED), inverseOnSurface = Color(0xFF1B1E21), inversePrimary = Color(0xFF00628A),
)
private val Light = lightColorScheme(
    primary = Color(0xFF00658F), onPrimary = Color.White,
    primaryContainer = Color(0x1C00658F), onPrimaryContainer = Color(0xFF00658F),
    secondaryContainer = Color(0x1C00658F), onSecondaryContainer = Color(0xFF00658F),
    background = Color(0xFFF5F7F9), surface = Color(0xFFF5F7F9), onBackground = Color(0xFF14181C), onSurface = Color(0xFF14181C),
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFFAFBFC),
    surfaceContainer = Color.White, surfaceContainerHigh = Color(0xFFEAEEF1), surfaceContainerHighest = Color(0xFFDFE4E8),
    surfaceVariant = Color(0xFFEAEEF1), onSurfaceVariant = Color(0xFF3F4A54),
    outline = Color(0xFF5C6772), outlineVariant = Color(0x33000000),
    error = Color(0xFFB3261E), onError = Color.White,
    inverseSurface = Color(0xFF2B3035), inverseOnSurface = Color(0xFFEEF1F4), inversePrimary = Color(0xFF8FD6FF),
)

val LocalDark = compositionLocalOf { true }
/** What glass refracts: each screen marks its scrolling content with Modifier.pageBackdrop(). */
val LocalBackdrop = staticCompositionLocalOf<LayerBackdrop> { error("LocalBackdrop not provided") }

/** Set around the NavHost and each page so a photo can fly between pages (grid thumb ↔ viewer). */
@OptIn(androidx.compose.animation.ExperimentalSharedTransitionApi::class)
val LocalShared = staticCompositionLocalOf<androidx.compose.animation.SharedTransitionScope?> { null }
val LocalPage = compositionLocalOf<androidx.compose.animation.AnimatedVisibilityScope?> { null }

/** The same photo on two pages morphs from one to the other, like Photos on iOS. */
@OptIn(androidx.compose.animation.ExperimentalSharedTransitionApi::class)
@Composable
fun Modifier.sharedPhoto(id: String, visible: Boolean? = null): Modifier {
    val shared = LocalShared.current ?: return this
    // Grid thumbs pass [visible]: their page stays put under the viewer layer, so its own transition can't say when they hand over.
    if (visible != null) return with(shared) { this@sharedPhoto.sharedElementWithCallerManagedVisibility(rememberSharedContentState("photo-$id"), visible) }
    val page = LocalPage.current ?: return this
    return with(shared) { this@sharedPhoto.sharedElement(rememberSharedContentState("photo-$id"), page) }
}

/**
 * Marks a page's content as what the page's own glass refracts. Every page has its own backdrop (and the viewer too),
 * so glass never goes blank while pages change or while the viewer lies on top.
 */
@Composable
fun Modifier.pageBackdrop(): Modifier = then(Modifier.layerBackdrop(LocalBackdrop.current))

@Composable
fun NekoTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    CompositionLocalProvider(LocalDark provides dark) {
        val scheme = if (dark) Dark else Light
        // Screens draw straight on the window (no Surface), so set the default text colour here.
        MaterialTheme(colorScheme = scheme) { CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides scheme.onBackground, content = content) }
    }
}

/** The app's dark look over black, for the photo viewer, which is dark in either theme. */
@Composable
fun ViewerTheme(content: @Composable () -> Unit) = CompositionLocalProvider(LocalDark provides true) {
    val scheme = Dark.copy(background = Color.Black)
    MaterialTheme(colorScheme = scheme) { CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides Color.White, content = content) }
}

/**
 * Refractive frosted glass for anything that floats over content (Kyant Backdrop). Content behind must be marked
 * with Modifier.pageBackdrop(), and the glass must not sit inside that content.
 *
 * Only the material changes; layouts stay as they are. Fully frosted: every piece blurs what is behind
 * it and bends it near its edge (lens). No colour fringe, rim highlight, shadow or saturation boost.
 * Pass the piece's [shape] when it is rounded: those get a deep lens; full-width bars only a thin band.
 * [strong] is for panels holding text or lists (sheets, cards): more tint so they stay readable.
 * Below Android 12 there is no blur or lens, so the tint goes nearly opaque.
 */
@Composable
fun Modifier.glass(strong: Boolean = false, photo: Boolean = false, shape: Shape = RectangleShape): Modifier {
    if (shape is CornerBasedShape) return glassSurface(strong, photo, shape)
    // Bars: the sides that touch a screen edge run 48dp past it, so their refraction is off
    // screen; only the side facing content shows a glass edge. Which sides is known after first layout.
    var touches by remember { mutableIntStateOf(0) }
    fun out(bit: Int) = if (touches and bit != 0) 48.dp else 0.dp
    val l = out(1); val t = out(2); val r = out(4); val b = out(8)
    return this.onGloballyPositioned { c ->
        val box = c.boundsInWindow(); val root = c.findRootCoordinates().size
        touches = (if (box.left <= 0f) 1 else 0) or (if (box.top <= 0f) 2 else 0) or
            (if (box.right >= root.width) 4 else 0) or (if (box.bottom >= root.height) 8 else 0)
    }.bleed(l, t, r, b).glassSurface(strong, photo, shape).bleed(-l, -t, -r, -b)
}

/** Grows (negative values shrink) the measured box on each side without moving what is inside. */
private fun Modifier.bleed(l: Dp, t: Dp, r: Dp, b: Dp) = layout { m, c ->
    val dx = (l + r).roundToPx(); val dy = (t + b).roundToPx()
    fun grow(v: Int, d: Int) = if (v == Constraints.Infinity) v else (v + d).coerceAtLeast(0)
    val p = m.measure(Constraints(grow(c.minWidth, dx), grow(c.maxWidth, dx), grow(c.minHeight, dy), grow(c.maxHeight, dy)))
    layout(p.width - dx, p.height - dy) { p.place(-l.roundToPx(), -t.roundToPx()) }
}

@Composable
private fun Modifier.glassSurface(strong: Boolean, photo: Boolean, shape: Shape): Modifier {
    val dark = LocalDark.current || photo
    val rounded = shape is CornerBasedShape
    val lensShape = shape as? CornerBasedShape ?: SquareShape // lens needs corner radii; a square has 0
    val base = MaterialTheme.colorScheme.background
    val tint = when {
        photo -> Color(0xFF101214)
        dark -> Color(0xFF1A1D21)
        else -> Color.White
    }
    // Light tint: the frost carries readability; the bent edge makes it glass.
    val alpha = when {
        Build.VERSION.SDK_INT < 31 -> 0.94f
        strong -> if (dark) 0.5f else 0.55f
        rounded -> if (photo) 0.12f else if (dark) 0.2f else 0.22f
        photo -> 0.18f
        else -> if (dark) 0.3f else 0.32f
    }
    val blur = 40.dp // fully frosted: what is behind reads as colour, never detail
    // A dialog is its own window, placed somewhere on screen; the backdrop library measures in window
    // coordinates, so shift by where this window sits (0 for the full-screen activity and sheets).
    var origin by remember { mutableStateOf(Offset.Zero) }
    return this.onGloballyPositioned { origin = it.positionOnScreen() - it.positionInWindow() }.drawBackdrop(
        onDrawBackdrop = { draw ->
            // Past the screen there is nothing to sample; blurring that in would turn the glass see-through
            // near screen edges. An opaque base makes it fade to the background colour instead.
            drawRect(base, topLeft = Offset(-1e5f, -1e5f), size = Size(2e5f, 2e5f))
            translate(origin.x, origin.y) { draw() }
        },
        backdrop = LocalBackdrop.current,
        shape = { lensShape },
        effects = {
            // Not Clamp: other modes also sample a radius of content around the glass, so its edges blur fully.
            blur(blur.toPx(), TileMode.Mirror)
            if (rounded) {
                val edge = size.minDimension
                lens(refractionHeight = (edge * 0.4f).coerceAtMost(28.dp.toPx()), refractionAmount = (edge * 0.8f).coerceAtMost(64.dp.toPx()),
                    depthEffect = true)
            } else {
                // Bars hold text across their whole width: bend only a thin band at the content edge, no depth warp.
                lens(refractionHeight = 12.dp.toPx(), refractionAmount = 24.dp.toPx())
            }
        },
        highlight = null,
        shadow = null,
        onDrawSurface = { drawRect(tint.copy(alpha = alpha)) },
    ).then(if (rounded) Modifier.clip(shape) else Modifier) // content (ripples, children) stays inside the glass
}

private val SquareShape = RoundedCornerShape(0.dp)
