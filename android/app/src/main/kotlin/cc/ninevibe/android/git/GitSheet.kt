package cc.ninevibe.android.git

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.Description
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.ContinuousShape
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsBarIcon
import cc.ninevibe.android.design.ToolsBarText
import cc.ninevibe.android.design.ToolsGrabber
import cc.ninevibe.android.design.ToolsIcons
import cc.ninevibe.android.design.ToolsLoader
import cc.ninevibe.android.design.ToolsLoaderSize
import cc.ninevibe.android.design.ToolsNavSheet
import cc.ninevibe.android.design.ToolsProminentButton
import cc.ninevibe.android.design.ToolsSegmented
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.monospaced
import cc.ninevibe.android.design.VibeType.tabular
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.design.toolsBox
import cc.ninevibe.android.files.leafOf
import cc.ninevibe.android.files.observed
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.MenuItem
import cc.ninevibe.android.ui.MenuSection
import cc.ninevibe.android.ui.MenuSpec
import cc.ninevibe.android.ui.SwipeAction
import cc.ninevibe.android.ui.SwipeActionsRow
import cc.ninevibe.android.ui.VibeMenuSheet
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.RemoteGit
import kotlinx.coroutines.launch

// The system colours `.green`, `.orange`, `.red`, `.blue` and so on, in the look the app is in.
@Composable private fun green() = VibeSystemColors.green.of(Hub.colors.isLight)
@Composable private fun orange() = VibeSystemColors.orange.of(Hub.colors.isLight)
@Composable private fun red() = VibeSystemColors.red.of(Hub.colors.isLight)

/**
 * Source control of one folder (the iPhone's `GitView`): repositories found under it, the branch with pull and push, the
 * changes with stage, unstage and discard and a coloured diff, a commit box, and the history. Everything shown comes from the
 * computer as text. The header, the banners and the lists are built to the iPhone's numbers (`GitView.swift`).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GitSheet(session: ComputerSession, initialPath: String?, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val model = remember(session) { GitModel(session.git, session.files) }.observed()
    var tab by remember { mutableIntStateOf(0) }
    var commitMessage by remember { mutableStateOf("") }
    var viewingDiff by remember { mutableStateOf<RemoteGit.ChangedFile?>(null) }
    var discarding by remember { mutableStateOf<RemoteGit.ChangedFile?>(null) }
    var showingBranches by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    LaunchedEffect(model) { model.load(initialPath) }

    // `presentationDetents([.large])` with the drag indicator, over the theme's background.
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.background, contentColor = c.foreground,
        dragHandle = { ToolsGrabber() },
    ) {
        Column(Modifier.navigationBarsPadding().fillMaxHeight(0.92f)) {
            Header(model, onRepos = {
                menu = MenuSpec(
                    context.getString(R.string.gt_switch_repo),
                    listOf(MenuSection("repos", model.repos.map { repo ->
                        MenuItem("git-repo-${repo.path}", repo.name, repo.branch, Icons.Default.AccountTree, selected = repo.path == model.activeRepoPath) { scope.launch { model.selectRepo(repo.path) } }
                    })),
                    icon = Icons.Default.AccountTree,
                )
            }, onRefresh = { scope.launch { model.refresh() } }, onClose = onDismiss)
            model.bannerMessage?.let { Banner(it, "checkmark.circle.fill", green(), c.elevated, 2) { model.bannerMessage = null } }
            model.errorMessage?.let { Banner(it, "exclamationmark.triangle.fill", orange(), orange().copy(alpha = if (c.isLight) 0.12f else 0.18f), 3) { model.errorMessage = null } }

            when {
                model.loading && model.branch == null && model.changedFiles.isEmpty() && !model.notARepo -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    ToolsLoader(ToolsLoaderSize.large)
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.gt_loading), style = VibeType.subheadline, color = c.muted)
                }
                model.notARepo -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    SfIcon("arrow.triangle.branch", 34f, c.muted)
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.gt_not_repo), style = VibeType.headline, color = c.foreground)
                    model.rootPath?.let {
                        Spacer(Modifier.height(12.dp))
                        Text(it, style = VibeType.caption.monospaced(), color = c.muted, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 24.dp))
                    }
                    Spacer(Modifier.height(12.dp))
                    ToolsProminentButton(stringResource(R.string.fl_retry), { scope.launch { model.load(initialPath) } })
                }
                else -> {
                    BranchToolbar(model, onBranches = { showingBranches = true; scope.launch { model.loadBranches() } }, onPull = { scope.launch { model.pull() } }, onPush = { scope.launch { model.push() } })
                    ToolsSegmented(
                        listOf(stringResource(R.string.gt_changes, model.changedFiles.size), stringResource(R.string.gt_history, model.commits.size)), tab, { tab = it },
                        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp),
                    )
                    if (tab == 0) ChangesBody(
                        model, commitMessage, { commitMessage = it },
                        onCommit = { val msg = commitMessage; scope.launch { if (model.commit(msg, stageAllFirst = true)) commitMessage = "" } },
                        onStageAll = { scope.launch { model.stageAll() } },
                        onOpen = { viewingDiff = it },
                        onStage = { scope.launch { model.stage(it) } }, onUnstage = { scope.launch { model.unstage(it) } }, onDiscard = { discarding = it },
                    ) else HistoryBody(model)
                }
            }
        }
    }

    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    viewingDiff?.let { file ->
        cc.ninevibe.android.look.KeepsLeftToRight { DiffSheet(file, model, onStage = { scope.launch { model.stage(file) } }, onDiscard = { viewingDiff = null; discarding = file }, onDismiss = { viewingDiff = null }) }
    }
    if (showingBranches) BranchesSheet(model) { showingBranches = false }
    discarding?.let { file ->
        AlertDialog(
            onDismissRequest = { discarding = null },
            title = { Text(stringResource(R.string.gt_discard_q, file.path)) },
            text = { Text(stringResource(R.string.gt_discard_msg)) },
            confirmButton = { TextButton(onClick = { discarding = null; scope.launch { model.discard(file) } }) { Text(stringResource(R.string.gt_discard_changes), color = red()) } },
            dismissButton = { TextButton(onClick = { discarding = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

/** A hairline along the bottom of a bar (`overlay(alignment: .bottom) { border.frame(height: 0.5) }`). */
@Composable
private fun BottomRule() {
    Box(Modifier.fillMaxWidth().height(VibeStroke.hairline).background(Hub.colors.border))
}

@Composable
private fun Header(model: GitModel, onRepos: () -> Unit, onRefresh: () -> Unit, onClose: () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().background(c.surface)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            SfIcon("arrow.triangle.branch", 15f, c.accent)
            val multi = model.repos.size > 1
            Row(Modifier.then(if (multi) Modifier.plainClick(onClick = onRepos) else Modifier), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(model.activeRepoName, style = VibeType.headline, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                if (multi) SfIcon("chevron.down", 10f, c.muted)
            }
            Spacer(Modifier.weight(1f))
            if (model.busyAction != null) Box(Modifier.padding(end = 4.dp)) { ToolsLoader(ToolsLoaderSize.small) }
            RoundButton("arrow.clockwise", stringResource(R.string.gt_refresh), c.foreground, enabled = !model.loading && model.busyAction == null, onClick = onRefresh)
            RoundButton("xmark", stringResource(R.string.close), c.muted, onClick = onClose)
        }
        BottomRule()
    }
}

/** A 30 point circle on the elevated colour with a 13.5 semibold glyph. */
@Composable
private fun RoundButton(symbol: String, label: String, tint: Color, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.size(30.dp).clip(CircleShape).background(c.elevated).plainClick(enabled = enabled, label = label, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(symbol, 13.5f, if (enabled) tint else tint.copy(alpha = 0.4f))
    }
}

@Composable
private fun Banner(text: String, symbol: String, tint: Color, background: Color, maxLines: Int, onClear: () -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxWidth().background(background)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SfIcon(symbol, 12f, tint)
            Text(text, style = VibeType.caption, color = c.foreground, maxLines = maxLines, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Box(Modifier.plainClick(label = stringResource(R.string.close), onClick = onClear)) { SfIcon("xmark", 11f, c.muted) }
        }
        BottomRule()
    }
}

/** A capsule on the elevated colour with a 0.8 border (the branch, Pull). */
private fun Modifier.capsuleChip(fill: Color, border: Color) = this.clip(CircleShape).background(fill).border(VibeStroke.thin, border, CircleShape)

@Composable
private fun BranchToolbar(model: GitModel, onBranches: () -> Unit, onPull: () -> Unit, onPush: () -> Unit) {
    val c = Hub.colors
    val busy = model.busyAction != null
    Column(Modifier.fillMaxWidth().background(c.surface.copy(alpha = 0.6f))) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                Modifier.weight(1f, fill = false).capsuleChip(c.elevated, c.border).plainClick(onClick = onBranches).padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                SfIcon("arrow.triangle.branch", 11f, c.accent)
                Text(model.branch?.name?.takeIf { it.isNotEmpty() } ?: "HEAD", style = VibeType.subheadline, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                model.branch?.ahead?.takeIf { it > 0 }?.let { Text("↑$it", style = VibeType.caption2.tabular(), fontWeight = FontWeight.SemiBold, color = green()) }
                model.branch?.behind?.takeIf { it > 0 }?.let { Text("↓$it", style = VibeType.caption2.tabular(), fontWeight = FontWeight.SemiBold, color = orange()) }
                SfIcon("chevron.down", 9f, c.muted)
            }
            Spacer(Modifier.weight(1f))
            Row(
                Modifier.capsuleChip(c.elevated, c.border).plainClick(enabled = !busy, onClick = onPull).padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                SfIcon("arrow.down", 12f, c.foreground)
                Text(stringResource(R.string.gt_pull), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = c.foreground)
            }
            Row(
                Modifier.clip(CircleShape).background(c.accent).plainClick(enabled = !busy, onClick = onPush).padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                SfIcon("arrow.up", 12f, Color.White)
                Text(stringResource(R.string.gt_push), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = Color.White)
            }
        }
        BottomRule()
    }
}

/** The 38 high field of the commit box and the branch sheet: radius 9, 0.9 border, `.subheadline`. */
@Composable
private fun GitField(value: String, onValue: (String) -> Unit, hint: String, modifier: Modifier = Modifier, keyboard: KeyboardOptions = KeyboardOptions.Default) {
    val c = Hub.colors
    Box(modifier.height(38.dp).toolsBox(c.elevated, c.border, VibeRadius.r9, 0.9.dp).padding(horizontal = 11.dp), contentAlignment = Alignment.CenterStart) {
        if (value.isEmpty()) Text(hint, style = VibeType.subheadline, color = ToolsSystem.tertiaryLabel(c.isLight), maxLines = 1)
        BasicTextField(value, onValue, singleLine = true, textStyle = VibeType.subheadline.copy(color = c.foreground), cursorBrush = SolidColor(c.accent), keyboardOptions = keyboard, modifier = Modifier.fillMaxWidth())
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ChangesBody(
    model: GitModel, message: String, onMessage: (String) -> Unit, onCommit: () -> Unit, onStageAll: () -> Unit,
    onOpen: (RemoteGit.ChangedFile) -> Unit, onStage: (RemoteGit.ChangedFile) -> Unit, onUnstage: (RemoteGit.ChangedFile) -> Unit, onDiscard: (RemoteGit.ChangedFile) -> Unit,
) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val busy = model.busyAction != null
    val canCommit = message.isNotBlank() && model.changedFiles.isNotEmpty() && !busy
    Column(Modifier.fillMaxSize()) {
        Column(Modifier.padding(horizontal = 14.dp).padding(bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                GitField(message, onMessage, stringResource(R.string.gt_commit_hint), Modifier.weight(1f))
                Box(
                    Modifier.height(38.dp).clip(ContinuousShape(VibeRadius.r9)).background(c.accent.copy(alpha = if (message.isNotBlank() && model.changedFiles.isNotEmpty()) 1f else 0.45f))
                        .plainClick(enabled = canCommit, onClick = onCommit).padding(horizontal = 14.dp),
                    contentAlignment = Alignment.Center,
                ) { Text(stringResource(R.string.gt_commit), style = VibeType.subheadline, fontWeight = FontWeight.SemiBold, color = Color.White) }
            }
            if (model.changedFiles.isNotEmpty()) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.gt_changed_files, model.changedFiles.size), style = VibeType.caption, color = c.muted, modifier = Modifier.weight(1f))
                Text(stringResource(R.string.gt_stage_all), style = VibeType.caption, fontWeight = FontWeight.SemiBold, color = if (busy) c.accent.copy(alpha = 0.4f) else c.accent, modifier = Modifier.plainClick(enabled = !busy, onClick = onStageAll))
            }
        }
        if (model.changedFiles.isEmpty()) Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            SfIcon("checkmark.circle", 32f, green().copy(alpha = 0.85f))
            Spacer(Modifier.height(8.dp))
            Text(stringResource(R.string.gt_clean), style = VibeType.subheadline, fontWeight = FontWeight.Medium, color = c.muted)
        } else {
            var refreshing by remember { mutableStateOf(false) }
            PullToRefreshBox(refreshing, { scope.launch { refreshing = true; model.refresh(); refreshing = false } }, Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize()) {
                    items(model.changedFiles, key = { it.id }) { file ->
                        val actions = listOf(
                            SwipeAction(stringResource(R.string.gt_discard), ToolsIcons.sf("arrow.uturn.backward")!!, red()) { onDiscard(file) },
                            SwipeAction(stringResource(R.string.gt_unstage), ToolsIcons.sf("minus.circle")!!, orange()) { onUnstage(file) },
                            SwipeAction(stringResource(R.string.gt_stage), ToolsIcons.sf("plus.circle")!!, green()) { onStage(file) },
                        )
                        SwipeActionsRow(actions) { ChangedFileRow(file) { onOpen(file) } }
                        Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(VibeStroke.hairline).background(c.border))
                    }
                }
            }
        }
    }
}

@Composable
private fun statusColor(status: RemoteGit.FileStatus): Color {
    val light = Hub.colors.isLight
    return when (status) {
        RemoteGit.FileStatus.Added -> VibeSystemColors.green.of(light)
        RemoteGit.FileStatus.Deleted -> VibeSystemColors.red.of(light)
        RemoteGit.FileStatus.Modified -> VibeSystemColors.orange.of(light)
        RemoteGit.FileStatus.Renamed, RemoteGit.FileStatus.Copied -> VibeSystemColors.purple.of(light)
        RemoteGit.FileStatus.Untracked -> VibeSystemColors.blue.of(light)
        RemoteGit.FileStatus.Unmerged -> VibeSystemColors.pink.of(light)
        RemoteGit.FileStatus.Unknown -> VibeSystemColors.gray.of(light)
    }
}

@Composable
private fun ChangedFileRow(file: RemoteGit.ChangedFile, onClick: () -> Unit) {
    val c = Hub.colors
    Row(
        Modifier.fillMaxWidth().background(c.background).heightIn(min = 44.dp).plainClick(onClick = onClick).padding(horizontal = 16.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(Modifier.size(22.dp).clip(ContinuousShape(VibeRadius.r5)).background(statusColor(file.status)), contentAlignment = Alignment.Center) {
            Text(file.status.raw, style = VibeType.system(11f, FontWeight.Bold, mono = true), color = Color.White)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(leafOf(file.path), style = VibeType.subheadline, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (file.path.contains('/')) Text(file.path, style = VibeType.caption2.monospaced(), color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
            if (file.added > 0) Text("+${file.added}", style = VibeType.caption2.tabular(), fontWeight = FontWeight.SemiBold, color = green())
            if (file.deleted > 0) Text("-${file.deleted}", style = VibeType.caption2.tabular(), fontWeight = FontWeight.SemiBold, color = red())
            SfIcon("chevron.right", 11f, c.muted.copy(alpha = 0.6f))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HistoryBody(model: GitModel) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    if (model.commits.isEmpty()) {
        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            SfIcon("clock", 22f, c.muted)
            Spacer(Modifier.height(8.dp))
            Text(stringResource(R.string.gt_no_commits), style = VibeType.subheadline, color = c.muted)
        }
        return
    }
    var refreshing by remember { mutableStateOf(false) }
    PullToRefreshBox(refreshing, { scope.launch { refreshing = true; model.refresh(); refreshing = false } }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize()) {
            items(model.commits, key = { it.hash }) { commit ->
                val copied = stringResource(R.string.gt_copied, commit.hash)
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 44.dp).plainClick {
                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, commit.hash))
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        model.bannerMessage = copied
                    }.padding(horizontal = 16.dp, vertical = 2.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        commit.hash.take(7), style = VibeType.caption.monospaced(), fontWeight = FontWeight.SemiBold, color = c.accent,
                        modifier = Modifier.clip(ContinuousShape(VibeRadius.r5)).background(c.accent.copy(alpha = 0.12f)).padding(horizontal = 6.dp, vertical = 3.dp),
                    )
                    Text(commit.message, style = VibeType.subheadline, color = c.foreground, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                }
                Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(VibeStroke.hairline).background(c.border))
            }
        }
    }
}

private const val MaxDiffLineChars = 3000

/** The coloured unified diff of one file: a navigation sheet with Done, Copy and a menu to stage or discard it. */
@Composable
private fun DiffSheet(file: RemoteGit.ChangedFile, model: GitModel, onStage: () -> Unit, onDiscard: () -> Unit, onDismiss: () -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    var diffText by remember(file) { mutableStateOf("") }
    var loading by remember(file) { mutableStateOf(true) }
    var errorText by remember(file) { mutableStateOf<String?>(null) }
    var attempt by remember(file) { mutableIntStateOf(0) }
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    LaunchedEffect(file, attempt) {
        loading = true
        errorText = null
        try { diffText = model.diff(file) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { errorText = GitModel.describe(e) }
        loading = false
    }
    val stage = stringResource(R.string.gt_stage)
    val discard = stringResource(R.string.gt_discard)
    ToolsNavSheet(
        leafOf(file.path), onDismiss, container = c.background,
        leading = { ToolsBarText(stringResource(R.string.ac_done), onDismiss) },
        trailing = {
            if (diffText.isNotEmpty()) ToolsBarIcon("doc.on.doc", stringResource(R.string.gt_copy), {
                (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, diffText))
            })
            ToolsBarIcon("ellipsis.circle", stringResource(R.string.more), {
                menu = MenuSpec(leafOf(file.path), listOf(MenuSection("main", listOf(
                    MenuItem("stage", stage, icon = ToolsIcons.sf("plus.circle")) { onStage(); onDismiss() },
                    MenuItem("discard", discard, icon = ToolsIcons.sf("arrow.uturn.backward"), destructive = true) { onDiscard() },
                ))), file.path, Icons.Default.Description)
            })
        },
    ) {
        Box(Modifier.fillMaxSize().background(c.background)) {
            when {
                loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.large) }
                errorText != null -> Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(errorText!!, style = VibeType.body, color = c.muted, textAlign = TextAlign.Center)
                    Spacer(Modifier.height(12.dp))
                    ToolsProminentButton(stringResource(R.string.fl_retry), { attempt++ })
                }
                diffText.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(stringResource(R.string.gt_no_diff), style = VibeType.body, color = c.muted) }
                else -> DiffBody(diffText)
            }
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
}

@Composable
private fun DiffBody(text: String) {
    val c = Hub.colors
    val lines = remember(text) { text.split('\n') }
    val longest = remember(lines) { lines.maxOf { minOf(it.length, MaxDiffLineChars) } }
    val add = green()
    val del = red()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // Lines scroll sideways together, each as wide as the longest so the colour bands line up (7.2 dp per monospace character at 12 sp).
        val lineWidth = maxOf(maxWidth, (longest * 7.2f + 24f).dp)
        Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) {
            LazyColumn(Modifier.width(lineWidth).fillMaxHeight(), contentPadding = PaddingValues(vertical = 8.dp)) {
                itemsIndexed(lines) { _, line ->
                    val isAdd = line.startsWith("+") && !line.startsWith("+++")
                    val isDel = line.startsWith("-") && !line.startsWith("---")
                    val hunk = line.startsWith("@@")
                    val bg = when {
                        isAdd -> add.copy(alpha = if (c.isLight) 0.14f else 0.20f)
                        isDel -> del.copy(alpha = if (c.isLight) 0.14f else 0.20f)
                        hunk -> c.accent.copy(alpha = if (c.isLight) 0.10f else 0.16f)
                        else -> Color.Transparent
                    }
                    val fg = when {
                        isAdd -> if (c.isLight) Color(0xFF0D7326) else Color(0xFF8CF29E)
                        isDel -> if (c.isLight) Color(0xFFB81A1F) else Color(0xFFFF9494)
                        hunk -> c.accent
                        else -> c.foreground
                    }
                    Text(
                        if (line.isEmpty()) " " else if (line.length > MaxDiffLineChars) line.take(MaxDiffLineChars) + "…" else line,
                        style = VibeType.system(12f, mono = true), color = fg, softWrap = false,
                        modifier = Modifier.fillMaxWidth().background(bg).padding(horizontal = 12.dp, vertical = 1.5.dp),
                    )
                }
            }
        }
    }
}

/** Switch to or create a branch: a navigation sheet (medium and large) with the new-branch field over an inset grouped list. */
@Composable
private fun BranchesSheet(model: GitModel, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var newName by remember { mutableStateOf("") }
    val busy = model.busyAction != null
    val canCreate = newName.isNotBlank() && !busy
    ToolsNavSheet(
        stringResource(R.string.gt_branches), onDismiss, container = ToolsSystem.sheetBackground(c.isLight), medium = true,
        trailing = { ToolsBarText(stringResource(R.string.ac_done), onDismiss) },
    ) {
        Row(Modifier.fillMaxWidth().padding(14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            GitField(newName, { newName = it }, stringResource(R.string.gt_new_branch_hint), Modifier.weight(1f), KeyboardOptions(autoCorrectEnabled = false))
            ToolsProminentButton(stringResource(R.string.gt_create), {
                val name = newName.trim()
                scope.launch { if (model.checkout(name, create = true)) { newName = ""; onDismiss() } }
            }, enabled = canCreate)
        }
        val local = model.branches.filter { !it.isRemote }
        val remote = model.branches.filter { it.isRemote }
        LazyColumn(Modifier.fillMaxSize().background(ToolsSystem.groupedBackground(c.isLight)), contentPadding = PaddingValues(bottom = 24.dp)) {
            if (local.isNotEmpty()) item(key = "local") {
                BranchGroup(stringResource(R.string.gt_local_branches), local, busy) { b -> scope.launch { if (model.checkout(b.name, create = false)) onDismiss() } }
            }
            if (remote.isNotEmpty()) item(key = "remote") {
                BranchGroup(stringResource(R.string.gt_remote_branches), remote, busy) { b -> scope.launch { if (model.checkout(b.name, create = false)) onDismiss() } }
            }
        }
    }
}

@Composable
private fun BranchGroup(title: String, branches: List<RemoteGit.BranchEntry>, busy: Boolean, onPick: (RemoteGit.BranchEntry) -> Unit) {
    cc.ninevibe.android.design.ToolsInsetGroup(header = title) {
        branches.forEachIndexed { index, branch ->
            if (index > 0) cc.ninevibe.android.design.ToolsCellDivider()
            BranchRow(branch, busy) { onPick(branch) }
        }
    }
}

@Composable
private fun BranchRow(branch: RemoteGit.BranchEntry, busy: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).plainClick(enabled = !branch.isCurrent && !busy, onClick = onClick).padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(branch.name, style = VibeType.subheadline, fontWeight = if (branch.isCurrent) FontWeight.SemiBold else FontWeight.Normal, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (branch.isCurrent) SfIcon("checkmark", 12f, c.accent)
    }
}
