package cc.ninevibe.android.git

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material.icons.filled.AddCircleOutline
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Undo
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SecondaryTabRow
import androidx.compose.material3.Tab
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.ConvSheet
import cc.ninevibe.android.files.leafOf
import cc.ninevibe.android.files.observed
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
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

private val Green = Color(0xFF34C759)
private val Orange = Color(0xFFFF9500)
private val Red = Color(0xFFFF3B30)

/**
 * Source control of one folder (the iPhone's `GitView`): repositories found under it, the branch with pull and push, the
 * changes with stage, unstage and discard and a coloured diff, a commit box, and the history. Everything shown comes from the
 * computer as text.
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

    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = c.background, contentColor = c.foreground) {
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
            model.bannerMessage?.let { Banner(it, Icons.Default.CheckCircle, Green, c.elevated, 2) { model.bannerMessage = null } }
            model.errorMessage?.let { Banner(it, Icons.Default.Warning, Orange, Orange.copy(alpha = if (c.isLight) 0.12f else 0.18f), 3) { model.errorMessage = null } }

            when {
                model.loading && model.branch == null && model.changedFiles.isEmpty() && !model.notARepo -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    GeometricLoader(44.dp, c.accent)
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.gt_loading), color = c.muted, fontSize = 15.sp)
                }
                model.notARepo -> Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(Icons.Default.AccountTree, null, tint = c.muted, modifier = Modifier.size(34.dp))
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.gt_not_repo), color = c.foreground, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                    model.rootPath?.let { Text(it, color = c.muted, fontSize = 12.sp, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 8.dp)) }
                    Spacer(Modifier.height(12.dp))
                    Button(onClick = { scope.launch { model.load(initialPath) } }) { Text(stringResource(R.string.fl_retry)) }
                }
                else -> {
                    BranchToolbar(model, onBranches = { showingBranches = true; scope.launch { model.loadBranches() } }, onPull = { scope.launch { model.pull() } }, onPush = { scope.launch { model.push() } })
                    SecondaryTabRow(tab, containerColor = Color.Transparent, contentColor = c.accent) {
                        Tab(tab == 0, { tab = 0 }, text = { Text(stringResource(R.string.gt_changes, model.changedFiles.size), fontSize = 14.sp) })
                        Tab(tab == 1, { tab = 1 }, text = { Text(stringResource(R.string.gt_history, model.commits.size), fontSize = 14.sp) })
                    }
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
            confirmButton = { TextButton(onClick = { discarding = null; scope.launch { model.discard(file) } }) { Text(stringResource(R.string.gt_discard_changes), color = Red) } },
            dismissButton = { TextButton(onClick = { discarding = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}

@Composable
private fun Header(model: GitModel, onRepos: () -> Unit, onRefresh: () -> Unit, onClose: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(Icons.Default.AccountTree, null, tint = c.accent, modifier = Modifier.size(18.dp))
        val multi = model.repos.size > 1
        Row(Modifier.weight(1f).then(if (multi) Modifier.clip(RoundedCornerShape(6.dp)).clickable(onClick = onRepos) else Modifier), verticalAlignment = Alignment.CenterVertically) {
            Text(model.activeRepoName, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            if (multi) Icon(Icons.Default.ExpandMore, null, tint = c.muted, modifier = Modifier.size(16.dp))
        }
        if (model.busyAction != null) GeometricLoader(18.dp, c.accent)
        RoundButton(Icons.Default.Refresh, stringResource(R.string.gt_refresh), c.foreground, enabled = !model.loading && model.busyAction == null, onClick = onRefresh)
        RoundButton(Icons.Default.Close, stringResource(R.string.close), c.muted, onClick = onClose)
    }
    HorizontalDivider(color = c.border, thickness = 0.5.dp)
}

@Composable
private fun RoundButton(icon: ImageVector, label: String, tint: Color, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.size(30.dp).clip(CircleShape).background(c.elevated).clickable(enabled = enabled, onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = if (enabled) tint else tint.copy(alpha = 0.4f), modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun Banner(text: String, icon: ImageVector, tint: Color, background: Color, maxLines: Int, onClear: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().background(background).padding(horizontal = 14.dp, vertical = 7.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(14.dp))
        Text(text, fontSize = 12.sp, color = c.foreground, maxLines = maxLines, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        Icon(Icons.Default.Close, stringResource(R.string.close), tint = c.muted, modifier = Modifier.size(16.dp).clip(CircleShape).clickable(onClick = onClear))
    }
    HorizontalDivider(color = c.border, thickness = 0.5.dp)
}

@Composable
private fun BranchToolbar(model: GitModel, onBranches: () -> Unit, onPull: () -> Unit, onPush: () -> Unit) {
    val c = Hub.colors
    val busy = model.busyAction != null
    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(
            Modifier.weight(1f, fill = false).clip(CircleShape).background(c.elevated).border(BorderStroke(0.8.dp, c.border), CircleShape).clickable(onClick = onBranches).padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Icon(Icons.Default.AccountTree, null, tint = c.accent, modifier = Modifier.size(12.dp))
            Text(model.branch?.name?.takeIf { it.isNotEmpty() } ?: "HEAD", fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            model.branch?.ahead?.takeIf { it > 0 }?.let { Text("↑$it", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Green) }
            model.branch?.behind?.takeIf { it > 0 }?.let { Text("↓$it", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Orange) }
            Icon(Icons.Default.ExpandMore, null, tint = c.muted, modifier = Modifier.size(12.dp))
        }
        Spacer(Modifier.weight(1f))
        Row(
            Modifier.clip(CircleShape).background(c.elevated).border(BorderStroke(0.8.dp, c.border), CircleShape).clickable(enabled = !busy, onClick = onPull).padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(Icons.Default.ArrowDownward, null, tint = c.foreground, modifier = Modifier.size(13.dp))
            Text(stringResource(R.string.gt_pull), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = c.foreground)
        }
        Row(
            Modifier.clip(CircleShape).background(c.accent).clickable(enabled = !busy, onClick = onPush).padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(Icons.Default.ArrowUpward, null, tint = Color.White, modifier = Modifier.size(13.dp))
            Text(stringResource(R.string.gt_push), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
        }
    }
    HorizontalDivider(color = c.border, thickness = 0.5.dp)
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
                Box(Modifier.weight(1f).height(38.dp).clip(RoundedCornerShape(9.dp)).background(c.elevated).border(BorderStroke(0.9.dp, c.border), RoundedCornerShape(9.dp)).padding(horizontal = 11.dp), contentAlignment = Alignment.CenterStart) {
                    if (message.isEmpty()) Text(stringResource(R.string.gt_commit_hint), fontSize = 14.sp, color = c.muted.copy(alpha = 0.75f), maxLines = 1)
                    BasicTextField(message, onMessage, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent), modifier = Modifier.fillMaxWidth())
                }
                Box(
                    Modifier.height(38.dp).clip(RoundedCornerShape(9.dp)).background(c.accent.copy(alpha = if (canCommit) 1f else 0.45f)).clickable(enabled = canCommit, onClick = onCommit).padding(horizontal = 14.dp),
                    contentAlignment = Alignment.Center,
                ) { Text(stringResource(R.string.gt_commit), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color.White) }
            }
            if (model.changedFiles.isNotEmpty()) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.gt_changed_files, model.changedFiles.size), fontSize = 12.sp, color = c.muted, modifier = Modifier.weight(1f))
                Text(stringResource(R.string.gt_stage_all), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = if (busy) c.accent.copy(alpha = 0.4f) else c.accent, modifier = Modifier.clickable(enabled = !busy, onClick = onStageAll).padding(4.dp))
            }
        }
        if (model.changedFiles.isEmpty()) Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Default.CheckCircle, null, tint = Green.copy(alpha = 0.85f), modifier = Modifier.size(32.dp))
            Spacer(Modifier.height(8.dp))
            Text(stringResource(R.string.gt_clean), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.muted)
        } else {
            var refreshing by remember { mutableStateOf(false) }
            PullToRefreshBox(refreshing, { scope.launch { refreshing = true; model.refresh(); refreshing = false } }, Modifier.fillMaxSize()) {
                LazyColumn(Modifier.fillMaxSize()) {
                    items(model.changedFiles, key = { it.id }) { file ->
                        val actions = listOf(
                            SwipeAction(stringResource(R.string.gt_discard), Icons.Default.Undo, Red) { onDiscard(file) },
                            SwipeAction(stringResource(R.string.gt_unstage), Icons.Default.RemoveCircleOutline, Orange) { onUnstage(file) },
                            SwipeAction(stringResource(R.string.gt_stage), Icons.Default.AddCircleOutline, Green) { onStage(file) },
                        )
                        SwipeActionsRow(actions) { ChangedFileRow(file) { onOpen(file) } }
                        HorizontalDivider(color = c.border, thickness = 0.5.dp)
                    }
                }
            }
        }
    }
}

private fun statusColor(status: RemoteGit.FileStatus): Color = when (status) {
    RemoteGit.FileStatus.Added -> Green
    RemoteGit.FileStatus.Deleted -> Red
    RemoteGit.FileStatus.Modified -> Orange
    RemoteGit.FileStatus.Renamed, RemoteGit.FileStatus.Copied -> Color(0xFFAF52DE)
    RemoteGit.FileStatus.Untracked -> Color(0xFF007AFF)
    RemoteGit.FileStatus.Unmerged -> Color(0xFFFF2D55)
    RemoteGit.FileStatus.Unknown -> Color(0xFF8E8E93)
}

@Composable
private fun ChangedFileRow(file: RemoteGit.ChangedFile, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().background(c.background).clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 9.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(22.dp).clip(RoundedCornerShape(5.dp)).background(statusColor(file.status)), contentAlignment = Alignment.Center) {
            Text(file.status.raw, fontSize = 11.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace, color = Color.White)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(leafOf(file.path), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (file.path.contains('/')) Text(file.path, fontSize = 10.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
        }
        if (file.added > 0) Text("+${file.added}", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Green)
        if (file.deleted > 0) Text("-${file.deleted}", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Red)
        Icon(Icons.Default.ChevronRight, null, tint = c.muted.copy(alpha = 0.6f), modifier = Modifier.size(14.dp))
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
            Icon(Icons.Default.Schedule, null, tint = c.muted, modifier = Modifier.size(26.dp))
            Spacer(Modifier.height(8.dp))
            Text(stringResource(R.string.gt_no_commits), fontSize = 14.sp, color = c.muted)
        }
        return
    }
    var refreshing by remember { mutableStateOf(false) }
    PullToRefreshBox(refreshing, { scope.launch { refreshing = true; model.refresh(); refreshing = false } }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize()) {
            items(model.commits, key = { it.hash }) { commit ->
                val copied = stringResource(R.string.gt_copied, commit.hash)
                Row(
                    Modifier.fillMaxWidth().clickable {
                        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, commit.hash))
                        haptic.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        model.bannerMessage = copied
                    }.padding(horizontal = 16.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        commit.hash.take(7), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.Monospace, color = c.accent,
                        modifier = Modifier.clip(RoundedCornerShape(5.dp)).background(c.accent.copy(alpha = 0.12f)).padding(horizontal = 6.dp, vertical = 3.dp),
                    )
                    Text(commit.message, fontSize = 14.sp, color = c.foreground, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                }
                HorizontalDivider(color = c.border, thickness = 0.5.dp)
            }
        }
    }
}

private const val MaxDiffLineChars = 3000

/** The coloured unified diff of one file, with Copy and a menu to stage or discard it. */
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
    ConvSheet(leafOf(file.path), onDismiss, trailing = {
        if (diffText.isNotEmpty()) Box(Modifier.size(30.dp).clip(CircleShape).clickable {
            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, diffText))
        }, contentAlignment = Alignment.Center) { Icon(Icons.Default.ContentCopy, stringResource(R.string.gt_copy), tint = c.muted, modifier = Modifier.size(17.dp)) }
        Box(Modifier.size(30.dp).clip(CircleShape).clickable {
            menu = MenuSpec(leafOf(file.path), listOf(MenuSection("main", listOf(
                MenuItem("stage", stage, icon = Icons.Default.AddCircleOutline) { onStage(); onDismiss() },
                MenuItem("discard", discard, icon = Icons.Default.Undo, destructive = true) { onDiscard() },
            ))), file.path, Icons.Default.Description)
        }, contentAlignment = Alignment.Center) { Icon(Icons.Default.MoreHoriz, stringResource(R.string.more), tint = c.muted, modifier = Modifier.size(18.dp)) }
    }) {
        Box(Modifier.fillMaxSize().background(c.background)) {
            when {
                loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(44.dp, c.accent) }
                errorText != null -> Column(Modifier.fillMaxSize().padding(24.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(errorText!!, color = c.muted, textAlign = TextAlign.Center)
                    Spacer(Modifier.height(12.dp))
                    Button(onClick = { attempt++ }) { Text(stringResource(R.string.fl_retry)) }
                }
                diffText.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(stringResource(R.string.gt_no_diff), color = c.muted) }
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
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // Lines scroll sideways together, each as wide as the longest so the colour bands line up (7.3 dp per monospace character at 12 sp).
        val lineWidth = maxOf(maxWidth, (longest * 7.3f + 24f).dp)
        Box(Modifier.fillMaxSize().horizontalScroll(rememberScrollState())) {
            LazyColumn(Modifier.width(lineWidth).fillMaxHeight(), contentPadding = androidx.compose.foundation.layout.PaddingValues(vertical = 8.dp)) {
                itemsIndexed(lines) { _, line ->
                    val add = line.startsWith("+") && !line.startsWith("+++")
                    val del = line.startsWith("-") && !line.startsWith("---")
                    val hunk = line.startsWith("@@")
                    val bg = when {
                        add -> Green.copy(alpha = if (c.isLight) 0.14f else 0.20f)
                        del -> Red.copy(alpha = if (c.isLight) 0.14f else 0.20f)
                        hunk -> c.accent.copy(alpha = if (c.isLight) 0.10f else 0.16f)
                        else -> Color.Transparent
                    }
                    val fg = when {
                        add -> if (c.isLight) Color(0xFF0D7326) else Color(0xFF8CF29E)
                        del -> if (c.isLight) Color(0xFFB81A1F) else Color(0xFFFF9494)
                        hunk -> c.accent
                        else -> c.foreground
                    }
                    Text(
                        if (line.isEmpty()) " " else if (line.length > MaxDiffLineChars) line.take(MaxDiffLineChars) + "…" else line,
                        fontSize = 12.sp, fontFamily = FontFamily.Monospace, color = fg, softWrap = false,
                        modifier = Modifier.fillMaxWidth().background(bg).padding(horizontal = 12.dp, vertical = 1.5.dp),
                    )
                }
            }
        }
    }
}

/** Switch to or create a branch. */
@Composable
private fun BranchesSheet(model: GitModel, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var newName by remember { mutableStateOf("") }
    val busy = model.busyAction != null
    val canCreate = newName.isNotBlank() && !busy
    ConvSheet(stringResource(R.string.gt_branches), onDismiss) {
        Row(Modifier.fillMaxWidth().padding(14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).height(38.dp).clip(RoundedCornerShape(9.dp)).background(c.elevated).border(BorderStroke(0.9.dp, c.border), RoundedCornerShape(9.dp)).padding(horizontal = 11.dp), contentAlignment = Alignment.CenterStart) {
                if (newName.isEmpty()) Text(stringResource(R.string.gt_new_branch_hint), fontSize = 14.sp, color = c.muted.copy(alpha = 0.75f), maxLines = 1)
                BasicTextField(newName, { newName = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false), modifier = Modifier.fillMaxWidth())
            }
            Button(enabled = canCreate, onClick = {
                val name = newName.trim()
                scope.launch { if (model.checkout(name, create = true)) { newName = ""; onDismiss() } }
            }) { Text(stringResource(R.string.gt_create)) }
        }
        val local = model.branches.filter { !it.isRemote }
        val remote = model.branches.filter { it.isRemote }
        LazyColumn(Modifier.fillMaxSize()) {
            if (local.isNotEmpty()) {
                item(key = "h-local") { SectionHeader(stringResource(R.string.gt_local_branches)) }
                items(local, key = { it.id }) { BranchRow(it, busy) { scope.launch { if (model.checkout(it.name, create = false)) onDismiss() } } }
            }
            if (remote.isNotEmpty()) {
                item(key = "h-remote") { SectionHeader(stringResource(R.string.gt_remote_branches)) }
                items(remote, key = { it.id }) { BranchRow(it, busy) { scope.launch { if (model.checkout(it.name, create = false)) onDismiss() } } }
            }
        }
    }
}

@Composable
private fun SectionHeader(text: String) {
    Text(text.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = Hub.colors.muted, modifier = Modifier.padding(start = 18.dp, top = 12.dp, bottom = 4.dp))
}

@Composable
private fun BranchRow(branch: RemoteGit.BranchEntry, busy: Boolean, onClick: () -> Unit) {
    val c = Hub.colors
    Row(Modifier.fillMaxWidth().clickable(enabled = !branch.isCurrent && !busy, onClick = onClick).padding(horizontal = 18.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(branch.name, fontSize = 14.sp, fontWeight = if (branch.isCurrent) FontWeight.SemiBold else FontWeight.Normal, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (branch.isCurrent) Icon(Icons.Default.Check, null, tint = c.accent, modifier = Modifier.size(16.dp))
    }
    HorizontalDivider(color = c.border.copy(alpha = 0.6f), thickness = 0.5.dp)
}
