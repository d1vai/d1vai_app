package ai.d1v.android.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

// The same system as the Apple app: a grouped background, plain cards, one blue accent. Colour
// says something (selected, live, failed) or it is not there. Use the roles, never a literal:
//   background / surface      the page
//   surfaceContainerLowest    cards and grouped rows
//   surfaceContainer          fields, chips, code, the user's messages
//   surfaceContainerHigh      pressed and selected neutral surfaces
private val Day = lightColorScheme(
    primary = Color(0xFF0A66F0), onPrimary = Color.White,
    primaryContainer = Color(0xFFE1ECFE), onPrimaryContainer = Color(0xFF0A4DB5),
    secondary = Color(0xFF5A5A60), onSecondary = Color.White,
    secondaryContainer = Color(0xFFE1ECFE), onSecondaryContainer = Color(0xFF0A4DB5),
    tertiary = Color(0xFF1D7F3B), onTertiary = Color.White,
    tertiaryContainer = Color(0xFFDDF4E3), onTertiaryContainer = Color(0xFF14602B),
    background = Color(0xFFF4F4F7), onBackground = Color(0xFF1B1B1F),
    surface = Color(0xFFF4F4F7), onSurface = Color(0xFF1B1B1F),
    surfaceVariant = Color(0xFFE9E9EE), onSurfaceVariant = Color(0xFF65656D),
    surfaceDim = Color(0xFFDEDEE3), surfaceBright = Color.White,
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFFAFAFC),
    surfaceContainer = Color(0xFFECECF1), surfaceContainerHigh = Color(0xFFE4E4EA),
    surfaceContainerHighest = Color(0xFFDCDCE3),
    outline = Color(0xFF8A8A92), outlineVariant = Color(0xFFE2E2E8),
    inverseSurface = Color(0xFF2B2B30), inverseOnSurface = Color(0xFFF5F5F8), inversePrimary = Color(0xFF8DBBFF),
    error = Color(0xFFC62F2B), onError = Color.White,
    errorContainer = Color(0xFFFDE7E6), onErrorContainer = Color(0xFF8F1D1A),
    surfaceTint = Color.Transparent,
)
private val Night = darkColorScheme(
    primary = Color(0xFF5BA2FF), onPrimary = Color(0xFF00214D),
    primaryContainer = Color(0xFF14315A), onPrimaryContainer = Color(0xFFB8D5FF),
    secondary = Color(0xFFB4B4BC), onSecondary = Color(0xFF222226),
    secondaryContainer = Color(0xFF14315A), onSecondaryContainer = Color(0xFFB8D5FF),
    tertiary = Color(0xFF55CC78), onTertiary = Color(0xFF00390F),
    tertiaryContainer = Color(0xFF16381F), onTertiaryContainer = Color(0xFFA9EBBB),
    background = Color(0xFF0E0E10), onBackground = Color(0xFFF2F2F5),
    surface = Color(0xFF0E0E10), onSurface = Color(0xFFF2F2F5),
    surfaceVariant = Color(0xFF2A2A2E), onSurfaceVariant = Color(0xFFA5A5AE),
    surfaceDim = Color(0xFF0E0E10), surfaceBright = Color(0xFF35353A),
    surfaceContainerLowest = Color(0xFF1B1B1E), surfaceContainerLow = Color(0xFF161618),
    surfaceContainer = Color(0xFF26262A), surfaceContainerHigh = Color(0xFF303035),
    surfaceContainerHighest = Color(0xFF3A3A40),
    outline = Color(0xFF7D7D86), outlineVariant = Color(0xFF2D2D32),
    inverseSurface = Color(0xFFEDEDF1), inverseOnSurface = Color(0xFF26262A), inversePrimary = Color(0xFF0A66F0),
    error = Color(0xFFFF7A73), onError = Color(0xFF480503),
    errorContainer = Color(0xFF451B1A), onErrorContainer = Color(0xFFFFC9C6),
    surfaceTint = Color.Transparent,
)

/** What a pill, banner, icon or bar is saying. */
internal enum class Tone { Neutral, Info, Success, Warning, Danger }

@Immutable internal data class ToneColors(val content: Color, val container: Color)

internal val LocalDark = staticCompositionLocalOf { false }

@Composable @ReadOnlyComposable internal fun Tone.colors(): ToneColors {
    val c = MaterialTheme.colorScheme
    return when (this) {
        Tone.Neutral -> ToneColors(c.onSurfaceVariant, c.surfaceContainer)
        Tone.Info -> ToneColors(c.onPrimaryContainer, c.primaryContainer)
        Tone.Success -> ToneColors(c.onTertiaryContainer, c.tertiaryContainer)
        Tone.Warning -> if (LocalDark.current) ToneColors(Color(0xFFFFC46B), Color(0xFF402C0B))
            else ToneColors(Color(0xFF8A5200), Color(0xFFFFF0D6))
        Tone.Danger -> ToneColors(c.onErrorContainer, c.errorContainer)
    }
}

private val Base = Typography()
private val Type = Typography(
    // A root screen's title.
    headlineLarge = Base.headlineLarge.copy(fontSize = 30.sp, lineHeight = 37.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.4).sp),
    headlineMedium = Base.headlineMedium.copy(fontSize = 26.sp, lineHeight = 33.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.3).sp),
    headlineSmall = Base.headlineSmall.copy(fontSize = 21.sp, lineHeight = 28.sp, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.2).sp),
    // Sheets and empty states.
    titleLarge = Base.titleLarge.copy(fontSize = 19.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold),
    // The top bar of a pushed screen, and the name in a row.
    titleMedium = Base.titleMedium.copy(fontSize = 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp),
    titleSmall = Base.titleSmall.copy(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp),
    bodyLarge = Base.bodyLarge.copy(fontSize = 16.sp, lineHeight = 24.sp, letterSpacing = 0.sp),
    bodyMedium = Base.bodyMedium.copy(fontSize = 14.sp, lineHeight = 20.sp, letterSpacing = 0.sp),
    bodySmall = Base.bodySmall.copy(fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = 0.sp),
    labelLarge = Base.labelLarge.copy(fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp),
    labelMedium = Base.labelMedium.copy(fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp),
    labelSmall = Base.labelSmall.copy(fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp),
)
private val Corners = Shapes(
    extraSmall = RoundedCornerShape(6.dp), small = RoundedCornerShape(12.dp), medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(22.dp), extraLarge = RoundedCornerShape(28.dp),
)

@Composable internal fun D1vTheme(dark: Boolean, content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalDark provides dark) {
        MaterialTheme(colorScheme = if (dark) Night else Day, typography = Type, shapes = Corners, content = content)
    }
}

@Stable internal object Space {
    val xs = 4.dp; val s = 8.dp; val m = 12.dp; val l = 16.dp; val xl = 24.dp; val xxl = 32.dp
    val readable = 720.dp
}

/** Center the reading column rather than stretching text across a tablet or landscape screen. */
@Composable internal fun Readable(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Box(Modifier.widthIn(max = Space.readable).fillMaxWidth(), content = content)
    }
}
