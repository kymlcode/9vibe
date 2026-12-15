package cc.ninevibe.android.git

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsBarText
import cc.ninevibe.android.design.ToolsCellDivider
import cc.ninevibe.android.design.ToolsIcons
import cc.ninevibe.android.design.ToolsInsetGroup
import cc.ninevibe.android.design.ToolsLoader
import cc.ninevibe.android.design.ToolsLoaderSize
import cc.ninevibe.android.design.ToolsNavSheet
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.ToolsUnavailable
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.WorktreeEntry
import cc.ninevibe.transport.WorktreeLosses
import cc.ninevibe.transport.losses
import cc.ninevibe.transport.removeWorktree
import cc.ninevibe.transport.worktrees
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** The branch of a session that has a folder of its own (`BranchLabel`: icon 9, text 11, spacing 3). */
@Composable
fun BranchLabel(branch: String, color: Color = Hub.colors.muted, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        SfIcon("arrow.triangle.branch", 9f, color)
        Text(branch, style = VibeType.system(11f), color = color, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
    }
}

/**
 * Every working folder of a project (a copy on its own branch, so that several agents can change the same project at once):
 * start an agent there, or delete the ones made for a task. The person's own folders are never offered for deletion. Built like the
 * iPhone's `WorkingFoldersSheet`: a navigation sheet (medium and large) over the system's grouped list, Done at the trailing edge.
 */
@Composable
fun WorkingFoldersSheet(session: ComputerSession, project: String, onNewAgent: (String) -> Unit, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var folders by remember { mutableStateOf<List<WorktreeEntry>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<Pair<WorktreeEntry, WorktreeLosses>?>(null) }
    var busy by remember { mutableStateOf<String?>(null) }
    var menuFor by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        try { folders = session.git.worktrees(project).filter { !it.isMain } } catch (e: CancellationException) { throw e } catch (e: Exception) {
            folders = emptyList()
            error = GitModel.describe(e)
        }
    }
    LaunchedEffect(project) { load() }

    fun ask(entry: WorktreeEntry) {
        error = null
        busy = entry.id
        scope.launch {
            try { deleting = entry to session.git.losses(entry.path, project) } catch (e: CancellationException) { throw e } catch (e: Exception) { error = GitModel.describe(e) }
            busy = null
        }
    }
    fun delete(entry: WorktreeEntry, losses: WorktreeLosses) {
        busy = entry.id
        scope.launch {
            try {
                session.git.removeWorktree(entry.path, project, entry.branch, losses)
                session.refresh()
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = GitModel.describe(e) }
            load()
            busy = null
        }
    }

    val grouped = ToolsSystem.groupedBackground(c.isLight)
    ToolsNavSheet(
        stringResource(R.string.gt_working_folders), onDismiss, container = grouped, medium = true,
        trailing = { ToolsBarText(stringResource(R.string.ac_done), onDismiss, bold = true) },
    ) {
        val list = folders
        when {
            list == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.regular) }
            list.isEmpty() -> ToolsUnavailable(
                "arrow.triangle.branch",
                stringResource(if (error == null) R.string.gt_no_folders else R.string.gt_cant_show_folders),
                error ?: stringResource(R.string.gt_no_folders_hint),
            )
            else -> Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 8.dp)) {
                ToolsInsetGroup(footer = error?.let { text -> { Text(text, style = VibeType.footnote, color = VibeSystemColors.red.of(c.isLight)) } }) {
                    list.forEachIndexed { index, entry ->
                        if (index > 0) ToolsCellDivider()
                        val names = session.hostTerminals.filter { it.git?.worktree?.path == entry.path }.map { it.name }
                        Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(entry.branch ?: stringResource(R.string.gt_no_branch), style = VibeType.body, color = c.foreground, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                                Text(if (names.isEmpty()) entry.path else names.joinToString(", "), style = VibeType.caption, color = ToolsSystem.secondaryLabel(c.isLight), maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                            }
                            if (busy == entry.id) ToolsLoader(ToolsLoaderSize.small)
                            else Box {
                                Box(Modifier.size(36.dp).plainClick(label = stringResource(R.string.gt_folder_actions)) { menuFor = entry.id }, contentAlignment = Alignment.Center) { SfIcon("ellipsis", 17f, c.accent) }
                                // The system's Menu: a popup beside the button, as on the iPhone.
                                DropdownMenu(expanded = menuFor == entry.id, onDismissRequest = { menuFor = null }) {
                                    DropdownMenuItem(
                                        text = { Text(stringResource(R.string.gt_new_agent_here), style = VibeType.body) },
                                        leadingIcon = { SfIcon("plus", 17f, c.foreground) },
                                        onClick = { menuFor = null; onNewAgent(entry.path); onDismiss() },
                                    )
                                    // The person's own working folders are theirs to delete.
                                    if (entry.isTask) DropdownMenuItem(
                                        text = { Text(stringResource(R.string.gt_delete_folder), style = VibeType.body, color = VibeSystemColors.red.of(c.isLight)) },
                                        leadingIcon = { SfIcon("trash", 17f, VibeSystemColors.red.of(c.isLight)) },
                                        onClick = { menuFor = null; ask(entry) },
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    deleting?.let { (entry, losses) ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.gt_delete_folder_q)) },
            text = { Text(losses.text(entry.branch)) },
            confirmButton = { TextButton(onClick = { deleting = null; delete(entry, losses) }) { Text(stringResource(R.string.gt_delete_folder), color = VibeSystemColors.red.of(c.isLight)) } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}
