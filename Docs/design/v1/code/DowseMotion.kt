package com.dowsemac.companion

import android.provider.Settings
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext

/** Every timing in Dowse. Use these names, never a number in a screen. */
object DowseMotion {
    /** Pressing a button, card or row. */
    fun <T> press(): FiniteAnimationSpec<T> = spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 1200f)
    /** Selection, chips, ticks and other small changes in place. */
    fun <T> quick(): FiniteAnimationSpec<T> = spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 800f)
    /** Papers rising out of a folder. The only timing with a visible bounce. */
    fun <T> lift(): FiniteAnimationSpec<T> = spring(dampingRatio = 0.8f, stiffness = 440f)
    /** Rows and panels arriving, closing up or changing size. */
    fun <T> move(): FiniteAnimationSpec<T> = spring(dampingRatio = 0.92f, stiffness = 385f)
    /** Used for everything above when animations are turned off in Android settings. */
    fun <T> calm(): FiniteAnimationSpec<T> = tween(160)

    /** Delay for an item the first time a list or grid appears. Items after the eighth arrive together. */
    fun stepMillis(index: Int): Int = minOf(index, 8) * 30

    fun arrive(reduced: Boolean): EnterTransition =
        if (reduced) fadeIn(tween(160)) else fadeIn(tween(200)) + slideInVertically(move()) { it / 12 }

    val leave: ExitTransition = fadeOut(tween(140))
}

/** True when the person turned animations off in Android settings. */
@Composable
fun rememberReducedMotion(): Boolean {
    val resolver = LocalContext.current.contentResolver
    return remember { Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}
