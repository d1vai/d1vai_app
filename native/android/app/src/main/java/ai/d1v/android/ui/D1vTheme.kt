package ai.d1v.android.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

// Warm, flat workbench surfaces follow the Apple DesignSystem without copying desktop-sized
// touch controls. Amber is reserved for selection/primary actions (the shipped D1V brand).
private val Day = lightColorScheme(
    primary = Color(0xFF825019), onPrimary = Color.White,
    primaryContainer = Color(0xFFFBE5C9), onPrimaryContainer = Color(0xFF472A0A),
    secondary = Color(0xFF64594A), onSecondary = Color.White,
    secondaryContainer = Color(0xFFECE8E0), onSecondaryContainer = Color(0xFF302B24),
    tertiary = Color(0xFF356457), onTertiary = Color.White,
    tertiaryContainer = Color(0xFFDAEDE4), onTertiaryContainer = Color(0xFF14382F),
    background = Color(0xFFF9F8F5), onBackground = Color(0xFF282625),
    surface = Color(0xFFF9F8F5), onSurface = Color(0xFF282625),
    surfaceVariant = Color(0xFFECE9E3), onSurfaceVariant = Color(0xFF625F58),
    surfaceDim = Color(0xFFE0DED7), surfaceBright = Color.White,
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFF5F3EF),
    surfaceContainer = Color(0xFFF0EEEA), surfaceContainerHigh = Color(0xFFEAE7E1),
    surfaceContainerHighest = Color(0xFFE2DFD8),
    outline = Color(0xFF817D75), outlineVariant = Color(0xFFDAD6CE),
    inverseSurface = Color(0xFF302D29), inverseOnSurface = Color(0xFFF8F4EC), inversePrimary = Color(0xFFFFC887),
    error = Color(0xFFAD2929), onError = Color.White,
    errorContainer = Color(0xFFFFE6E2), onErrorContainer = Color(0xFF721717),
    surfaceTint = Color(0xFF825019)
)
private val Night = darkColorScheme(
    primary = Color(0xFFFFCB8F), onPrimary = Color(0xFF412008),
    primaryContainer = Color(0xFF55391F), onPrimaryContainer = Color(0xFFFFDCB2),
    secondary = Color(0xFFCEC3B2), onSecondary = Color(0xFF30271C),
    secondaryContainer = Color(0xFF39352E), onSecondaryContainer = Color(0xFFF1E9DC),
    tertiary = Color(0xFFA4D1C1), onTertiary = Color(0xFF133B30),
    tertiaryContainer = Color(0xFF203D35), onTertiaryContainer = Color(0xFFC5F1E0),
    background = Color(0xFF191919), onBackground = Color(0xFFF1EFEB),
    surface = Color(0xFF191919), onSurface = Color(0xFFF1EFEB),
    surfaceVariant = Color(0xFF302E2B), onSurfaceVariant = Color(0xFFB9B6B0),
    surfaceDim = Color(0xFF191919), surfaceBright = Color(0xFF373532),
    surfaceContainerLowest = Color(0xFF202020), surfaceContainerLow = Color(0xFF252525),
    surfaceContainer = Color(0xFF2C2C2C), surfaceContainerHigh = Color(0xFF333331),
    surfaceContainerHighest = Color(0xFF3C3935),
    outline = Color(0xFF817E79), outlineVariant = Color(0xFF45423D),
    inverseSurface = Color(0xFFF2EFEA), inverseOnSurface = Color(0xFF322D27), inversePrimary = Color(0xFF825019),
    error = Color(0xFFFFB4AC), onError = Color(0xFF621414),
    errorContainer = Color(0xFF572426), onErrorContainer = Color(0xFFFFD8D5),
    surfaceTint = Color(0xFFFFCB8F)
)
private val BaseType = Typography()
private val WorkbenchType = Typography(
    headlineLarge = BaseType.headlineLarge.copy(fontSize = 32.sp, lineHeight = 39.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.5).sp),
    headlineMedium = BaseType.headlineMedium.copy(fontSize = 27.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold, letterSpacing = (-0.35).sp),
    headlineSmall = BaseType.headlineSmall.copy(fontSize = 23.sp, lineHeight = 30.sp, fontWeight = FontWeight.SemiBold),
    titleLarge = BaseType.titleLarge.copy(fontSize = 21.sp, lineHeight = 28.sp, fontWeight = FontWeight.SemiBold),
    titleMedium = BaseType.titleMedium.copy(fontSize = 16.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold),
    bodyLarge = BaseType.bodyLarge.copy(fontSize = 16.sp, lineHeight = 25.sp, letterSpacing = 0.sp),
    bodyMedium = BaseType.bodyMedium.copy(fontSize = 14.sp, lineHeight = 21.sp, letterSpacing = 0.sp),
    bodySmall = BaseType.bodySmall.copy(fontSize = 12.sp, lineHeight = 18.sp, letterSpacing = 0.sp),
    labelLarge = BaseType.labelLarge.copy(fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold),
    labelMedium = BaseType.labelMedium.copy(fontSize = 12.sp, lineHeight = 17.sp, fontWeight = FontWeight.Medium)
)
private val WorkbenchShapes = Shapes(
    extraSmall = RoundedCornerShape(6.dp), small = RoundedCornerShape(10.dp), medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(20.dp), extraLarge = RoundedCornerShape(24.dp)
)

@Composable internal fun D1vTheme(dark: Boolean, content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (dark) Night else Day, typography = WorkbenchType,
        shapes = WorkbenchShapes, content = content)
}

@Stable internal object Space {
    val xs = 4.dp; val s = 8.dp; val m = 12.dp; val l = 16.dp; val xl = 24.dp; val xxl = 32.dp
    val readable = 760.dp
}

/** Center the reading column rather than stretching text across a tablet or landscape screen. */
@Composable internal fun Readable(modifier: Modifier = Modifier, content: @Composable BoxScope.() -> Unit) {
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Box(Modifier.widthIn(max = Space.readable).fillMaxWidth(), content = content)
    }
}
