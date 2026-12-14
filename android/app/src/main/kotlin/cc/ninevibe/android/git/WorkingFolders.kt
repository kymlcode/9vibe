package cc.ninevibe.android.git

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.ConvSheet
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.MenuItem
import cc.ninevibe.android.ui.MenuSection
import cc.ninevibe.android.ui.MenuSpec
import cc.ninevibe.android.ui.VibeMenuSheet
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.WorktreeEntry
import cc.ninevibe.transport.WorktreeLosses
import cc.ninevibe.transport.losses
import cc.ninevibe.transport.removeWorktree
import cc.ninevibe.transport.worktrees
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** The branch of a session that has a folder of its own. */
@Composable
fun BranchLabel(branch: String, color: Color = Hub.colors.muted, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
        Icon(Icons.Default.AccountTree, null, tint = color, modifier = Modifier.size(10.dp))
        Text(branch, fontSize = 11.sp, color = color, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
    }
}

/**
 * Every working folder of a project (a copy on its own branch, so that several agents can change the same project at once):
 * start an agent there, or delete the ones made for a task. The person's own folders are never offered for deletion.
 */
@Composable
fun WorkingFoldersSheet(session: ComputerSession, project: String, onNewAgent: (String) -> Unit, onDismiss: () -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var folders by remember { mutableStateOf<List<WorktreeEntry>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<Pair<WorktreeEntry, WorktreeLosses>?>(null) }
    var busy by remember { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf<MenuSpec?>(null) }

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

    ConvSheet(stringResource(R.string.gt_working_folders), onDismiss) {
        val list = folders
        when {
            list == null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(36.dp, c.accent) }
            list.isEmpty() -> Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                Icon(Icons.Default.AccountTree, null, tint = c.muted, modifier = Modifier.size(34.dp))
                Spacer(Modifier.height(10.dp))
                Text(stringResource(if (error == null) R.string.gt_no_folders else R.string.gt_cant_show_folders), color = c.foreground, fontSize = 17.sp, fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold, textAlign = TextAlign.Center)
                Spacer(Modifier.height(6.dp))
                Text(error ?: stringResource(R.string.gt_no_folders_hint), color = c.muted, fontSize = 13.sp, textAlign = TextAlign.Center)
            }
            else -> Column(Modifier.fillMaxSize()) {
                LazyColumn(Modifier.weight(1f)) {
                    items(list, key = { it.id }) { entry ->
                        val names = session.hostTerminals.filter { it.git?.worktree?.path == entry.path }.map { it.name }
                        Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                Text(entry.branch ?: stringResource(R.string.gt_no_branch), fontSize = 16.sp, color = c.foreground, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                                Text(if (names.isEmpty()) entry.path else names.joinToString(", "), fontSize = 12.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                            }
                            Spacer(Modifier.width(8.dp))
                            if (busy == entry.id) GeometricLoader(18.dp, c.accent)
                            else Box(Modifier.size(36.dp).clip(CircleShape).clickable {
                                val newAgent = context.getString(R.string.gt_new_agent_here)
                                val delete = context.getString(R.string.gt_delete_folder)
                                menu = MenuSpec(
                                    entry.branch ?: context.getString(R.string.gt_no_branch),
                                    listOf(MenuSection("main", buildList {
                                        add(MenuItem("new", newAgent, icon = Icons.Default.Add) { onNewAgent(entry.path); onDismiss() })
                                        // The person's own working folders are theirs to delete.
                                        if (entry.isTask) add(MenuItem("delete", delete, icon = Icons.Default.Delete, destructive = true) { ask(entry) })
                                    })),
                                    entry.path, Icons.Default.AccountTree,
                                )
                            }, contentAlignment = Alignment.Center) { Icon(Icons.Default.MoreHoriz, stringResource(R.string.gt_folder_actions), tint = c.muted) }
                        }
                        HorizontalDivider(color = c.border, thickness = 0.5.dp)
                    }
                }
                error?.let { Text(it, color = Color(0xFFFF3B30), fontSize = 12.sp, modifier = Modifier.fillMaxWidth().padding(16.dp)) }
            }
        }
    }
    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    deleting?.let { (entry, losses) ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.gt_delete_folder_q)) },
            text = { Text(losses.text(entry.branch)) },
            confirmButton = { TextButton(onClick = { deleting = null; delete(entry, losses) }) { Text(stringResource(R.string.gt_delete_folder), color = Color(0xFFFF3B30)) } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
}
