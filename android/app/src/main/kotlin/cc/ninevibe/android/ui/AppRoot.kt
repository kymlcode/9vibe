package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import cc.ninevibe.android.account.WelcomeAuthScreen
import cc.ninevibe.android.conversation.NewTerminalSheet
import cc.ninevibe.android.conversation.TranscriptViewerSheet
import cc.ninevibe.android.conversation.UsageSheet
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.HubTab

/** Three screens: the hub (sessions, desktop, settings), the canvas over it, and adding a computer. */
@Composable
fun AppRoot(model: AppModel) {
    // Pairing is opened through the model (`requestAddComputer`), which asks for an account first.
    LaunchedEffect(Unit) { model.restoreActive() }
    NewTerminalHost(model)
    model.usageComputerId?.let { UsageSheet(model, it) { model.usageComputerId = null } }
    model.transcriptRequest?.let { req ->
        model.session(req.computerId)?.let { s -> TranscriptViewerSheet(s, req.terminalId, req.title) { model.transcriptRequest = null } }
    }
    when {
        // The saved account is still being read (off the main thread): nothing of the app is shown yet.
        !model.authRestored -> androidx.compose.foundation.layout.Box(
            androidx.compose.ui.Modifier.fillMaxSize().background(cc.ninevibe.android.ui.Hub.colors.background),
        )
        // The launch screen of a person who is not signed in (and has not skipped it): the welcome page.
        model.shouldShowWelcomeAuth -> WelcomeAuthScreen(model, gate = false, reason = null)
        model.showPairing -> {
            BackHandler { model.showPairing = false }
            PairScreen(model, onDone = { c -> model.showPairing = false; model.tab = HubTab.Sessions; model.activate(c) }, onBack = { model.showPairing = false })
        }
        model.showCanvas -> CanvasScreen(model, onPairAgain = { model.showCanvas = false; model.requestAddComputer() })
        else -> HubScreen(model, onAdd = { model.requestAddComputer() }, onPairAgain = { model.requestAddComputer() })
    }
    // The sign-in gate over whatever needs an account.
    if (model.showingAuthSheet && !model.shouldShowWelcomeAuth) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { model.cancelOAuth(); model.dismissAuthSheet() },
            properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) { WelcomeAuthScreen(model, gate = true, reason = model.authGatePrompt) }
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
