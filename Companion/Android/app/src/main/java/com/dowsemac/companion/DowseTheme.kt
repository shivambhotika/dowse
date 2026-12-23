package com.dowsemac.companion

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

object DowseColors {
    val OreFillDark = Color(0xFFE5B84B)
    val OreFillLight = Color(0xFFC99A2E)
    val OreTextLight = Color(0xFF9A5B0B)
    val OnOre = Color(0xFF1A1408)

    val LightBg = Color(0xFFF5F5F7)
    val LightSurface = Color(0xFFFFFFFF)
    val LightSurfaceVariant = Color(0xFFECECEF)
    val LightInk = Color(0xFF111113)
    val LightSecondary = Color(0xFF5A5A60)
    val LightOutline = Color(0x1F000000)

    val DarkBg = Color(0xFF0B0B0D)
    val DarkSurface = Color(0xFF18181B)
    val DarkSurfaceVariant = Color(0xFF232327)
    val DarkInk = Color(0xFFF5F5F7)
    val DarkSecondary = Color(0xFFA1A1AA)
    val DarkOutline = Color(0x22FFFFFF)
}

private val DowseLightScheme = lightColorScheme(
    primary = DowseColors.OreFillLight,
    onPrimary = DowseColors.OnOre,
    primaryContainer = Color(0xFFF4E6C3),
    onPrimaryContainer = DowseColors.OnOre,
    secondary = DowseColors.LightSecondary,
    onSecondary = Color.White,
    secondaryContainer = DowseColors.LightSurfaceVariant,
    onSecondaryContainer = DowseColors.LightInk,
    tertiary = DowseColors.OreTextLight,
    onTertiary = Color.White,
    tertiaryContainer = DowseColors.LightSurfaceVariant,
    onTertiaryContainer = DowseColors.LightInk,
    background = DowseColors.LightBg,
    onBackground = DowseColors.LightInk,
    surface = DowseColors.LightSurface,
    onSurface = DowseColors.LightInk,
    surfaceVariant = DowseColors.LightSurfaceVariant,
    onSurfaceVariant = DowseColors.LightSecondary,
    outline = DowseColors.LightOutline,
    outlineVariant = DowseColors.LightOutline,
    error = Color(0xFFB3261E),
    onError = Color.White,
    surfaceContainerLowest = DowseColors.LightSurface,
    surfaceContainerLow = DowseColors.LightSurface,
    surfaceContainer = DowseColors.LightSurface,
    surfaceContainerHigh = DowseColors.LightSurfaceVariant,
    surfaceContainerHighest = DowseColors.LightSurfaceVariant
)

private val DowseDarkScheme = darkColorScheme(
    primary = DowseColors.OreFillDark,
    onPrimary = DowseColors.OnOre,
    primaryContainer = Color(0xFF3A2F12),
    onPrimaryContainer = DowseColors.OreFillDark,
    secondary = DowseColors.DarkSecondary,
    onSecondary = DowseColors.DarkBg,
    secondaryContainer = DowseColors.DarkSurfaceVariant,
    onSecondaryContainer = DowseColors.DarkInk,
    tertiary = DowseColors.OreFillDark,
    onTertiary = DowseColors.OnOre,
    tertiaryContainer = DowseColors.DarkSurfaceVariant,
    onTertiaryContainer = DowseColors.DarkInk,
    background = DowseColors.DarkBg,
    onBackground = DowseColors.DarkInk,
    surface = DowseColors.DarkSurface,
    onSurface = DowseColors.DarkInk,
    surfaceVariant = DowseColors.DarkSurfaceVariant,
    onSurfaceVariant = DowseColors.DarkSecondary,
    outline = DowseColors.DarkOutline,
    outlineVariant = DowseColors.DarkOutline,
    error = Color(0xFFF2B8B5),
    onError = Color(0xFF601410),
    surfaceContainerLowest = DowseColors.DarkBg,
    surfaceContainerLow = DowseColors.DarkSurface,
    surfaceContainer = DowseColors.DarkSurface,
    surfaceContainerHigh = DowseColors.DarkSurfaceVariant,
    surfaceContainerHighest = DowseColors.DarkSurfaceVariant
)

@Composable
fun DowseTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DowseDarkScheme else DowseLightScheme,
        content = content
    )
}

@Composable
fun oreTextColor(): Color = if (isSystemInDarkTheme()) DowseColors.OreFillDark else DowseColors.OreTextLight

fun friendlyLocation(path: String): String {
    val parts = path.substringBeforeLast('/', "").split('/').filter { it.isNotEmpty() }
    val anchors = listOf("Documents", "Downloads", "Desktop", "Pictures", "Movies", "Music")
    val idx = parts.indexOfFirst { it in anchors }
    return if (idx >= 0) {
        parts.subList(idx, minOf(parts.size, idx + 3)).joinToString(" › ")
    } else {
        parts.takeLast(2).joinToString(" › ").ifBlank { "Mac" }
    }
}
