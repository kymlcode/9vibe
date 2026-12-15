package cc.ninevibe.android.conversation

import cc.ninevibe.android.design.ContinuousShape
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.animation.core.animateFloat
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.design.VibeMaterial
import cc.ninevibe.android.design.VibeShadowSpec
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.tabular
import cc.ninevibe.android.design.vibeShadow
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.AutoFixHigh
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.FormatQuote
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Keyboard
import androidx.compose.material.icons.filled.PanTool
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.conversation.ApprovalDecision
import cc.ninevibe.conversation.ChatCitation
import cc.ninevibe.conversation.ComposerTriggerDetector
import cc.ninevibe.conversation.ConversationModel
import cc.ninevibe.conversation.InlineMention
import cc.ninevibe.conversation.RemoteSkill
import cc.ninevibe.conversation.SlashCommand
import cc.ninevibe.conversation.agentBrand
import cc.ninevibe.conversation.answer
import cc.ninevibe.conversation.canAllowAlways
import cc.ninevibe.conversation.prettyModelName
import cc.ninevibe.conversation.refreshModelCatalog
import cc.ninevibe.conversation.send
import cc.ninevibe.conversation.sendKey
import cc.ninevibe.conversation.sendPrompt
import cc.ninevibe.conversation.stopTurn
import cc.ninevibe.conversation.switchModel
import cc.ninevibe.conversation.switchProvider
import cc.ninevibe.transport.RemoteAI
import cc.ninevibe.transport.RemoteFiles
import cc.ninevibe.transport.TerminalSession
import cc.ninevibe.transport.TerminalSession.AgentStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val Orange = Color(0xFFFF9500)
private val SendBlue = Color(0xFF4673FF)
private val StopRed = Color(0xFFF15757)

/** A file or picture waiting to be sent with the next prompt. */
class PendingAttachment(val filename: String, val mimeType: String, val data: ByteArray, val thumbnail: Bitmap?) {
    val id = java.util.UUID.randomUUID().toString()
}

/** One entry of the @ / # / "/" drawer. */
private sealed class DrawerItem {
    data class File(val path: String, val isDir: Boolean) : DrawerItem()
    data class Skill(val skill: RemoteSkill) : DrawerItem()
    data class Command(val command: SlashCommand) : DrawerItem()
}

private class CitationDraft(val editingId: String?, val entryId: String, val blockIndex: Int, val selection: Selection, val initialComment: String)

/**
 * One terminal shown as a conversation (the iPhone's `IOSConversationView`): the timeline, the approval banner and the composer
 * with attachments, citations, the @ / # / "/" drawer and the model picker.
 */
@Composable
fun ConversationScreen(session: ComputerSession, terminalId: String, onSwitchToCli: () -> Unit, modifier: Modifier = Modifier, compact: Boolean = false) {
    val c = Hub.colors
    val state = remember(terminalId, session) { session.conversation(terminalId) }
    @Suppress("UNUSED_EXPRESSION") state.tick
    val conv = state.model
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current

    var notice by remember { mutableStateOf<String?>(null) }
    var sendError by remember { mutableStateOf<String?>(null) }
    var optimisticWorking by remember { mutableStateOf(false) }
    var stoppingPending by remember { mutableStateOf(false) }
    var uploading by remember { mutableStateOf(false) }
    var switching by remember { mutableStateOf(false) }
    var showModelPicker by remember { mutableStateOf(false) }
    var showQuickKeys by rememberSaveable { mutableStateOf(false) }
    var citationDraft by remember { mutableStateOf<CitationDraft?>(null) }
    var skillPreview by remember { mutableStateOf<String?>(null) }
    var previewFile by remember { mutableStateOf<cc.ninevibe.transport.RemoteFiles.Entry?>(null) }
    val fileViewerModel = remember(session) { cc.ninevibe.transport.FilesModel(session.files, cc.ninevibe.android.files.ImageDecoding::decode) }
    var lightbox by remember { mutableStateOf<Bitmap?>(null) }
    var skills by remember { mutableStateOf<List<RemoteSkill>>(emptyList()) }
    val attachments = remember { mutableStateListOf<PendingAttachment>() }
    var dismissedTrigger by remember { mutableStateOf<IntRange?>(null) }
    var fileHits by remember { mutableStateOf<List<RemoteFiles.FileSearchHit>>(emptyList()) }
    var fileLoading by remember { mutableStateOf(false) }
    var fileJob by remember { mutableStateOf<Job?>(null) }
    var tfv by remember { mutableStateOf(TextFieldValue(conv.draft, TextRange(conv.draft.length))) }
    LaunchedEffect(conv.draft) { if (tfv.text != conv.draft) tfv = TextFieldValue(conv.draft, TextRange(conv.draft.length)) }

    val status = conv.status
    val isWorking = conv.isTurnRunning || status?.state == AgentStatus.State.Working
    val isBlocked = conv.activePermission != null || status?.state == AgentStatus.State.Blocked
    val isRunningOrPending = isWorking || optimisticWorking || conv.pendingPrompts.isNotEmpty()
    val brand = conv.agentBrand
    val workspaceRoot = conv.summary?.cwd ?: conv.summary?.workspacePath
    LaunchedEffect(isWorking, conv.pendingPrompts.size) { if (!isWorking && conv.pendingPrompts.isEmpty()) optimisticWorking = false }

    fun flash(message: String) { notice = message; scope.launch { delay(2400); if (notice == message) notice = null } }

    DisposableEffect(conv) {
        conv.startLive()
        onDispose { conv.stopLive() }
    }
    LaunchedEffect(conv, session.phase) {
        conv.refreshModelCatalog(false)
        skills = session.remoteSkills(workspaceRoot)
    }

    // pickers
    fun addAttachment(name: String, mime: String, data: ByteArray) {
        val thumb = if (mime.startsWith("image/")) decodeThumb(data) else null
        attachments.add(PendingAttachment(name, mime, data, thumb))
    }
    val tooBig = stringResource(R.string.cv_attachment_too_big)
    fun readUri(uri: Uri, fallbackName: String) {
        scope.launch {
            val picked = withContext(Dispatchers.IO) { readAttachment(ctx, uri, fallbackName) }
            when {
                picked == null -> {}
                picked.data.size > TerminalSession.MAX_ATTACHMENT_BYTES -> sendError = tooBig
                else -> addAttachment(picked.name, picked.mime, picked.data)
            }
        }
    }
    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris -> uris.forEach { readUri(it, "photo-${System.currentTimeMillis() / 1000}.png") } }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris -> uris.forEach { readUri(it, "file") } }
    var attachMenu by remember { mutableStateOf(false) }

    // drawer
    val trigger = remember(tfv.text, tfv.selection) { ComposerTriggerDetector.detect(tfv.text, tfv.selection.end) }
        .takeIf { it == null || dismissedTrigger != it.start..it.end }
    LaunchedEffect(trigger?.kind, trigger?.query, workspaceRoot) {
        val t = trigger ?: run { fileJob?.cancel(); fileHits = emptyList(); fileLoading = false; return@LaunchedEffect }
        if (t.kind == ComposerTriggerDetector.Kind.File) {
            fileJob?.cancel(); fileLoading = true
            delay(80)
            val q = t.query.trim()
            val root = workspaceRoot
            val found = if (root != null && q.length >= 2) runCatching { session.files.searchFiles(root, q) }.getOrNull().orEmpty() else emptyList()
            if (found.isNotEmpty()) fileHits = found.take(25)
            else {
                val listing = runCatching { session.files.list(root) }.getOrNull()
                fileHits = listing?.entries.orEmpty().filter { q.isEmpty() || it.name.contains(q, ignoreCase = true) }
                    .map { RemoteFiles.FileSearchHit(it.name, it.path, it.name, it.kind, it.size) }.take(25)
            }
            fileLoading = false
        } else if (t.kind == ComposerTriggerDetector.Kind.Skill && skills.isEmpty()) {
            skills = session.remoteSkills(workspaceRoot)
        }
    }
    val drawerItems: List<DrawerItem> = when (trigger?.kind) {
        ComposerTriggerDetector.Kind.File -> fileHits.take(24).map { DrawerItem.File(it.relativePath, it.kind == RemoteFiles.Kind.Folder) }
        ComposerTriggerDetector.Kind.Skill -> {
            val q = trigger.query.trim()
            skills.filter { q.isEmpty() || it.name.contains(q, true) || it.description.contains(q, true) }.take(24).map { DrawerItem.Skill(it) }
        }
        ComposerTriggerDetector.Kind.Command -> {
            val q = trigger.query.trim().lowercase()
            SlashCommand.catalog(brand).filter { q.isEmpty() || it.id.lowercase().contains(q) || it.description.lowercase().contains(q) }.map { DrawerItem.Command(it) }
        }
        null -> emptyList()
    }

    fun setDraft(text: String, cursor: Int = text.length) { conv.draft = text; tfv = TextFieldValue(text, TextRange(cursor.coerceIn(0, text.length))) }
    fun replaceRange(start: Int, end: Int, with: String) {
        val s = start.coerceIn(0, tfv.text.length); val e = end.coerceIn(s, tfv.text.length)
        setDraft(tfv.text.replaceRange(s, e, with), s + with.length)
    }
    fun applyDrawer(item: DrawerItem) {
        val t = trigger ?: return
        when (item) {
            is DrawerItem.Command -> if (item.command.command == "/model") { replaceRange(t.start, t.end, ""); showModelPicker = true } else replaceRange(t.start, t.end, "${item.command.command} ")
            is DrawerItem.File -> replaceRange(t.start, t.end, "@${item.path} ")
            is DrawerItem.Skill -> replaceRange(t.start, t.end, "#${item.skill.name} ")
        }
    }
    fun findSkill(name: String): RemoteSkill? {
        val target = name.trim().takeIf { it.isNotEmpty() } ?: return null
        skills.firstOrNull { it.name.equals(target, true) }?.let { return it }
        val norm = target.lowercase().replace('_', '-')
        return skills.firstOrNull { s ->
            val dir = s.path.substringBeforeLast('/', "").substringAfterLast('/')
            dir.equals(target, true) || s.name.lowercase().replace('_', '-') == norm || dir.lowercase().replace('_', '-') == norm
        }
    }

    // sending
    val canSend = tfv.text.isNotBlank() || attachments.isNotEmpty() || conv.citations.isNotEmpty()
    fun sendCurrentDraft() {
        val trimmed = tfv.text.trim()
        val files = attachments.toList()
        val cites = conv.citations.toList()
        if (trimmed.isEmpty() && files.isEmpty() && cites.isEmpty()) return
        if (trimmed.lowercase() == "/model" && files.isEmpty() && cites.isEmpty()) { setDraft(""); showModelPicker = true; return }
        stoppingPending = false; sendError = null
        var body = trimmed
        val notes = ArrayList<String>()
        val seen = HashSet<String>()
        for (m in InlineMention.extract(body)) {
            if (m.kind != InlineMention.Kind.Skill || !seen.add(m.value.lowercase())) continue
            findSkill(m.value)?.let { notes.add("Use skill \"${it.name}\" (read and follow instructions in ${it.path}).") }
        }
        if (notes.isNotEmpty()) body += "\n\n" + notes.joinToString("\n")
        val outgoing = ChatCitation.composePrompt(cites, body)
        val wire = files.map { RemoteAI.Attachment(it.filename, it.mimeType, it.data) }
        setDraft(""); attachments.clear(); conv.citations = emptyList()
        val lower = trimmed.lowercase()
        val isMeta = lower == "/status" || lower == "/doctor" || lower == "/clear" || lower == "/plan" || lower.startsWith("/model ")
        if (!isMeta) optimisticWorking = true
        if (wire.isNotEmpty()) uploading = true
        scope.launch {
            try {
                conv.sendPrompt(outgoing, attachments = wire)
                if (isMeta) optimisticWorking = false
            } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) {
                optimisticWorking = false
                sendError = e.message ?: ctx.getString(R.string.cv_error_generic)
                if (trimmed.isNotEmpty() && conv.draft.isEmpty()) setDraft(trimmed)
                if (files.isNotEmpty()) attachments.addAll(files)
                if (cites.isNotEmpty()) conv.citations = cites
            } finally { uploading = false }
        }
    }
    val stoppedText = stringResource(R.string.cv_stopped)
    val interruptFailed = stringResource(R.string.cv_could_not_interrupt)
    fun stop() {
        if (stoppingPending) return
        stoppingPending = true; optimisticWorking = false
        scope.launch {
            try { conv.stopTurn(); flash(stoppedText); sendError = null } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { sendError = interruptFailed }
            stoppingPending = false
        }
    }

    // timeline scroll
    val listState = rememberLazyListState()
    var follows by remember { mutableStateOf(true) }
    LaunchedEffect(listState) {
        snapshotFlow { listState.isScrollInProgress to listState.canScrollForward }.collect { (moving, canForward) ->
            if (moving && canForward) follows = false else if (!canForward) follows = true
        }
    }
    val entries = conv.timelineEntries
    val lastLen = conv.items.lastOrNull()?.text?.length ?: 0
    val extraRows = (if (conv.hasMoreHistory || conv.isLoadingEarlier || conv.truncated) 1 else 0)
    val rowCount = extraRows + entries.size + conv.pendingPrompts.size + (if (isRunningOrPending) 1 else 0) + 1
    var scrollNonce by remember { mutableStateOf(0) }
    /** A tapped citation chip: the entry to bring to the middle and flash (nonce 0 = none). */
    var highlight by remember { mutableStateOf<Pair<String, Int>?>(null) }
    var highlightCounter by remember { mutableStateOf(0) }
    val jumpToCitation: (ChatCitation) -> Unit = { cit ->
        follows = false
        highlight = cit.entryID to ++highlightCounter
        val index = entries.indexOfFirst { it.id == cit.entryID }
        if (index >= 0) scope.launch { listState.animateScrollToItem(extraRows + index, -(listState.layoutInfo.viewportSize.height / 3)) }
    }
    LaunchedEffect(entries.size, lastLen, rowCount, conv.layoutResetNonce, scrollNonce, isWorking) {
        if (follows && rowCount > 0) listState.scrollToItem(rowCount - 1)
    }
    val atTop by remember { derivedStateOf { listState.firstVisibleItemIndex == 0 } }
    LaunchedEffect(atTop, follows, conv.hasMoreHistory) {
        if (atTop && !follows && conv.hasMoreHistory && !conv.isLoadingEarlier) conv.loadEarlierHistory()
    }
    val showScrollToEnd = !follows && conv.hasConversation

    val cwdLabel = workspaceRoot
    val hPad = if (compact) 8.dp else 12.dp
    CompositionLocalProvider(LocalConversationCompact provides compact) {
    Column(modifier.fillMaxSize().background(c.background).imePadding()) {
        // conversationDisplayStage: the folder bar (not in a canvas window), then the timeline with the scroll-to-end pill over it
        if (!compact && !cwdLabel.isNullOrEmpty()) CwdBar(cwdLabel, conv.isRefreshing) {
            scope.launch {
                conv.forceRefresh()
                skills = session.remoteSkills(workspaceRoot)
                flash(ctx.getString(R.string.cv_refreshed))
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                Modifier.fillMaxSize(), state = listState,
                contentPadding = androidx.compose.foundation.layout.PaddingValues(start = if (compact) 10.dp else 14.dp, end = if (compact) 10.dp else 14.dp, top = if (compact) 8.dp else 12.dp, bottom = 6.dp),
                verticalArrangement = Arrangement.spacedBy(if (compact) 10.dp else 13.dp),
            ) {
                if (conv.hasMoreHistory || conv.isLoadingEarlier) item(key = "older") {
                    Row(Modifier.fillMaxWidth().clickable(enabled = !conv.isLoadingEarlier) { scope.launch { follows = false; conv.loadEarlierHistory() } }.padding(vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
                        if (conv.isLoadingEarlier) { GeometricLoader(10.dp, c.foreground); Text(stringResource(R.string.cv_loading_earlier), style = VibeType.caption, color = c.muted) }
                        else { SfIcon("arrow.up.circle", 11.5f, c.muted); Text(stringResource(R.string.cv_load_earlier), style = VibeType.caption, color = c.muted) }
                        if (conv.totalCount > conv.items.size) Text("· ${conv.items.size}/${conv.totalCount}", style = VibeType.caption.tabular(), color = c.muted)
                    }
                } else if (conv.truncated) item(key = "truncated") {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        SfIcon("info.circle", 11f, c.muted)
                        Text(stringResource(R.string.cv_showing_latest, conv.items.size, conv.totalCount), style = VibeType.caption2, color = c.muted)
                    }
                }
                val load = conv.load
                when {
                    load is ConversationModel.Load.Loading && conv.allItems.isEmpty() -> item(key = "loading") {
                        Column(Modifier.fillMaxWidth().heightIn(min = 180.dp).padding(vertical = 32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterVertically)) {
                            GeometricLoader(17.dp, c.foreground)
                            Text(stringResource(R.string.cv_loading_conversation), style = VibeType.subheadline, color = c.muted, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                        }
                    }
                    load is ConversationModel.Load.Failed && conv.allItems.isEmpty() -> item(key = "failed") {
                        Column(Modifier.fillMaxWidth().padding(top = 56.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            SfIcon("exclamationmark.triangle", 22f, c.muted)
                            Text(stringResource(R.string.cv_load_failed), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.foreground)
                            Text(load.message, style = VibeType.caption, color = c.muted, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            // .borderedProminent, tint accent, .small
                            Box(Modifier.height(28.dp).clip(CircleShape).background(c.accent).clickable { scope.launch { conv.retry() } }.padding(horizontal = 12.dp), contentAlignment = Alignment.Center) {
                                Text(stringResource(R.string.cv_retry), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
                            }
                        }
                    }
                    !conv.hasConversation && conv.pendingPrompts.isEmpty() -> item(key = "empty") { EmptyConversation(brand, onSwitchToCli) }
                    else -> {
                        items(entries, key = { it.id }) { entry ->
                            TimelineEntryView(entry, onCite = { pick -> citationDraft = CitationDraft(null, pick.entryId, pick.blockIndex, pick.selection, "") },
                                highlight = highlight?.takeIf { it.first == entry.id }?.second ?: 0)
                        }
                        items(conv.pendingPrompts.size, key = { "pending-$it" }) { i -> UserBubble(conv.pendingPrompts[i], pending = true, onCite = null) }
                        if (isRunningOrPending) item(key = "working") { WorkingRow(status?.message, status?.since) }
                    }
                }
                item(key = "bottom") { Spacer(Modifier.height(12.dp)) }
            }
            if (showScrollToEnd && trigger == null) {
                // HStack(spacing: 5) { chevron.down, "Scroll to end", "· Working" } in a capsule, 10 pt above the composer
                val pill = CircleShape
                Row(
                    Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp).vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.12f), Color.Black.copy(alpha = 0.36f), 8.dp, y = 2.dp), c.isLight, pill)
                        .clip(pill).background(c.elevated.copy(alpha = 0.95f)).border(0.9.dp, c.border, pill).clickable { follows = true; scrollNonce++ }.padding(horizontal = 12.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    SfIcon("chevron.down", 11f, c.foreground)
                    Text(stringResource(R.string.cv_scroll_end_label), style = sysFont(12f, FontWeight.Medium), color = c.foreground)
                    if (isRunningOrPending) Text("· ${stringResource(R.string.cv_working_short)}", style = sysFont(11.5f), color = c.muted)
                }
            }
        }

        // Docked bottom stack: approval banner, the @ # / drawer, the notice strip, the composer; a fade from clear to the background behind it
        Column(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(c.background.copy(alpha = 0f), c.background.copy(alpha = 0.86f), c.background))).padding(top = 6.dp)) {
            if (isBlocked) ApprovalBanner(conv, status, onSwitchToCli, Modifier.padding(start = hPad, end = hPad, bottom = 6.dp))
            if (trigger != null) CommandDrawer(trigger.kind, drawerItems, fileLoading, onDismiss = { dismissedTrigger = trigger.start..trigger.end }, onPick = ::applyDrawer, Modifier.padding(start = hPad, end = hPad, bottom = 6.dp))
            NoticeBanner(sendError, notice)
            Composer(
                conv = conv, tfv = tfv, onValue = { tfv = it; conv.draft = it.text },
                attachments = attachments, onRemoveAttachment = { attachments.remove(it) }, skills = skills, brand = brand, isBlocked = isBlocked, isRunningOrPending = isRunningOrPending, canSend = canSend,
                uploading = uploading, switching = switching, stoppingPending = stoppingPending, showQuickKeys = showQuickKeys, attachMenu = attachMenu,
                onAttachMenu = { attachMenu = it },
                onPhoto = { photoPicker.launch("image/*") }, onFile = { filePicker.launch("*/*") },
                onPaste = { scope.launch { pasteImage(ctx)?.let { p -> if (p.data.size > TerminalSession.MAX_ATTACHMENT_BYTES) sendError = tooBig else addAttachment(p.name, p.mime, p.data) } } },
                onOpenModelPicker = { showModelPicker = true }, onSend = ::sendCurrentDraft, onStop = ::stop,
                onLightbox = { lightbox = it }, onSkill = { skillPreview = it },
                onOpenFile = { raw -> resolveWorkspacePath(raw, workspaceRoot).takeIf { it.isNotBlank() }?.let { path -> previewFile = cc.ninevibe.transport.RemoteFiles.Entry(leafName(path), path, cc.ninevibe.transport.RemoteFiles.Kind.File, 1024L, null) } },
                onJumpToCitation = jumpToCitation,
                onEditCitation = { cit -> citationDraft = CitationDraft(cit.id, cit.entryID, cit.blockIndex, Selection(cit.quotedText, cit.rangeLocation, cit.rangeLength, cit.prefixContext, cit.suffixContext), cit.comment) },
                onRemoveMention = { m -> val t = tfv.text; var e = m.start + m.length; if (e < t.length && t[e] == ' ') e++; replaceRange(m.start, e, "") },
                onKey = { bytes -> runCatching { conv.sendKey(bytes) } },
            )
        }
    }
    }

    if (showModelPicker) ModelPickerSheet(
        conv = conv, brand = brand, showQuickKeys = showQuickKeys, onToggleQuickKeys = { showQuickKeys = !showQuickKeys },
        onRefresh = { scope.launch { conv.refreshModelCatalog(true); skills = session.remoteSkills(workspaceRoot) } },
        onDismiss = { showModelPicker = false }, isTurnRunning = isRunningOrPending,
        onApplyModel = { opt ->
            switching = true; sendError = null
            scope.launch {
                try {
                    val cross = !opt.engine.equals(activeEngineOf(conv), true)
                    val supported = opt.efforts
                    val cur = effectiveEffortOf(conv, brand)
                    val target = if (supported.isEmpty()) "" else if (supported.any { it.equals(cur, true) }) cur else opt.defaultEffort.ifEmpty { supported.first() }
                    if (cross) { conv.switchProvider(opt.engine, opt.id, target); flash("${AgentBrandName(opt.engine)} · ${opt.name}") }
                    else { conv.switchModel(opt.id, target); flash(ctx.getString(R.string.cv_model_to, opt.name)) }
                } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { sendError = e.message }
                switching = false
            }
        },
        onApplyEffort = { e ->
            switching = true; sendError = null
            scope.launch {
                try { conv.switchModel(null, e); flash(ctx.getString(R.string.cv_effort_to, RemoteAI.effortDisplayLabel(e, activeEngineOf(conv)))) }
                catch (x: kotlinx.coroutines.CancellationException) { throw x } catch (x: Exception) { sendError = x.message }
                switching = false
            }
        },
        onApplyCustom = { slug, engine ->
            switching = true; sendError = null
            scope.launch {
                try {
                    if (!engine.equals(activeEngineOf(conv), true)) { conv.switchProvider(engine, slug); flash("${AgentBrandName(engine)} · ${prettyModelName(slug)}") }
                    else { conv.switchModel(slug); flash(ctx.getString(R.string.cv_model_to, prettyModelName(slug))) }
                } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { sendError = e.message }
                switching = false
            }
        },
    )
    citationDraft?.let { d ->
        CitationEditorSheet(d.selection.text, d.initialComment, onDismiss = { citationDraft = null }, isEditing = d.editingId != null) { quote, comment ->
            val existing = d.editingId
            val cleanQuote = quote.trim()
            val cleanComment = comment.trim()
            if (cleanQuote.isEmpty()) { citationDraft = null; return@CitationEditorSheet }
            val edited = cleanQuote != d.selection.text
            val updated = ChatCitation(
                id = existing ?: java.util.UUID.randomUUID().toString(), entryID = d.entryId, blockIndex = d.blockIndex, quotedText = if (existing != null) d.selection.text else cleanQuote,
                prefixContext = d.selection.prefix, suffixContext = d.selection.suffix, rangeLocation = d.selection.start, rangeLength = if (edited && existing == null) cleanQuote.length else d.selection.length, comment = cleanComment,
            )
            conv.citations = if (existing != null) conv.citations.map { if (it.id == existing) updated else it } else conv.citations + updated
            citationDraft = null
        }
    }
    skillPreview?.let { name ->
        SkillPreviewSheet(name, findSkill(name), onDismiss = { skillPreview = null }, onViewInstructions = { path ->
            skillPreview = null
            previewFile = cc.ninevibe.transport.RemoteFiles.Entry(leafName(path), path, cc.ninevibe.transport.RemoteFiles.Kind.File, 1024L, null)
        })
    }
    previewFile?.let { entry -> cc.ninevibe.android.files.FileViewerSheet(entry, fileViewerModel, onDismiss = { previewFile = null }) }
    lightbox?.let { bmp -> ImageLightbox(bmp) { lightbox = null } }
}

private fun AgentBrandName(engine: String) = cc.ninevibe.conversation.AgentBrand.from(engine).displayName

internal fun activeEngineOf(conv: ConversationModel, brand: cc.ninevibe.conversation.AgentBrand = conv.agentBrand): String = conv.engineId ?: brand.engineId ?: "claude"

@Composable
private fun CwdBar(folder: String, refreshing: Boolean, onRefresh: () -> Unit) {
    val c = Hub.colors
    // HStack(spacing: 6) { folder icon, path (head-truncated), Spacer(4), refresh 28x24 }.padding(h 12, v 4), a 0.5 rule under it
    Column(Modifier.fillMaxWidth().background(c.background)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            SfIcon("folder", 10.5f, c.muted)
            Spacer(Modifier.width(6.dp))
            Text(folder, style = sysFont(11f, mono = true), color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis, modifier = Modifier.weight(1f, fill = false))
            Spacer(Modifier.weight(1f).widthIn(min = 4.dp))
            val spin = androidx.compose.animation.core.rememberInfiniteTransition(label = "refresh").animateFloat(0f, 360f, androidx.compose.animation.core.infiniteRepeatable(androidx.compose.animation.core.tween(900, easing = androidx.compose.animation.core.LinearEasing)), label = "spin")
            Box(Modifier.size(width = 28.dp, height = 24.dp).clickable(enabled = !refreshing, onClick = onRefresh), contentAlignment = Alignment.Center) {
                Box(Modifier.graphicsLayer { rotationZ = if (refreshing) spin.value else 0f }) {
                    SfIcon("arrow.clockwise", 11.5f, if (refreshing) c.accent else c.muted, description = stringResource(R.string.cv_refresh))
                }
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border.copy(alpha = 0.6f)))
    }
}

@Composable
private fun EmptyConversation(brand: cc.ninevibe.conversation.AgentBrand, onSwitchToCli: () -> Unit) {
    val c = Hub.colors
    val shell = brand == cc.ninevibe.conversation.AgentBrand.Terminal
    val compact = LocalConversationCompact.current
    Column(Modifier.fillMaxWidth().padding(top = if (compact) 28.dp else 54.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        AgentIcon(brand, 34.dp)
        Text(stringResource(if (shell) R.string.cv_plain_terminal else R.string.cv_waiting_first), style = VibeType.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.foreground)
        Text(stringResource(if (shell) R.string.cvp_plain_terminal_hint else R.string.cv_waiting_first_hint), style = VibeType.caption, color = c.muted, modifier = Modifier.padding(horizontal = 16.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        // Button { Label("Open Terminal", systemImage: "terminal") } .bordered .controlSize(.small)
        BorderedButton(onClick = onSwitchToCli) {
            SfIcon("terminal", 12f, c.accent)
            Spacer(Modifier.width(4.dp))
            Text(stringResource(R.string.cv_open_terminal), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = c.accent)
        }
    }
}

/** SwiftUI's `.buttonStyle(.bordered)` at `.controlSize(.small)`: a capsule 28 pt high with the tint at 15 percent behind a label in the tint. */
@Composable
private fun BorderedButton(tint: Color = Hub.colors.accent, onClick: () -> Unit, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    Row(
        Modifier.height(28.dp).clip(CircleShape).background(tint.copy(alpha = 0.15f)).clickable(onClick = onClick).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically, content = content,
    )
}

@Composable
private fun ApprovalBanner(conv: ConversationModel, status: AgentStatus?, onSwitchToCli: () -> Unit, modifier: Modifier = Modifier) {
    val c = Hub.colors
    val orange = ConvColors.orange
    val msg = conv.activePermission?.summary ?: status?.message ?: stringResource(R.string.cv_agent_waiting)
    val shape = ContinuousShape(12.dp)
    Column(modifier.fillMaxWidth().clip(shape).background(orange.copy(alpha = 0.12f)).border(1.dp, orange.copy(alpha = 0.32f), shape).padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon("hand.raised.fill", 17f, orange)
            Text(msg, style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 3, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            // borderedProminent, tint orange
            Row(
                Modifier.height(28.dp).clip(CircleShape).background(orange).clickable { runCatching { conv.answer(ApprovalDecision.AllowOnce) } }.padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SfIcon("checkmark", 12f, Color.White)
                Spacer(Modifier.width(4.dp))
                Text(stringResource(R.string.cv_allow), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
            }
            if (conv.canAllowAlways) BorderedButton(onClick = { runCatching { conv.answer(ApprovalDecision.AllowAlways) } }) {
                Text(stringResource(R.string.cv_always), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = c.accent)
            }
            val red = ConvColors.red
            BorderedButton(tint = red, onClick = { runCatching { conv.answer(ApprovalDecision.Deny) } }) {
                Text(stringResource(R.string.cv_deny), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = red)
            }
            Spacer(Modifier.weight(1f))
            BorderedButton(onClick = onSwitchToCli) { SfIcon("terminal", 12f, c.accent, description = stringResource(R.string.cvp_switch_to_cli)) }
        }
    }
}

/** `t3DockedNoticeBanner`: a strip with rounded top corners that sits on the composer; the error is red, the note is muted over a blue check. */
@Composable
private fun NoticeBanner(error: String?, notice: String?) {
    val c = Hub.colors
    if (error == null && notice == null) return
    val compact = LocalConversationCompact.current
    val shape = androidx.compose.foundation.shape.RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp)
    val hairline = if (c.isLight) Color.Black.copy(alpha = 0.08f) else Color.White.copy(alpha = 0.08f)
    Row(
        Modifier.fillMaxWidth().padding(horizontal = if (compact) 20.dp else 26.dp).clip(shape).background(c.elevated.copy(alpha = 0.95f)).border(0.8.dp, hairline, shape).padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (error != null) {
            SfIcon("exclamationmark.triangle.fill", 11f, ConvColors.destructiveRed)
            Text(error, style = sysFont(12f), color = ConvColors.destructiveRed, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        } else {
            SfIcon("checkmark.circle.fill", 11f, ConvColors.primaryBlue)
            Text(notice!!, style = sysFont(12f), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        }
    }
}

@Composable
private fun CommandDrawer(kind: ComposerTriggerDetector.Kind, items: List<DrawerItem>, loading: Boolean, onDismiss: () -> Unit, onPick: (DrawerItem) -> Unit, modifier: Modifier = Modifier) {
    val c = Hub.colors
    val shape = ContinuousShape(14.dp)
    Column(modifier.fillMaxWidth().vibeShadow(VibeShadowSpec(Color.Black.copy(alpha = 0.12f), Color.Black.copy(alpha = 0.35f), 12.dp, y = (-2).dp), c.isLight, shape).clip(shape).background(c.elevated).border(1.dp, c.border, shape)) {
        Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon(when (kind) { ComposerTriggerDetector.Kind.File -> "doc.text.magnifyingglass"; ComposerTriggerDetector.Kind.Skill -> "wand.and.stars"; else -> "command" }, 11f, c.muted)
            Text(stringResource(when (kind) { ComposerTriggerDetector.Kind.File -> R.string.cv_drawer_files; ComposerTriggerDetector.Kind.Skill -> R.string.cv_drawer_skills; else -> R.string.cv_drawer_commands }), style = VibeType.caption.copy(fontWeight = FontWeight.SemiBold), color = c.muted, modifier = Modifier.weight(1f))
            Box(Modifier.size(22.dp).clickable(onClick = onDismiss), contentAlignment = Alignment.Center) { SfIcon("xmark", 10f, c.muted, description = stringResource(R.string.close)) }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(c.border))
        if (items.isEmpty()) {
            Row(Modifier.padding(horizontal = 12.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (kind == ComposerTriggerDetector.Kind.File && loading) { GeometricLoader(10.dp, c.foreground); Text(stringResource(R.string.cv_searching_files), style = VibeType.caption, color = c.muted) }
                else Text(stringResource(when (kind) { ComposerTriggerDetector.Kind.File -> R.string.cv_no_files; ComposerTriggerDetector.Kind.Skill -> R.string.cv_no_skills; else -> R.string.cv_no_commands }), style = VibeType.caption, color = c.muted)
            }
        } else {
            LazyColumn(Modifier.heightIn(max = 200.dp), contentPadding = androidx.compose.foundation.layout.PaddingValues(6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                items(items) { item -> DrawerRow(item) { onPick(item) } }
            }
        }
    }
}

/** `fileSymbol(for:)`: the symbol the drawer shows for a file by its extension. */
private fun fileSymbol(path: String) = when (path.substringAfterLast('.', "").lowercase()) {
    "swift" -> "swift"
    "ts", "tsx", "js", "jsx", "mjs" -> "curlybraces"
    "json", "toml", "yaml", "yml" -> "doc.badge.gearshape"
    "md" -> "doc.richtext"
    "png", "jpg", "jpeg", "gif", "webp", "heic" -> "photo"
    else -> "doc.text"
}

@Composable
private fun DrawerRow(item: DrawerItem, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 9.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        when (item) {
            is DrawerItem.File -> {
                Box(Modifier.width(16.dp), contentAlignment = Alignment.Center) {
                    // "swift" is Swift's logo, an Apple brand glyph: the plain document stands in
                    val symbol = if (item.isDir) "folder.fill" else fileSymbol(item.path).let { if (it == "swift") "doc.text" else it }
                    SfIcon(symbol, 12.5f, if (item.isDir) c.accent else c.muted)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(item.path.substringAfterLast('/'), style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    val dir = item.path.substringBeforeLast('/', "")
                    if (dir.isNotEmpty() && dir != ".") Text(dir, style = VibeType.caption2, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                }
            }
            is DrawerItem.Skill -> {
                Box(Modifier.width(16.dp), contentAlignment = Alignment.Center) { SfIcon("wand.and.stars", 12f, ConvColors.purple) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text("#${item.skill.name}", style = VibeType.subheadline.copy(fontWeight = FontWeight.Medium), color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (item.skill.description.isNotEmpty()) Text(item.skill.description, style = VibeType.caption2, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Text(item.skill.source.label, style = sysFont(9.5f, FontWeight.Medium), color = c.muted, modifier = Modifier.clip(CircleShape).background(c.foreground.copy(alpha = 0.08f)).padding(horizontal = 6.dp, vertical = 2.dp))
            }
            is DrawerItem.Command -> {
                Box(Modifier.width(16.dp), contentAlignment = Alignment.Center) { SfIcon("terminal", 11.5f, c.muted) }
                Text(item.command.command, style = sysFont(13f, FontWeight.Medium, mono = true), color = c.foreground)
                Text(item.command.description, style = VibeType.caption, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            }
        }
    }
}

@Composable
private fun Composer(
    conv: ConversationModel, tfv: TextFieldValue, onValue: (TextFieldValue) -> Unit, attachments: List<PendingAttachment>, onRemoveAttachment: (PendingAttachment) -> Unit, skills: List<RemoteSkill>,
    brand: cc.ninevibe.conversation.AgentBrand, isBlocked: Boolean, isRunningOrPending: Boolean, canSend: Boolean, uploading: Boolean, switching: Boolean,
    stoppingPending: Boolean, showQuickKeys: Boolean, attachMenu: Boolean, onAttachMenu: (Boolean) -> Unit, onPhoto: () -> Unit, onFile: () -> Unit, onPaste: () -> Unit,
    onOpenModelPicker: () -> Unit, onSend: () -> Unit, onStop: () -> Unit, onLightbox: (Bitmap) -> Unit, onSkill: (String) -> Unit, onOpenFile: (String) -> Unit,
    onJumpToCitation: (ChatCitation) -> Unit, onEditCitation: (ChatCitation) -> Unit, onRemoveMention: (InlineMention) -> Unit, onKey: (String) -> Unit,
) {
    val c = Hub.colors
    val ctx = LocalContext.current
    val compact = LocalConversationCompact.current
    val mentions = remember(tfv.text) { InlineMention.extract(tfv.text) }
    val shape = ContinuousShape(20.dp)
    val model = currentModelOf(conv, brand)
    val efforts = supportedEffortsOf(conv, brand)
    val effort = effectiveEffortOf(conv, brand)
    val hasContextRow = conv.citations.isNotEmpty() || mentions.isNotEmpty()
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    var focused by remember { mutableStateOf(false) }
    val blue = ConvColors.primaryBlue
    val red = ConvColors.destructiveRed
    val shadow = if (c.isLight) VibeShadowSpec(Color.Black.copy(alpha = 0.08f), Color.Transparent, 14.dp, y = 4.dp) else VibeShadowSpec(Color.Transparent, Color.Black.copy(alpha = 0.34f), 18.dp, y = 6.dp)
    // .padding(.horizontal, compact ? 8 : 12).padding(.bottom, compact ? 6 : 8) on the card
    Column(
        Modifier.fillMaxWidth().padding(start = if (compact) 8.dp else 12.dp, end = if (compact) 8.dp else 12.dp, bottom = if (compact) 6.dp else 8.dp)
            .vibeShadow(shadow, c.isLight, shape).clip(shape)
            .background(VibeMaterial.color(VibeMaterial.Thickness.UltraThin, c.isLight)).background(c.elevated.copy(alpha = if (c.isLight) 0.86f else 0.84f))
            .border(1.dp, if (c.isLight) Color.Black.copy(alpha = 0.085f) else Color.White.copy(alpha = 0.09f), shape)
            .drawWithContent {
                drawContent()
                // the dark look's top specular line: a 0.75 pt capsule, white at 0.07, inset 20 pt
                if (!c.isLight) drawRoundRect(Color.White.copy(alpha = 0.07f), Offset(20.dp.toPx(), 0.75.dp.toPx()), Size(size.width - 40.dp.toPx(), 0.75.dp.toPx()), CornerRadius(0.375.dp.toPx()))
            },
    ) {
        if (attachments.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = 14.dp, end = 14.dp, top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            attachments.forEach { a ->
                Box(Modifier.size(56.dp)) {
                    val tile = ContinuousShape(8.dp)
                    Box(Modifier.size(56.dp).clip(tile).background(c.surface).border(0.8.dp, c.border, tile).clickable(enabled = a.thumbnail != null) { a.thumbnail?.let(onLightbox) }, contentAlignment = Alignment.Center) {
                        if (a.thumbnail != null) androidx.compose.foundation.Image(a.thumbnail.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = androidx.compose.ui.layout.ContentScale.Crop)
                        else Column(Modifier.padding(4.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
                            SfIcon("doc.fill", 16f, c.muted)
                            Text(a.filename, style = sysFont(8.5f), color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    Box(Modifier.align(Alignment.TopEnd).padding(3.dp).size(17.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.72f)).clickable { onRemoveAttachment(a) }, contentAlignment = Alignment.Center) {
                        SfIcon("xmark", 8f, Color.White, description = stringResource(R.string.cv_remove_attachment))
                    }
                }
            }
        }
        if (hasContextRow) Row(Modifier.horizontalScroll(rememberScrollState()).padding(start = 14.dp, end = 14.dp, top = if (attachments.isEmpty()) 10.dp else 8.dp).padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val citeTint = if (c.isLight) Color(0xFFB5540A) else Color(0xFFF5BB70)
            conv.citations.forEach { cit ->
                CitationChip(cit.chipLabel(36, 32), citeTint, c.muted, onJump = { onJumpToCitation(cit) }, onEdit = { onEditCitation(cit) }) { conv.citations = conv.citations.filter { it.id != cit.id } }
            }
            mentions.forEach { m ->
                when (m.kind) {
                    InlineMention.Kind.File -> {
                        val image = m.value.substringAfterLast('.', "").lowercase() in setOf("png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff")
                        MentionChip(if (image) "photo" else "doc.text", m.value.substringAfterLast('/'), if (image) ConvColors.green else c.accent, onClick = { onOpenFile(m.value) }) { onRemoveMention(m) }
                    }
                    InlineMention.Kind.Skill -> {
                        val matched = skills.firstOrNull { it.name.equals(m.value, true) }
                        MentionChip("wand.and.stars", "#${matched?.name ?: m.value}", ConvColors.purple, onClick = { onSkill(m.value) }) { onRemoveMention(m) }
                    }
                }
            }
        }
        // the prompt editor: max(font, 15.5) pt, lineSpacing 3.5, 1 to 5 lines, 16 pt sides
        val editorSize = maxOf(conversationFontSize, 15.5f)
        val topPad = if (attachments.isEmpty() && !hasContextRow) 13.dp else 8.dp
        val placeholderColor = if (c.isLight) Color(0x4D3C3C43) else Color(0x4DEBEBF5)
        Box(Modifier.padding(start = 16.dp, end = 16.dp, top = topPad, bottom = 8.dp)) {
            if (tfv.text.isEmpty()) Text(stringResource(if (isBlocked) R.string.cv_placeholder_blocked else R.string.cv_placeholder), style = sysFont(editorSize), color = placeholderColor)
            BasicTextField(
                tfv, onValue, textStyle = sysFont(editorSize).copy(color = c.foreground, lineHeight = (editorSize * 1.21f + 3.5f).sp), cursorBrush = SolidColor(c.accent), minLines = 1, maxLines = 5,
                modifier = Modifier.fillMaxWidth().onFocusChanged { focused = it.isFocused },
            )
        }
        Row(Modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, bottom = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box {
                Box(Modifier.size(32.dp).clickable { focusManager.clearFocus(); onAttachMenu(true) }, contentAlignment = Alignment.Center) { SfIcon("paperclip", 15.5f, c.muted, description = stringResource(R.string.cv_attach)) }
                androidx.compose.material3.DropdownMenu(attachMenu, { onAttachMenu(false) }) {
                    androidx.compose.material3.DropdownMenuItem(text = { Text(stringResource(R.string.cv_attach_photo)) }, leadingIcon = { SfIcon("photo", 14f, c.foreground) }, onClick = { onAttachMenu(false); onPhoto() })
                    androidx.compose.material3.DropdownMenuItem(text = { Text(stringResource(R.string.cv_attach_file)) }, leadingIcon = { SfIcon("doc", 14f, c.foreground) }, onClick = { onAttachMenu(false); onFile() })
                    if (clipboardHasImage(ctx)) androidx.compose.material3.DropdownMenuItem(text = { Text(stringResource(R.string.cv_paste_image)) }, leadingIcon = { SfIcon("doc.on.clipboard", 14f, c.foreground) }, onClick = { onAttachMenu(false); onPaste() })
                }
            }
            if (focused) Box(
                Modifier.size(30.dp).clip(ContinuousShape(8.dp)).background(c.foreground.copy(alpha = if (c.isLight) 0.05f else 0.07f)).clickable { focusManager.clearFocus() },
                contentAlignment = Alignment.Center,
            ) { SfIcon("keyboard.chevron.compact.down", 14f, c.muted, description = stringResource(R.string.cv_hide_keyboard)) }
            Spacer(Modifier.weight(1f).widthIn(min = 4.dp))
            if (conv.availableProviders.isNotEmpty() || conv.modelOptions.isNotEmpty() || brand != cc.ninevibe.conversation.AgentBrand.Terminal) {
                Row(
                    Modifier.height(30.dp).clip(ContinuousShape(8.dp)).background(c.foreground.copy(alpha = if (c.isLight) 0.04f else 0.06f)).clickable(onClick = onOpenModelPicker).padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    AgentIcon(brand, 15.dp)
                    Text(RemoteAI.shortModelName(model?.name ?: brand.displayName), style = sysFont(13f, FontWeight.Medium), color = c.foreground.copy(alpha = 0.88f), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 140.dp))
                    if (efforts.isNotEmpty() && effort.isNotEmpty()) Text(RemoteAI.effortDisplayLabel(effort, activeEngineOf(conv, brand)), style = sysFont(12f), color = c.muted, maxLines = 1)
                    SfIcon("chevron.down", 9f, c.muted.copy(alpha = 0.75f))
                }
            }
            if (uploading || switching) GeometricLoader(10.dp, c.foreground)
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (!isRunningOrPending || canSend) Box(
                    Modifier.size(34.dp).then(if (canSend) Modifier.vibeShadow(VibeShadowSpec(blue.copy(alpha = 0.28f), blue.copy(alpha = 0.28f), 5.dp, y = 2.dp), c.isLight, CircleShape) else Modifier)
                        .clip(CircleShape).background(if (canSend) blue else c.foreground.copy(alpha = 0.11f)).clickable(enabled = canSend && !uploading, onClick = onSend),
                    contentAlignment = Alignment.Center,
                ) { SfIcon("arrow.up", 14.5f, if (canSend) Color.White else c.muted.copy(alpha = 0.65f), description = stringResource(R.string.cv_send)) }
                if (isRunningOrPending || stoppingPending) Box(
                    Modifier.size(34.dp).vibeShadow(VibeShadowSpec(red.copy(alpha = 0.24f), red.copy(alpha = 0.24f), 5.dp, y = 2.dp), c.isLight, CircleShape)
                        .clip(CircleShape).background(red.copy(alpha = if (stoppingPending) 0.55f else 0.94f)).clickable(enabled = !stoppingPending, onClick = onStop),
                    contentAlignment = Alignment.Center,
                ) { Box(Modifier.size(10.dp).clip(ContinuousShape(2.5.dp)).background(Color.White)) }
            }
        }
        if (showQuickKeys) {
            Box(Modifier.padding(horizontal = 12.dp).fillMaxWidth().height(0.5.dp).background(if (c.isLight) Color.Black.copy(alpha = 0.06f) else Color.White.copy(alpha = 0.07f)))
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 7.dp), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                listOf("Esc" to "\u001b", "⌃C" to "\u0003", "↑" to "\u001b[A", "↓" to "\u001b[B", "Tab" to "\t", "⏎" to "\r").forEach { (title, bytes) ->
                    val key = ContinuousShape(6.dp)
                    Text(title, style = sysFont(11.5f, FontWeight.Medium, mono = true), color = c.foreground, modifier = Modifier.clip(key).background(c.surface).border(0.7.dp, c.border, key).clickable { onKey(bytes) }.padding(horizontal = 8.dp, vertical = 4.dp))
                }
            }
        }
    }
}

/** The citation chip of the composer (the iPhone's `citationChip`): the quote jumps to its message, the pencil edits the note, the cross removes it. */
@Composable
private fun CitationChip(label: String, tint: Color, muted: Color, onJump: () -> Unit, onEdit: () -> Unit, onRemove: () -> Unit) {
    val shape = ContinuousShape(7.dp)
    Row(Modifier.clip(shape).background(tint.copy(alpha = 0.12f)).border(0.7.dp, tint.copy(alpha = 0.28f), shape).padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(Modifier.clickable(onClick = onJump), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            SfIcon("quote.opening", 10f, tint)
            Text(label, style = sysFont(12f, FontWeight.Medium), color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box(Modifier.size(20.dp).clip(ContinuousShape(4.dp)).background(tint.copy(alpha = 0.14f)).clickable(onClick = onEdit), contentAlignment = Alignment.Center) { SfIcon("pencil", 10f, tint.copy(alpha = 0.9f)) }
        Box(Modifier.size(16.dp).clickable(onClick = onRemove), contentAlignment = Alignment.Center) { SfIcon("xmark", 8.5f, muted) }
    }
}

/** A file or skill chip of the composer: the label opens it, the cross takes the mention out of the text. */
@Composable
private fun MentionChip(sf: String, label: String, tint: Color, onClick: () -> Unit, onRemove: () -> Unit) {
    val c = Hub.colors
    val shape = ContinuousShape(7.dp)
    Row(Modifier.clip(shape).background(tint.copy(alpha = 0.12f)).border(0.7.dp, tint.copy(alpha = 0.28f), shape).padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.clickable(onClick = onClick), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            SfIcon(sf, 10.5f, tint)
            Text(label, style = sysFont(12f, FontWeight.Medium), color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box(Modifier.clickable(onClick = onRemove), contentAlignment = Alignment.Center) { SfIcon("xmark", 8.5f, c.muted) }
    }
}

// models of the composer (shared with the picker)

internal data class DisplayModel(val engine: String, val id: String, val name: String, val badge: String?, val description: String, val efforts: List<String>, val defaultEffort: String)

internal fun displayLabel(opt: RemoteAI.ModelOption): String = opt.label.trim().let { if (it.isNotEmpty() && it != opt.id) it else prettyModelName(opt.id) }

private fun fallbackModels(brand: cc.ninevibe.conversation.AgentBrand): List<DisplayModel> {
    fun m(e: String, id: String, name: String, efforts: List<String>, def: String) = DisplayModel(e, id, name, null, "", efforts, def)
    val five = listOf("low", "medium", "high", "xhigh", "max")
    return when (brand) {
        cc.ninevibe.conversation.AgentBrand.Claude -> listOf(m("claude", "claude-opus-5-5", "Opus 5.5", five, "high"), m("claude", "claude-sonnet-5-5", "Sonnet 5.5", five, "high"), m("claude", "claude-fable-5-2", "Fable 5.2", five, "high"), m("claude", "claude-haiku-5-5", "Haiku 5.5", five, "high"))
        cc.ninevibe.conversation.AgentBrand.Codex -> listOf(m("codex", "gpt-5.4", "GPT-5.4", listOf("low", "medium", "high", "xhigh"), "high"), m("codex", "gpt-5.4-mini", "GPT-5.4 Mini", listOf("low", "medium", "high"), "medium"))
        cc.ninevibe.conversation.AgentBrand.Antigravity -> listOf(m("antigravity", "gemini-4-neon", "Gemini 4 Neon", listOf("low", "medium", "high", "xhigh"), "high"), m("antigravity", "claude-opus-5-5", "Claude Opus 5.5", listOf("low", "medium", "high"), "high"))
        else -> emptyList()
    }
}

private fun defaultEfforts(brand: cc.ninevibe.conversation.AgentBrand, modelId: String): List<String> = when (brand) {
    cc.ninevibe.conversation.AgentBrand.Claude, cc.ninevibe.conversation.AgentBrand.Codex -> listOf("low", "medium", "high", "xhigh", "max")
    cc.ninevibe.conversation.AgentBrand.Antigravity -> {
        val l = modelId.lowercase()
        if (l.contains("orchestrator") || l.endsWith("-low") || l.endsWith("-medium") || l.endsWith("-high") || l.endsWith("-xhigh")) emptyList() else listOf("low", "medium", "high", "xhigh")
    }
    cc.ninevibe.conversation.AgentBrand.Terminal -> emptyList()
    else -> listOf("low", "medium", "high")
}

internal fun availableModelsOf(conv: ConversationModel, brand: cc.ninevibe.conversation.AgentBrand): List<DisplayModel> {
    val eng = activeEngineOf(conv, brand)
    if (conv.modelOptions.isNotEmpty()) return conv.modelOptions.map { o ->
        DisplayModel(eng, o.id, displayLabel(o), o.provider?.takeIf { it != "openai" && it != "claude" }, o.desc, o.efforts, o.defaultEffort)
    }
    return fallbackModels(brand)
}

internal fun currentModelOf(conv: ConversationModel, brand: cc.ninevibe.conversation.AgentBrand): DisplayModel? {
    val models = availableModelsOf(conv, brand)
    val eng = activeEngineOf(conv, brand)
    val id = if (conv.activeModel.isNotEmpty()) RemoteAI.normalizeLegacyModelSelection(eng, conv.activeModel, conv.activeEffort).first else models.firstOrNull()?.id
    if (id == null) return null
    return models.firstOrNull { it.id.equals(id, true) } ?: DisplayModel(eng, id, prettyModelName(id), "Active", "", defaultEfforts(brand, id), conv.activeEffort)
}

internal fun supportedEffortsOf(conv: ConversationModel, brand: cc.ninevibe.conversation.AgentBrand): List<String> {
    val m = currentModelOf(conv, brand)
    if (m != null) {
        if (m.efforts.isNotEmpty()) return m.efforts
        if (conv.modelOptions.isNotEmpty() && conv.modelOptions.any { it.id.equals(m.id, true) }) return emptyList()
    }
    return defaultEfforts(brand, m?.id ?: "")
}

internal fun effectiveEffortOf(conv: ConversationModel, brand: cc.ninevibe.conversation.AgentBrand): String {
    val supported = supportedEffortsOf(conv, brand)
    if (supported.isEmpty()) return ""
    val active = RemoteAI.normalizeLegacyModelSelection(activeEngineOf(conv, brand), conv.activeModel, conv.activeEffort).second
    if (active.isNotEmpty() && supported.any { it.equals(active, true) }) return active
    currentModelOf(conv, brand)?.defaultEffort?.takeIf { d -> d.isNotEmpty() && supported.any { it.equals(d, true) } }?.let { return it }
    return if (supported.contains("high")) "high" else supported.first()
}

// attachments

private class Picked(val name: String, val mime: String, val data: ByteArray)

private fun readAttachment(ctx: Context, uri: Uri, fallbackName: String): Picked? {
    val mime = ctx.contentResolver.getType(uri) ?: "application/octet-stream"
    var name = fallbackName
    ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0)?.let { n -> name = n } }
    val limit = TerminalSession.MAX_ATTACHMENT_BYTES + 1
    val data = ctx.contentResolver.openInputStream(uri)?.use { it.readNBytes(limit) } ?: return null
    if (data.isEmpty()) return null
    return Picked(name, mime, data)
}

private fun clipboardHasImage(ctx: Context): Boolean {
    val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    return cm.primaryClipDescription?.hasMimeType("image/*") == true
}

private suspend fun pasteImage(ctx: Context): Picked? = withContext(Dispatchers.IO) {
    val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    val item = cm.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0) ?: return@withContext null
    val uri = item.uri ?: return@withContext null
    val p = readAttachment(ctx, uri, "clipboard-${System.currentTimeMillis() / 1000}.png") ?: return@withContext null
    Picked("clipboard-${System.currentTimeMillis() / 1000}.${if (p.mime.endsWith("jpeg")) "jpg" else "png"}", p.mime, p.data)
}

private fun decodeThumb(data: ByteArray): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
    var sample = 1
    while (bounds.outWidth / sample > 1600 || bounds.outHeight / sample > 1600) sample *= 2
    return BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })
}

/** A mention is relative to the folder of the session unless it is absolute (the iPhone's `resolveWorkspacePath`). */
internal fun resolveWorkspacePath(raw: String, root: String?): String {
    val trimmed = raw.trim()
    if (trimmed.startsWith("/")) return trimmed
    if (!root.isNullOrEmpty()) return root.trimEnd('/') + "/" + trimmed
    return trimmed
}

private fun leafName(path: String): String = path.trimEnd('/').substringAfterLast('/').ifEmpty { path }
