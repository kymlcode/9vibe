package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.HubTab

/** Three screens: the hub (sessions, desktop, settings), the canvas over it, and adding a computer. */
@Composable
fun AppRoot(model: AppModel) {
    var pairing by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { model.restoreActive() }
    when {
        pairing -> {
            BackHandler { pairing = false }
            PairScreen(model, onDone = { c -> pairing = false; model.tab = HubTab.Sessions; model.activate(c) }, onBack = { pairing = false })
        }
        model.showCanvas -> CanvasScreen(model, onPairAgain = { model.showCanvas = false; pairing = true })
        else -> HubScreen(model, onAdd = { pairing = true }, onPairAgain = { pairing = true })
    }
}
