package cc.ninevibe.android.ui

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import cc.ninevibe.android.R
import cc.ninevibe.android.design.VibeIcons
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeType
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeCallback
import com.journeyapps.barcodescanner.BarcodeResult
import com.journeyapps.barcodescanner.BarcodeView
import com.journeyapps.barcodescanner.DefaultDecoderFactory

private enum class CameraState { Checking, Ready, Denied, Unavailable }

/**
 * The iPhone's `QRScannerView`: a full-screen camera with the prompt in a pill at the bottom (no viewfinder frame), "Scan QR code" in an
 * inline title with Cancel at the left. It hands back the text exactly as scanned; with no camera or no permission it says so and the
 * code can still be typed or pasted. [prompt] defaults to the pairing text.
 */
@Composable
fun QrScannerOverlay(onCode: (String) -> Unit, onCancel: () -> Unit, prompt: String = stringResource(R.string.pg_scan_prompt)) {
    val context = LocalContext.current
    val c = Hub.colors
    var state by remember { mutableStateOf(CameraState.Checking) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted -> state = if (granted) CameraState.Ready else CameraState.Denied }
    LaunchedEffect(Unit) {
        state = when {
            !context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) -> CameraState.Unavailable
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED -> CameraState.Ready
            else -> { ask.launch(Manifest.permission.CAMERA); CameraState.Checking }
        }
    }
    BackHandler(onBack = onCancel)
    Dialog(onDismissRequest = onCancel, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(c.background)) {
            when (state) {
                CameraState.Checking -> Box(Modifier.align(Alignment.Center)) { GeometricLoader(28.dp, c.foreground) }
                CameraState.Ready -> {
                    Camera(onCode)
                    Text(
                        prompt,
                        Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 32.dp, start = 24.dp, end = 24.dp)
                            .clip(CircleShape).background(VibeMaterial.color(VibeMaterial.Thickness.Thin, c.isLight)).padding(10.dp),
                        style = VibeType.subheadline, color = c.foreground, textAlign = TextAlign.Center,
                    )
                }
                CameraState.Denied -> Notice(stringResource(R.string.pg_camera_denied))
                CameraState.Unavailable -> Notice(stringResource(R.string.pg_camera_missing))
            }
            // The navigation bar: Cancel at the left, the title in the middle (inline), over the picture.
            Box(Modifier.fillMaxWidth().statusBarsPadding().height(44.dp)) {
                Text(stringResource(R.string.cancel), Modifier.align(Alignment.CenterStart).clickable(onClick = onCancel).padding(horizontal = 16.dp, vertical = 10.dp), style = VibeType.body, color = c.accent)
                Text(stringResource(R.string.pair_scan), Modifier.align(Alignment.Center), style = VibeType.headline, color = if (state == CameraState.Ready) androidx.compose.ui.graphics.Color.White else c.foreground)
            }
        }
    }
}

@Composable
private fun Notice(text: String) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(14.dp, Alignment.CenterVertically)) {
        Icon(requireNotNull(VibeIcons.sf("camera.fill")), null, tint = c.muted, modifier = Modifier.size(40.dp))
        Text(text, style = VibeType.body, color = c.foreground, textAlign = TextAlign.Center)
    }
}

@Composable
private fun Camera(onCode: (String) -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var delivered by remember { mutableStateOf(false) }
    val view = remember {
        BarcodeView(context).apply { decoderFactory = DefaultDecoderFactory(listOf(BarcodeFormat.QR_CODE)) }
    }
    DisposableEffect(owner, view) {
        val callback = object : BarcodeCallback {
            override fun barcodeResult(result: BarcodeResult) {
                val text = result.text ?: return
                if (delivered) return
                delivered = true
                onCode(text)
            }
        }
        view.decodeSingle(callback)
        val observer = LifecycleEventObserver { _, event ->
            when (event) { Lifecycle.Event.ON_RESUME -> view.resume(); Lifecycle.Event.ON_PAUSE -> view.pause(); else -> Unit }
        }
        owner.lifecycle.addObserver(observer)
        if (owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) view.resume()
        onDispose { owner.lifecycle.removeObserver(observer); view.pause() }
    }
    AndroidView({ view }, Modifier.fillMaxSize())
}
