package cc.ninevibe.android.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.HubTab
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeSystemColors
import androidx.compose.foundation.layout.offset
import cc.ninevibe.android.ui.displayName

/** Settings, Computers (the iPhone's `T3SettingsComputersPane`): the paired computers, adding one, and the clipboard sync. */
@Composable
internal fun ComputersPane(model: AppModel, onAdd: () -> Unit, rename: (Computer) -> Unit, delete: (Computer) -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 44.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        SettingsSection(title = stringResource(R.string.computers_title)) {
            if (model.computers.isEmpty()) {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.no_computers_title), style = VibeType.body.copy(fontWeight = FontWeight.Medium), color = c.foreground)
                    Text(stringResource(R.string.st_no_computers_body), style = VibeType.footnote, color = c.muted)
                }
            } else model.computers.forEachIndexed { i, comp ->
                if (i > 0) SettingsDivider()
                ComputerRow(model, comp, rename, delete)
            }
            SettingsDivider()
            SettingsRow(sfIcon("plus"), stringResource(R.string.add_computer), showChevron = false, onClick = onAdd)
        }
        SettingsSection(title = stringResource(R.string.cv_clipboard_section), footer = stringResource(R.string.cv_clipboard_footer)) {
            SettingsSwitchRow(sfIcon("doc.on.clipboard"), stringResource(R.string.cv_clipboard_sync), null, model.clipboardSyncEnabled, model::chooseClipboardSync)
        }
    }
}

@Composable
private fun ComputerRow(model: AppModel, comp: Computer, rename: (Computer) -> Unit, delete: (Computer) -> Unit) {
    val c = Hub.colors
    val connected = model.session(comp.id)?.phase == Phase.Connected
    var menu by remember { mutableStateOf(false) }
    val gate = stringResource(R.string.ac_gate_connect)
    val openIt = {
        model.requireSignIn(gate) { model.activate(comp, connect = true); model.settingsPane = null; model.tab = HubTab.Sessions }
    }
    Row(
        Modifier.fillMaxWidth().defaultMinSize(minHeight = 62.dp).clickable { openIt() }.padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(24.dp), contentAlignment = Alignment.Center) {
            Icon(sfIcon("desktopcomputer"), null, tint = c.foreground.copy(alpha = 0.92f), modifier = Modifier.size(21.dp))
            Box(Modifier.align(Alignment.BottomEnd).offset(2.dp, 2.dp).size(7.dp).clip(CircleShape).background(if (connected) VibeSystemColors.green.of(c.isLight) else c.muted.copy(alpha = 0.45f)))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(displayName(comp), style = VibeType.body, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(comp.serverUrl, style = VibeType.footnote, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (connected) Text(stringResource(R.string.st_connected), style = VibeType.caption.copy(fontWeight = FontWeight.Medium), color = VibeSystemColors.green.of(c.isLight))
        Box {
            Box(Modifier.size(32.dp).clickable { menu = true }, contentAlignment = Alignment.Center) {
                Icon(sfIcon("ellipsis"), null, tint = c.muted, modifier = Modifier.size(18.dp))
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text(stringResource(R.string.st_open_in_workspace)) }, { menu = false; openIt() }, leadingIcon = { Icon(sfIcon("bolt.fill"), null) })
                DropdownMenuItem({ Text(stringResource(R.string.hub_rename_computer)) }, { menu = false; rename(comp) }, leadingIcon = { Icon(sfIcon("pencil"), null) })
                DropdownMenuItem({ Text(stringResource(R.string.hub_delete), color = VibeSystemColors.red.of(c.isLight)) }, { menu = false; delete(comp) }, leadingIcon = { Icon(sfIcon("trash"), null, tint = VibeSystemColors.red.of(c.isLight)) })
            }
        }
    }
}
