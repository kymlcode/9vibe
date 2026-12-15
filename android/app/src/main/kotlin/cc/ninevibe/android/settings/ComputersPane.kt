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
import cc.ninevibe.android.ui.displayName

/** Settings, Computers (the iPhone's `T3SettingsComputersPane`): the paired computers, adding one, and the clipboard sync. */
@Composable
internal fun ComputersPane(model: AppModel, onAdd: () -> Unit, rename: (Computer) -> Unit, delete: (Computer) -> Unit) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 44.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        SettingsSection(title = stringResource(R.string.computers_title)) {
            if (model.computers.isEmpty()) {
                Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(R.string.no_computers_title), fontSize = 16.sp, fontWeight = FontWeight.Medium, color = c.foreground)
                    Text(stringResource(R.string.st_no_computers_body), fontSize = 13.sp, color = c.muted)
                }
            } else model.computers.forEachIndexed { i, comp ->
                if (i > 0) SettingsDivider()
                ComputerRow(model, comp, rename, delete)
            }
            SettingsDivider()
            SettingsRow(Icons.Default.Add, stringResource(R.string.add_computer), showChevron = false, onClick = onAdd)
        }
        SettingsSection(title = stringResource(R.string.cv_clipboard_section), footer = stringResource(R.string.cv_clipboard_footer)) {
            SettingsSwitchRow(Icons.Default.ContentPaste, stringResource(R.string.cv_clipboard_sync), null, model.clipboardSyncEnabled, model::chooseClipboardSync)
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
            Icon(Icons.Default.DesktopMac, null, tint = c.foreground.copy(alpha = 0.92f), modifier = Modifier.size(22.dp))
            Box(Modifier.align(Alignment.BottomEnd).size(7.dp).clip(CircleShape).background(if (connected) Color(0xFF34C759) else c.muted.copy(alpha = 0.45f)))
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(displayName(comp), fontSize = 16.sp, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(comp.serverUrl, fontSize = 13.sp, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (connected) Text(stringResource(R.string.st_connected), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = Color(0xFF34C759))
        Box {
            Box(Modifier.size(32.dp).clip(CircleShape).clickable { menu = true }, contentAlignment = Alignment.Center) {
                Icon(Icons.Default.MoreHoriz, null, tint = c.muted, modifier = Modifier.size(20.dp))
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text(stringResource(R.string.st_open_in_workspace)) }, { menu = false; openIt() }, leadingIcon = { Icon(Icons.Default.Bolt, null) })
                DropdownMenuItem({ Text(stringResource(R.string.hub_rename_computer)) }, { menu = false; rename(comp) }, leadingIcon = { Icon(Icons.Default.Edit, null) })
                DropdownMenuItem({ Text(stringResource(R.string.hub_delete), color = Color(0xFFFF3B30)) }, { menu = false; delete(comp) }, leadingIcon = { Icon(Icons.Default.Delete, null, tint = Color(0xFFFF3B30)) })
            }
        }
    }
}
