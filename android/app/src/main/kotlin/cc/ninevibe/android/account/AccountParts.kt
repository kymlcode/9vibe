package cc.ninevibe.android.account

import cc.ninevibe.android.design.ContinuousShape
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Mail
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeShadows
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.vibeShadow
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.auth.AuthProviderKind
import cc.ninevibe.transport.auth.AuthUser
import cc.ninevibe.transport.auth.AvatarCache

/** The colours of the welcome page (`WelcomeAuthPalette`), day and night. */
class WelcomePalette(val isLight: Boolean) {
    val background = if (isLight) Color(250, 249, 245) else Color(20, 20, 19)
    val foreground = if (isLight) Color(24, 24, 23) else Color(245, 244, 240)
    val muted = if (isLight) Color(115, 114, 108) else Color(142, 141, 137)
    val accent = Color(217, 119, 87)
    val pillFill = Color.White
    val pillForeground = Color(20, 20, 19)
    val pillBorder = if (isLight) Color(227, 225, 218) else Color.Transparent
    val emailFill = if (isLight) Color(241, 239, 233) else Color(28, 28, 26)
    val emailPlaceholder = if (isLight) Color(110, 109, 103) else Color(142, 141, 137)
    val outline = if (isLight) Color(216, 213, 204) else Color.White.copy(alpha = 0.15f)
    val subtle = if (isLight) Color(241, 239, 233) else Color.White.copy(alpha = 0.06f)
    val submitFill = if (isLight) Color(24, 24, 23) else Color.White
    val submitForeground = if (isLight) Color.White else Color(20, 20, 19)
    val danger = if (isLight) Color(193, 0, 7) else Color(255, 100, 103)
    val success = if (isLight) Color(5, 150, 105) else Color(52, 211, 153)
}

private const val APPLE = "M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701z"
private const val GOOGLE_RED = "M12 4.75c1.77 0 3.35.61 4.6 1.8l3.42-3.42C17.95 1.19 15.24 0 12 0 7.31 0 3.26 2.69 1.28 6.61l3.99 3.1C6.22 6.86 8.87 4.75 12 4.75z"
private const val GOOGLE_BLUE = "M23.49 12.27c0-.79-.07-1.54-.19-2.27H12v4.51h6.47c-.29 1.48-1.14 2.73-2.4 3.58v3h3.86c2.26-2.09 3.56-5.17 3.56-8.82z"
private const val GOOGLE_YELLOW = "M5.27 14.29c-.25-.72-.38-1.49-.38-2.29s.14-1.57.38-2.29V6.61H1.28C.47 8.24 0 10.06 0 12s.47 3.76 1.28 5.39l3.99-3.1z"
private const val GOOGLE_GREEN = "M12 24c3.24 0 5.95-1.08 7.93-2.91l-3.86-3c-1.08.72-2.45 1.16-4.07 1.16-3.13 0-5.78-2.11-6.73-4.96H1.28v3.1C3.26 21.31 7.31 24 12 24z"
private const val GITHUB = "M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12z"

/** The official marks of the sign-in methods (the same paths as the iPhone, 24 x 24 units). */
@Composable
fun AuthProviderGlyph(provider: AuthProviderKind, size: Dp = 17.dp, tint: Color? = null) {
    val c = Hub.colors
    val fg = tint ?: (if (c.isLight) Color(0xFF27272A) else Color(0xFFF5F5F5))
    if (provider == AuthProviderKind.EmailOtp) {
        Icon(Icons.Outlined.Mail, null, tint = fg, modifier = Modifier.size(size * 0.95f))
        return
    }
    val shapes: List<Pair<Path, Color>> = remember(provider, fg) {
        fun path(d: String) = PathParser().parsePathString(d).toPath()
        when (provider) {
            AuthProviderKind.Apple -> listOf(path(APPLE) to fg)
            AuthProviderKind.Github -> listOf(path(GITHUB) to fg)
            else -> listOf(path(GOOGLE_RED) to Color(0xFFEA4335), path(GOOGLE_BLUE) to Color(0xFF4285F4), path(GOOGLE_YELLOW) to Color(0xFFFBBC05), path(GOOGLE_GREEN) to Color(0xFF34A853))
        }
    }
    Canvas(Modifier.size(size)) {
        scale(this.size.width / 24f, this.size.width / 24f, pivot = androidx.compose.ui.geometry.Offset.Zero) { shapes.forEach { (p, col) -> drawPath(p, col) } }
    }
}

/** `IOSUserAvatarView`: the person's picture (cached by the model's `AvatarCache`), or their initials on a tinted circle, with the sign-in palette's own border (`T3MobileAuthPalette.border`). */
@Composable
fun UserAvatar(user: AuthUser, cache: AvatarCache, size: Dp = 32.dp) {
    val c = Hub.colors
    var image by remember(user.avatarUrl) { mutableStateOf<androidx.compose.ui.graphics.ImageBitmap?>(null) }
    LaunchedEffect(user.avatarUrl) {
        val url = user.avatarUrl
        image = if (url.isNullOrEmpty()) null else cache.data(url)?.let { b -> BitmapFactory.decodeByteArray(b, 0, b.size)?.asImageBitmap() }
    }
    val tint = if (c.isLight) Color(0xFF1B4ED8) else Color(0xFF346BF1)
    Box(Modifier.size(size).clip(CircleShape).background(tint.copy(alpha = if (c.isLight) 0.12f else 0.22f)).border(0.8.dp, if (c.isLight) Color(0xFFE4E4E7) else Color(0xFF1F1F23), CircleShape), contentAlignment = Alignment.Center) {
        val img = image
        if (img != null) Image(img, null, Modifier.size(size), contentScale = ContentScale.Crop)
        else Text(user.initials, style = VibeType.system(maxOf(10f, size.value * 0.38f), FontWeight.SemiBold), color = if (c.isLight) tint else Color(0xFF93C5FD))
    }
}

/** Opens a sign-in page in a Custom Tab (the browser's own sign-ins and passkeys are there; the app sees only the redirect). */
fun openInCustomTab(context: Context, url: String) {
    val uri = Uri.parse(url)
    if (uri.scheme != "https" && uri.scheme != "http") return
    val tab = CustomTabsIntent.Builder().setShowTitle(true).build()
    tab.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    tab.launchUrl(context, uri)
}

/** A card of the account and sync panes: 24-dp corners like the iPhone's. */
fun Modifier.accountCard(c: cc.ninevibe.android.ui.HubColors): Modifier =
    this.vibeShadow(VibeShadows.card, c.isLight, ContinuousShape(VibeRadius.group)).clip(ContinuousShape(VibeRadius.group)).background(c.elevated)
        .border(0.6.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), ContinuousShape(VibeRadius.group))

@Composable
fun AccountSectionLabel(text: String) {
    Text(text, style = VibeType.footnote.copy(fontWeight = FontWeight.Medium), color = Hub.colors.muted, modifier = Modifier.padding(horizontal = 8.dp))
}

/** A filled (default) or outlined capsule button. */
@Composable
fun CapsuleButton(
    text: String,
    modifier: Modifier = Modifier,
    filled: Boolean = true,
    height: Dp = 48.dp,
    enabled: Boolean = true,
    icon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    tint: Color? = null,
    fill: Color? = null,
    onClick: () -> Unit,
) {
    val c = Hub.colors
    val bg = fill ?: if (filled) c.foreground else c.background
    val fg = tint ?: if (filled) c.background else c.foreground
    androidx.compose.foundation.layout.Row(
        modifier.height(height).clip(CircleShape).background(if (enabled) bg else bg.copy(alpha = 0.5f))
            .then(if (filled) Modifier else Modifier.border(0.8.dp, c.border.copy(alpha = VibeAlpha.cardBorder(c.isLight)), CircleShape))
            .clickable(enabled = enabled, onClick = onClick).padding(horizontal = 14.dp),
        horizontalArrangement = androidx.compose.foundation.layout.Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) { Icon(icon, null, tint = fg, modifier = Modifier.size(16.dp)); androidx.compose.foundation.layout.Spacer(Modifier.size(8.dp)) }
        Text(text, style = VibeType.system(15.5f, FontWeight.SemiBold), color = fg, maxLines = 1)
    }
}
