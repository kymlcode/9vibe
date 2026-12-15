package cc.ninevibe.android.files

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.Button
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import cc.ninevibe.android.design.ToolsBarIcon
import cc.ninevibe.android.design.ToolsBarText
import cc.ninevibe.android.design.ToolsBorderedButton
import cc.ninevibe.android.design.ToolsLoader
import cc.ninevibe.android.design.ToolsLoaderSize
import cc.ninevibe.android.design.ToolsNavSheet
import cc.ninevibe.android.design.ToolsProminentButton
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.monospaced
import cc.ninevibe.android.design.VibeType.tabular
import cc.ninevibe.android.conversation.ConvSheet
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.FilesModel
import cc.ninevibe.transport.OpenControl
import cc.ninevibe.transport.RemoteFiles
import cc.ninevibe.transport.RemoteText
import cc.ninevibe.transport.TextPreview
import cc.ninevibe.transport.Unavailable
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** What a viewer run holds besides what it shows: the one control of the run that is current, and its job. */
private class ViewerRun { var control = OpenControl(); var job: Job? = null }

/**
 * One file, in a sheet: a text (small ones with one request, big ones downloaded with a progress bar) or a picture. Starts when it
 * appears and stops when it goes away (the download is cancelled and the computer told to stop sending); a file that cannot be
 * shown says why instead of showing nothing. Nothing is written to the phone's storage (the iPhone's `FileTextView`).
 */
@Composable
fun FileViewerSheet(entry: RemoteFiles.Entry, model: FilesModel, onDismiss: () -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val run = remember { ViewerRun() }
    var state by remember { mutableStateOf<FilesModel.ViewState>(FilesModel.ViewState.Loading) }
    var isEditing by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    var saving by remember { mutableStateOf(false) }
    var saveError by remember { mutableStateOf<FilesModel.Failure?>(null) }

    fun start() {
        run.control.leave()                       // an older run for this screen has nobody to show its result to
        run.job?.cancel()
        val mine = OpenControl()
        run.control = mine
        // A file that will be downloaded shows its progress bar and Cancel from the start, not after the first bytes.
        val size = entry.size
        state = if (size != null && (entry.isImage || !entry.canPreview)) FilesModel.ViewState.Downloading(0, size) else FilesModel.ViewState.Loading
        run.job = scope.launch {
            val result = model.load(entry, mine) { received, total ->
                // Called on the wire's thread: the screen's state is only touched on the main one. A late tick of a run that was
                // cancelled, left or replaced is dropped, and only a screen that is still loading or downloading takes progress.
                scope.launch {
                    if (run.control !== mine || mine.request != OpenControl.Request.None) return@launch
                    when (state) {
                        FilesModel.ViewState.Loading, is FilesModel.ViewState.Downloading -> state = FilesModel.ViewState.Downloading(received, total)
                        else -> {}
                    }
                }
            }
            // Only a screen that went away (or was restarted) has no use for the result: a Cancel tap is an answer too.
            if (mine.leftScreen) return@launch
            state = result
        }
    }
    LaunchedEffect(entry.path) { start() }
    DisposableEffect(Unit) { onDispose { run.control.leave(); run.job?.cancel() } }

    fun saveEdits() {
        saving = true
        scope.launch {
            val failure = model.saveText(entry.path, draft)
            saving = false
            if (failure != null) saveError = failure
            else {
                val bytes = draft.toByteArray(Charsets.UTF_8).size
                state = FilesModel.ViewState.Loaded(FilesModel.Content.Text(TextPreview(draft, bytes, bytes)))
                isEditing = false
            }
        }
    }

    val loaded = (state as? FilesModel.ViewState.Loaded)?.content
    ToolsNavSheet(
        entry.name, onDismiss, container = ToolsSystem.sheetBackground(c.isLight),
        leading = { ToolsBarText(stringResource(R.string.ac_done), onDismiss) },
        trailing = {
            if (isEditing) {
                ToolsBarText(stringResource(R.string.cancel), { isEditing = false }, enabled = !saving)
                if (saving) Box(Modifier.heightIn(min = 44.dp).padding(horizontal = 8.dp), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.small) }
                else ToolsBarText(stringResource(R.string.save), ::saveEdits, bold = true)
            } else when (loaded) {
                is FilesModel.Content.Text -> {
                    ToolsBarIcon("square.and.arrow.up", stringResource(R.string.fl_share), { scope.launch { Sharing.shareText(context, entry.name, loaded.preview.text) } })
                    // A text with replacement characters was decoded lossily: saving it would write the damage back, so it is read-only.
                    if (!loaded.preview.isTruncated && !loaded.preview.isLossy) ToolsBarText(stringResource(R.string.fl_edit), { draft = loaded.preview.text; isEditing = true })
                }
                is FilesModel.Content.Image -> {
                    val image = loaded.image as DecodedImage
                    ToolsBarIcon("square.and.arrow.up", stringResource(R.string.fl_share), { scope.launch { Sharing.shareImage(context, entry.name, image.bitmap) } })
                }
                null -> {}
            }
        },
    ) {
        Box(Modifier.weight(1f).fillMaxWidth()) {
            ViewerBody(state, isEditing, draft, { draft = it }, entry, onCancel = { run.control.cancel(); run.job?.cancel() }, onRetry = ::start)
        }
    }
    saveError?.let { failure ->
        AlertDialog(
            onDismissRequest = { saveError = null },
            title = { Text(stringResource(R.string.fl_couldnt_save)) },
            text = { Text(failureText(failure)) },
            confirmButton = { TextButton(onClick = { saveError = null }) { Text(stringResource(R.string.ok)) } },
        )
    }
}

@Composable
private fun ViewerBody(
    state: FilesModel.ViewState, isEditing: Boolean, draft: String, onDraft: (String) -> Unit, entry: RemoteFiles.Entry,
    onCancel: () -> Unit, onRetry: () -> Unit,
) {
    val c = Hub.colors
    val context = LocalContext.current
    val secondary = ToolsSystem.secondaryLabel(c.isLight)
    // The labels of the sheet are the system's primary and secondary colours: black or white, not the theme's foreground.
    val primary = if (c.isLight) Color.Black else Color.White
    when (state) {
        FilesModel.ViewState.Loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.large, primary) }
        is FilesModel.ViewState.Downloading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(Modifier.widthIn(max = 420.dp).fillMaxWidth().padding(28.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                LinearProgressIndicator(progress = { (state.received.toFloat() / maxOf(state.total, 1L)).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth().height(4.dp), color = c.accent, trackColor = ToolsSystem.tertiaryFill(c.isLight))
                Text(stringResource(R.string.fl_of, bytesText(context, state.received), bytesText(context, state.total)), style = VibeType.footnote.tabular(), color = secondary)
                ToolsBorderedButton(stringResource(R.string.cancel), onCancel)
            }
        }
        is FilesModel.ViewState.Loaded -> when (val content = state.content) {
            is FilesModel.Content.Text ->
                if (isEditing) Box(Modifier.fillMaxSize().background(c.background).padding(10.dp)) {
                    BasicTextField(
                        draft, onDraft, textStyle = VibeType.footnote.monospaced().copy(color = c.foreground),
                        cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxSize().testTag("file-editor"),
                    )
                } else TextBody(content.preview)
            is FilesModel.Content.Image -> ImageBody(content.image as DecodedImage, entry.name)
        }
        FilesModel.ViewState.Cancelled -> Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(stringResource(R.string.fl_cancelled), style = VibeType.body, color = secondary)
            Spacer(Modifier.height(14.dp))
            ToolsProminentButton(stringResource(R.string.fl_retry), onRetry)
        }
        is FilesModel.ViewState.Unavail -> Note(
            when (val why = state.why) {
                Unavailable.Binary -> stringResource(R.string.fl_binary)
                Unavailable.NotAFile -> stringResource(R.string.fl_not_a_file)
                is Unavailable.TooLarge -> {
                    val limit = bytesText(context, RemoteFiles.DOWNLOAD_LIMIT)
                    if (why.bytes != null) stringResource(R.string.fl_too_large_sized, bytesText(context, why.bytes!!), limit) else stringResource(R.string.fl_too_large, limit)
                }
            },
        )
        is FilesModel.ViewState.Failed -> Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(failureText(state.failure), style = VibeType.body, color = primary, textAlign = TextAlign.Center)
            Spacer(Modifier.height(14.dp))
            ToolsProminentButton(stringResource(R.string.fl_retry), onRetry)
        }
    }
}

@Composable
private fun Note(text: String) {
    Box(Modifier.fillMaxSize().padding(28.dp), contentAlignment = Alignment.Center) { Text(text, style = VibeType.body, color = ToolsSystem.secondaryLabel(Hub.colors.isLight), textAlign = TextAlign.Center) }
}

/** Plain text in pieces: the pieces are laid out lazily, so half a megabyte does not stall the screen. No markup, no links. */
@Composable
private fun TextBody(preview: TextPreview) {
    val c = Hub.colors
    val context = LocalContext.current
    val secondary = ToolsSystem.secondaryLabel(c.isLight)
    val primary = if (c.isLight) Color.Black else Color.White
    val pieces = remember(preview.text) { RemoteText.textPieces(preview.text) }
    if (preview.text.isEmpty()) {
        Text(stringResource(R.string.fl_empty), style = VibeType.body, color = secondary, modifier = Modifier.padding(16.dp))
        return
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = androidx.compose.foundation.layout.PaddingValues(16.dp)) {
        if (preview.isLossy) item(key = "lossy") {
            Text(stringResource(R.string.fl_lossy), style = VibeType.footnote, color = secondary, modifier = Modifier.padding(bottom = 10.dp))
        }
        if (preview.isTruncated) item(key = "truncated") {
            Text(
                stringResource(R.string.fl_first_of, bytesText(context, preview.shownBytes.toLong()), bytesText(context, preview.totalBytes.toLong())),
                style = VibeType.footnote, color = secondary, modifier = Modifier.padding(bottom = 10.dp),
            )
        }
        itemsIndexed(pieces, key = { index, _ -> index }) { _, piece ->
            SelectionContainer {
                Text(piece.text, style = VibeType.footnote.monospaced(), color = primary, modifier = Modifier.fillMaxWidth())
            }
        }
    }
}

/** A picture, pinch to zoom, double-tap to zoom in and out. */
@Composable
private fun ImageBody(image: DecodedImage, name: String) {
    val c = Hub.colors
    Box(Modifier.fillMaxSize()) {
        ZoomableImage(image, name)
        // `.ultraThinMaterial` in a rounded rectangle of radius 8, 8 inside, 16 from the edges: a translucent fill (no blur on Android).
        if (image.wasShrunk) Text(
            stringResource(R.string.fl_reduced, image.originalWidth, image.originalHeight),
            style = VibeType.caption, color = if (c.isLight) Color.Black else Color.White, textAlign = TextAlign.Center,
            modifier = Modifier.align(Alignment.BottomCenter).padding(16.dp).clip(RoundedCornerShape(VibeRadius.r8)).background(VibeMaterial.color(VibeMaterial.Thickness.UltraThin, c.isLight)).padding(8.dp),
        )
    }
}

@Composable
private fun ZoomableImage(image: DecodedImage, description: String) {
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    val bitmap = remember(image) { image.bitmap.asImageBitmap() }
    BoxWithConstraints(Modifier.fillMaxSize().clipToBounds()) {
        val width = constraints.maxWidth.toFloat()
        val height = constraints.maxHeight.toFloat()
        fun clamp(o: Offset, s: Float): Offset {
            val maxX = width * (s - 1f) / 2f
            val maxY = height * (s - 1f) / 2f
            return Offset(o.x.coerceIn(-maxX, maxX), o.y.coerceIn(-maxY, maxY))
        }
        // Zooming about a point keeps that point of the picture under the fingers.
        fun zoomAbout(point: Offset, target: Float, pan: Offset = Offset.Zero) {
            val next = target.coerceIn(1f, 8f)
            val centre = Offset(width / 2f, height / 2f)
            val about = point - centre
            offset = clamp(about - (about - offset) * (next / scale) + pan, next)
            scale = next
        }
        Image(
            bitmap, description, contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxSize()
                .pointerInput(Unit) {
                    detectTapGestures(onDoubleTap = { tap -> if (scale > 1f) { scale = 1f; offset = Offset.Zero } else zoomAbout(tap, 3f) })
                }
                .pointerInput(Unit) {
                    // Only a pinch, or a drag of a picture that is already zoomed, is taken: a drag at rest belongs to the sheet.
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        do {
                            val event = awaitPointerEvent(PointerEventPass.Main)
                            val consumed = event.changes.any { it.isConsumed }
                            if (!consumed && (event.changes.size > 1 || scale > 1f)) {
                                zoomAbout(event.calculateCentroid(useCurrent = false), scale * event.calculateZoom(), event.calculatePan())
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                        } while (!consumed && event.changes.any { it.pressed })
                    }
                }
                .graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y },
        )
    }
}
