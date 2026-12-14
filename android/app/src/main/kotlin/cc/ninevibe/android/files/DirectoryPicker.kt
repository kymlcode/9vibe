package cc.ninevibe.android.files

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.conversation.ConvSheet
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.transport.RemoteFiles
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/**
 * Pick a real folder on the computer to make a workspace of (the iPhone's `DirectoryPickerSheet`): breadcrumbs with Up and
 * Home, a search and path-jump field, the folders of the recent workspaces, and a "Choose" button at the bottom.
 */
@Composable
fun DirectoryPickerSheet(session: ComputerSession, onDismiss: () -> Unit, onChoose: suspend (name: String, path: String) -> Unit) {
    val c = Hub.colors
    val scope = rememberCoroutineScope()
    var currentPath by remember { mutableStateOf("") }
    var parentPath by remember { mutableStateOf<String?>(null) }
    var folders by remember { mutableStateOf<List<RemoteFiles.Entry>>(emptyList()) }
    var query by remember { mutableStateOf("") }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf(false) }

    suspend fun load(path: String?) {
        loading = true
        error = null
        try {
            val listing = session.files.list(path, showHidden = false)
            currentPath = listing.path
            parentPath = if (listing.isTop) null else listing.parent
            folders = listing.entries.filter { it.kind == RemoteFiles.Kind.Folder }
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            error = e.message ?: e.toString()
        }
        loading = false
    }
    LaunchedEffect(Unit) { load(null) }

    val currentName = leafOf(currentPath).ifEmpty { currentPath }
    val q = query.trim()
    val shown = if (q.isEmpty() || q.startsWith("/") || q.startsWith("~")) folders else folders.filter { it.name.contains(q, ignoreCase = true) }
    val recent = session.folders.filter { !it.path.isNullOrEmpty() }

    ConvSheet(stringResource(R.string.fl_new_workspace_folder), onDismiss) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val up = parentPath
            Box(Modifier.size(28.dp).clip(CircleShape).clickable(enabled = up != null) { up?.let { scope.launch { load(it) } } }, contentAlignment = Alignment.Center) {
                Icon(Icons.Default.ArrowUpward, stringResource(R.string.fl_parent_folder), tint = if (up != null) c.foreground.copy(alpha = 0.85f) else c.muted.copy(alpha = 0.4f), modifier = Modifier.size(17.dp))
            }
            Box(Modifier.size(28.dp).clip(CircleShape).clickable { scope.launch { load(null) } }, contentAlignment = Alignment.Center) {
                Icon(Icons.Default.Home, stringResource(R.string.fl_home_folder), tint = c.foreground.copy(alpha = 0.85f), modifier = Modifier.size(17.dp))
            }
            val crumbs = remember(currentPath) { breadcrumbs(currentPath) }
            val scroll = rememberScrollState()
            LaunchedEffect(currentPath) { scroll.scrollTo(scroll.maxValue) }
            Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                crumbs.forEachIndexed { i, (label, path) ->
                    if (i > 0) Icon(Icons.Default.ChevronRight, null, tint = c.muted, modifier = Modifier.size(12.dp))
                    val last = i == crumbs.lastIndex
                    Text(label, fontSize = 12.sp, fontWeight = if (last) FontWeight.SemiBold else FontWeight.Normal, color = if (last) c.foreground else c.muted, maxLines = 1,
                        modifier = Modifier.clip(RoundedCornerShape(4.dp)).clickable { scope.launch { load(path) } }.padding(horizontal = 3.dp, vertical = 4.dp))
                }
            }
        }
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp).padding(bottom = 10.dp).height(36.dp).clip(RoundedCornerShape(8.dp)).background(c.elevated)
                .border(BorderStroke(1.dp, c.border), RoundedCornerShape(8.dp)).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.Default.Search, null, tint = c.muted, modifier = Modifier.size(17.dp))
            Box(Modifier.weight(1f)) {
                if (query.isEmpty()) Text(stringResource(R.string.fl_picker_search), fontSize = 14.sp, color = c.muted.copy(alpha = 0.75f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                BasicTextField(
                    query, { query = it }, singleLine = true, textStyle = TextStyle(color = c.foreground, fontSize = 14.sp), cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go, autoCorrectEnabled = false),
                    keyboardActions = KeyboardActions(onGo = { if (q.startsWith("/") || q.startsWith("~")) scope.launch { load(q) } }), modifier = Modifier.fillMaxWidth(),
                )
            }
            if (query.isNotEmpty()) Icon(Icons.Default.Cancel, stringResource(R.string.fl_clear), tint = c.muted, modifier = Modifier.size(18.dp).clip(CircleShape).clickable { query = "" })
        }
        if (recent.isNotEmpty()) Column(Modifier.padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(stringResource(R.string.fl_recent), fontSize = 10.5.sp, fontWeight = FontWeight.SemiBold, color = c.muted, modifier = Modifier.padding(horizontal = 16.dp))
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                recent.forEach { ws ->
                    val path = ws.path ?: return@forEach
                    Row(
                        Modifier.widthIn(max = 170.dp).clip(RoundedCornerShape(8.dp)).background(c.surface).border(BorderStroke(1.dp, c.border), RoundedCornerShape(8.dp))
                            .clickable { scope.launch { load(path) } }.padding(horizontal = 10.dp, vertical = 7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Default.Folder, null, tint = c.muted, modifier = Modifier.size(14.dp))
                        Spacer(Modifier.width(7.dp))
                        Column {
                            Text(ws.name, fontSize = 12.sp, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(path, fontSize = 10.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                        }
                    }
                }
            }
        }
        error?.let { Text(it, fontSize = 12.sp, color = Color(0xFFFF3B30), modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 6.dp)) }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when {
                loading && folders.isEmpty() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GeometricLoader(36.dp, c.accent) }
                shown.isEmpty() -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(Icons.Default.Folder, null, tint = c.muted, modifier = Modifier.size(26.dp))
                    Spacer(Modifier.height(6.dp))
                    Text(stringResource(R.string.fl_no_subfolders), fontSize = 14.sp, color = c.muted)
                }
                else -> LazyColumn(Modifier.fillMaxSize()) {
                    items(shown, key = { it.path }) { entry ->
                        Row(Modifier.fillMaxWidth().clickable { query = ""; scope.launch { load(entry.path) } }.padding(horizontal = 16.dp, vertical = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            Icon(Icons.Default.Folder, null, tint = c.muted, modifier = Modifier.size(22.dp))
                            Text(entry.name, fontSize = 16.sp, color = c.foreground.copy(alpha = 0.92f), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Icon(Icons.Default.ChevronRight, null, tint = c.muted.copy(alpha = 0.6f), modifier = Modifier.size(14.dp))
                        }
                    }
                }
            }
        }
        Column(Modifier.fillMaxWidth().background(c.surface).padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (currentPath.isNotEmpty()) Text(currentPath, fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
            val enabled = !creating && currentPath.isNotEmpty()
            Box(
                Modifier.fillMaxWidth().height(44.dp).clip(RoundedCornerShape(10.dp)).background(c.accent.copy(alpha = if (currentPath.isEmpty()) 0.4f else 1f))
                    .clickable(enabled = enabled) {
                        if (currentPath.isEmpty()) return@clickable
                        creating = true
                        error = null
                        scope.launch {
                            try { onChoose(currentName, currentPath); onDismiss() } catch (e: CancellationException) { throw e } catch (e: Exception) {
                                error = e.message ?: e.toString()
                                creating = false
                            }
                        }
                    },
                contentAlignment = Alignment.Center,
            ) {
                if (creating) GeometricLoader(20.dp, Color.White)
                else Text(stringResource(R.string.fl_choose, currentName), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = Color.White)
            }
        }
    }
}
