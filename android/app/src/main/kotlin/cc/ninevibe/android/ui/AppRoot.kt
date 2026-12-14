package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import cc.ninevibe.android.conversation.NewTerminalSheet
import cc.ninevibe.android.conversation.TranscriptViewerSheet
import cc.ninevibe.android.conversation.UsageSheet
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.HubTab

/** Three screens: the hub (sessions, desktop, settings), the canvas over it, and adding a computer. */
@Composable
fun AppRoot(model: AppModel) {
    var pairing by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { model.restoreActive() }
    NewTerminalHost(model)
    model.usageComputerId?.let { UsageSheet(model, it) { model.usageComputerId = null } }
    model.transcriptRequest?.let { req ->
        model.session(req.computerId)?.let { s -> TranscriptViewerSheet(s, req.terminalId, req.title) { model.transcriptRequest = null } }
    }
    when {
        pairing -> {
            BackHandler { pairing = false }
            PairScreen(model, onDone = { c -> pairing = false; model.tab = HubTab.Sessions; model.activate(c) }, onBack = { pairing = false })
        }
        model.showCanvas -> CanvasScreen(model, onPairAgain = { model.showCanvas = false; pairing = true })
        else -> HubScreen(model, onAdd = { pairing = true }, onPairAgain = { pairing = true })
    }
}

/** The new-terminal sheet, over whichever screen asked for it. */
@Composable
private fun NewTerminalHost(model: AppModel) {
    val req = model.newTerminalRequest ?: return
    val session = model.session(req.computer.id) ?: return
    NewTerminalSheet(
        session, req.workspaceName, req.cwd, session.hostTerminals.size + 1,
        onCreate = { name, agent, command, cwd ->
            val id = session.createTerminal(req.workspaceId, cwd, name, agent, command) ?: throw IllegalStateException(session.computer.name)
            req.onCreated(id)
        },
        onResumeHistory = { item -> session.resumeHistoryItem(item, req.workspaceId, req.cwd)?.let(req.onCreated) },
        onDismiss = { model.newTerminalRequest = null },
    )
}
