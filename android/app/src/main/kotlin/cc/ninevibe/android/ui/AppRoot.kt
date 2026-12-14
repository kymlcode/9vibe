package cc.ninevibe.android.ui

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import cc.ninevibe.android.model.AppModel

/** Three screens: the computers, adding one, one computer. */
@Composable
fun AppRoot(model: AppModel) {
    var pairing by rememberSaveable { mutableStateOf(false) }
    val open = model.open
    when {
        open != null -> {
            BackHandler { model.close() }
            ComputerScreen(model, open, onBack = { model.close() }, onPairAgain = { model.close(); pairing = true })
        }
        pairing -> {
            BackHandler { pairing = false }
            PairScreen(model, onDone = { c -> pairing = false; model.openComputer(c) }, onBack = { pairing = false })
        }
        else -> ComputersScreen(model, onAdd = { pairing = true })
    }
}
