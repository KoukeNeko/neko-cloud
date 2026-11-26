package cloud.neko.app

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.remember
import dev.chrisbanes.haze.HazeInput
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.blur.HazeBlurStyle
import dev.chrisbanes.haze.blur.HazeColorEffect
import dev.chrisbanes.haze.blur.hazeBlur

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
val LocalHaze = compositionLocalOf { HazeState() }

@Composable
fun NekoTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    CompositionLocalProvider(LocalDark provides dark) {
        val scheme = if (dark) Dark else Light
        // Screens draw straight on the window (no Surface), so set the default text colour here.
        MaterialTheme(colorScheme = scheme) { CompositionLocalProvider(androidx.compose.material3.LocalContentColor provides scheme.onBackground, content = content) }
    }
}

/**
 * Frosted glass for bars that float over scrolling content. Content behind must be marked with
 * Modifier.hazeSource(LocalHaze.current). Static surfaces stay flat (see the design notes).
 */
@Composable
fun Modifier.glass(strong: Boolean = false, photo: Boolean = false): Modifier {
    val dark = LocalDark.current || photo
    val base = when {
        photo -> Color(0xFF101214)
        dark -> Color(0xFF1A1D21)
        else -> Color.White
    }
    val alpha = when {
        photo -> 0.6f
        strong -> if (dark) 0.84f else 0.85f
        else -> if (dark) 0.66f else 0.55f
    }
    val state = LocalHaze.current
    val style = remember(base, alpha, dark) {
        HazeBlurStyle {
            blurRadius(if (dark) 22.dp else 16.dp)
            noiseFactor(0f)
            backgroundColor(base)
            colorEffects(listOf(HazeColorEffect.tint(base.copy(alpha = alpha))))
        }
    }
    return this.hazeBlur(input = HazeInput.Sources(state), style = style)
}
