package cc.ninevibe.android.design

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import cc.ninevibe.android.R

/**
 * The TAO logos, drawn from the same SVG files as the iPhone's `TaoMark`, `TaoHorizontal` and `TaoVertical` image sets
 * (`shared/tools/gen-android-logos.mjs` makes the vector drawables). [isLight] is the look the logo sits on.
 */
object TaoLogo {
    /** The horizontal lock-up's artwork is 1200 by 360. */
    const val HORIZONTAL_ASPECT = 1200f / 360f

    fun mark(isLight: Boolean) = if (isLight) R.drawable.tao_mark_light_bg else R.drawable.tao_mark_dark_bg
    fun horizontal(isLight: Boolean) = if (isLight) R.drawable.tao_horizontal_light_bg else R.drawable.tao_horizontal_dark_bg
    fun vertical(isLight: Boolean) = if (isLight) R.drawable.tao_vertical_light_bg else R.drawable.tao_vertical_dark_bg
}

/** `Image("TaoMarkLightBg" / "TaoMarkDarkBg").frame(width: size, height: size)`. The mark alone is decorative by default, as on the iPhone's badges. */
@Composable
fun TaoMark(isLight: Boolean, size: Dp, modifier: Modifier = Modifier, decorative: Boolean = true) {
    Image(painterResource(TaoLogo.mark(isLight)), if (decorative) null else stringResource(R.string.app_name), modifier.size(size), contentScale = ContentScale.Fit)
}

/** `Image("TaoHorizontal…").aspectRatio(.fit).frame(height: height)`: the mark with the word at its right. */
@Composable
fun TaoHorizontal(isLight: Boolean, height: Dp, modifier: Modifier = Modifier) {
    Image(painterResource(TaoLogo.horizontal(isLight)), stringResource(R.string.app_name), modifier.height(height).aspectRatio(TaoLogo.HORIZONTAL_ASPECT), contentScale = ContentScale.Fit)
}

/** `Image("TaoVertical…").frame(width: size, height: size)`: the mark with the word under it. */
@Composable
fun TaoVertical(isLight: Boolean, size: Dp, modifier: Modifier = Modifier) {
    Image(painterResource(TaoLogo.vertical(isLight)), stringResource(R.string.app_name), modifier.size(size), contentScale = ContentScale.Fit)
}
