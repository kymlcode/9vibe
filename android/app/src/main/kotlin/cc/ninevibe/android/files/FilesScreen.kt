package cc.ninevibe.android.files

import cc.ninevibe.android.design.ContinuousShape
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.ArrowUpward
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.FolderZip
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.NoteAdd
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.R
import cc.ninevibe.android.design.SfIcon
import cc.ninevibe.android.design.ToolsLoader
import cc.ninevibe.android.design.ToolsLoaderSize
import cc.ninevibe.android.design.ToolsProminentButton
import cc.ninevibe.android.design.ToolsSystem
import cc.ninevibe.android.design.VibeRadius
import cc.ninevibe.android.design.VibeStroke
import cc.ninevibe.android.design.VibeSystemColors
import cc.ninevibe.android.design.VibeType
import cc.ninevibe.android.design.VibeType.monospaced
import cc.ninevibe.android.design.VibeType.tabular
import cc.ninevibe.android.design.plainClick
import cc.ninevibe.android.design.toolsBox
import androidx.compose.foundation.layout.heightIn
import cc.ninevibe.android.git.GitSheet
import cc.ninevibe.android.model.ComputerSession
import cc.ninevibe.android.model.Phase
import cc.ninevibe.android.ui.GeometricLoader
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.ui.MenuItem
import cc.ninevibe.android.ui.MenuSection
import cc.ninevibe.android.ui.MenuSpec
import cc.ninevibe.android.ui.SwipeAction
import cc.ninevibe.android.ui.SwipeActionsRow
import cc.ninevibe.android.ui.VibeMenuSheet
import cc.ninevibe.transport.FilesModel
import cc.ninevibe.transport.RemoteFiles
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Browse and change the computer's files: breadcrumbs with Up and Home, a search and path-jump bar with its scopes (folder, find
 * files, search code), the recent folders, and a plain list that opens text files and pictures in a viewer (the iPhone's
 * `FilesView` in a canvas block). Names and contents come from the computer and are shown as text: no markup, no links.
 */
@OptIn(ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun FilesBrowser(session: ComputerSession, startPath: String?, onPathChange: (String) -> Unit) {
    val c = Hub.colors
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val model = remember(session) { FilesModel(session.files, ImageDecoding::decode) }.observed()
    var viewing by remember { mutableStateOf<RemoteFiles.Entry?>(null) }
    var query by remember { mutableStateOf("") }
    var searchScope by remember { mutableStateOf(FilesModel.SearchScope.Folder) }
    var caseSensitive by remember { mutableStateOf(false) }
    var showingGit by remember { mutableStateOf(false) }
    var creatingFolder by remember { mutableStateOf<Boolean?>(null) }
    var renaming by remember { mutableStateOf<RemoteFiles.Entry?>(null) }
    var deleting by remember { mutableStateOf<RemoteFiles.Entry?>(null) }
    var menu by remember { mutableStateOf<MenuSpec?>(null) }
    var refreshing by remember { mutableStateOf(false) }

    val loadedPath = (model.folder as? FilesModel.FolderState.Loaded)?.listing?.path
    LaunchedEffect(model) {
        model.open(startPath)
        if (startPath != null && model.folder is FilesModel.FolderState.Failed) model.open(null)
    }
    LaunchedEffect(loadedPath) { loadedPath?.let(onPathChange) }
    // The connection was replaced while this was open: bring the list up to date instead of leaving stale content.
    val connected = session.phase == Phase.Connected
    var wasConnected by remember { mutableStateOf(connected) }
    LaunchedEffect(connected) { if (connected && !wasConnected) model.reload(); wasConnected = connected }
    val caseKey = searchScope == FilesModel.SearchScope.Code && caseSensitive
    LaunchedEffect(query, searchScope, caseKey, loadedPath) {
        val q = query.trim()
        if (searchScope == FilesModel.SearchScope.Folder || q.isEmpty() || q.startsWith("/") || q.startsWith("~")) { model.clearProjectSearch(); return@LaunchedEffect }
        delay(240)
        model.runProjectSearch(q, searchScope, caseSensitive)
    }

    val menuTitle = stringResource(R.string.fl_menu_title)
    val newFile = stringResource(R.string.fl_new_file)
    val newFolder = stringResource(R.string.fl_new_folder)
    val showHidden = stringResource(R.string.fl_show_hidden)
    val refresh = stringResource(R.string.fl_refresh)
    val actionsSpec = MenuSpec(
        menuTitle, listOf(
            MenuSection("new", listOf(
                MenuItem("new-file", newFile, icon = Icons.Default.NoteAdd) { creatingFolder = false },
                MenuItem("new-folder", newFolder, icon = Icons.Default.CreateNewFolder) { creatingFolder = true },
            )),
            MenuSection("view", listOf(
                MenuItem("hidden", showHidden, icon = if (model.showHidden) Icons.Default.Visibility else Icons.Default.VisibilityOff, selected = model.showHidden) { scope.launch { model.toggleHidden() } },
                MenuItem("refresh", refresh, icon = Icons.Default.Refresh) { scope.launch { model.reload() } },
            )),
        ), loadedPath, Icons.Default.Folder,
    )

    Box(Modifier.fillMaxSize().background(c.background)) {
        when (val folder = model.folder) {
            FilesModel.FolderState.Loading -> Column(Modifier.fillMaxSize()) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), horizontalArrangement = Arrangement.End) { MenuButton(stringResource(R.string.more), null) { menu = actionsSpec } }
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { ToolsLoader(ToolsLoaderSize.large) }
            }
            is FilesModel.FolderState.Failed -> Column(Modifier.fillMaxSize().padding(28.dp), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                Text(failureText(folder.failure), style = VibeType.body, color = c.foreground, textAlign = TextAlign.Center)
                Spacer(Modifier.height(14.dp))
                ToolsProminentButton(stringResource(R.string.fl_retry), { scope.launch { model.reload() } })
            }
            is FilesModel.FolderState.Loaded -> {
                val listing = folder.listing
                BoxWithConstraints(Modifier.fillMaxSize()) {
                    val boxHeight = maxHeight
                    val compact = boxHeight < 260.dp
                    Column(Modifier.fillMaxSize()) {
                        BreadcrumbBar(listing, compact, onUp = { query = ""; scope.launch { model.up() } }, onHome = { query = ""; scope.launch { model.open(null) } },
                            onOpen = { query = ""; scope.launch { model.open(it) } }, onGit = { showingGit = true }, onMenu = { menu = actionsSpec })
                        if (boxHeight >= 135.dp) SearchBar(
                            query, { query = it }, searchScope, { searchScope = it }, caseSensitive, { caseSensitive = !caseSensitive }, compact,
                            onSubmit = {
                                val q = query.trim()
                                if (q.startsWith("/") || q.startsWith("~")) scope.launch { model.open(q); if (model.notice == null) query = "" }
                                else if (searchScope != FilesModel.SearchScope.Folder) scope.launch { model.runProjectSearch(q, searchScope, caseSensitive) }
                            },
                            onClear = { query = ""; model.clearProjectSearch() },
                        )
                        if (!compact && query.isEmpty() && searchScope == FilesModel.SearchScope.Folder) RecentFolders(session) { query = ""; scope.launch { model.open(it) } }
                        val trimmed = query.trim()
                        val projectSearch = searchScope != FilesModel.SearchScope.Folder && trimmed.isNotEmpty() && !query.startsWith("/") && !query.startsWith("~")
                        val entries = if (trimmed.isEmpty() || query.startsWith("/") || query.startsWith("~")) listing.entries else listing.entries.filter { it.name.contains(trimmed, ignoreCase = true) }
                        Box(Modifier.weight(1f).fillMaxWidth()) {
                            when {
                                projectSearch -> ProjectSearchResults(model, searchScope, trimmed) { viewing = it }
                                entries.isEmpty() -> EmptyNote("folder", stringResource(if (query.isEmpty()) R.string.fl_no_items else R.string.fl_no_match))
                                else -> PullToRefreshBox(refreshing, { scope.launch { refreshing = true; model.reload(); refreshing = false } }, Modifier.fillMaxSize()) {
                                    LazyColumn(Modifier.fillMaxSize(), state = rememberLazyListState()) {
                                        items(entries, key = { it.path }) { entry ->
                                            EntryRow(
                                                entry, compact,
                                                onClick = { if (entry.kind == RemoteFiles.Kind.Folder) { query = ""; scope.launch { model.open(entry.path) } } else viewing = entry },
                                                onLongClick = { menu = entryMenu(context, entry, onRename = { renaming = entry }, onDelete = { deleting = entry }) },
                                                onRename = { renaming = entry }, onDelete = { deleting = entry },
                                            )
                                        }
                                        if (listing.truncated) item(key = "truncated") {
                                            Text(stringResource(R.string.fl_truncated), style = VibeType.caption, color = c.muted, modifier = Modifier.padding(horizontal = 16.dp, vertical = 11.dp))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    menu?.let { VibeMenuSheet(it, onDismiss = { menu = null }) }
    viewing?.let { FileViewerSheet(it, model, onDismiss = { viewing = null }) }
    if (showingGit) GitSheet(session, loadedPath ?: startPath) { showingGit = false }
    creatingFolder?.let { isFolder ->
        var name by remember { mutableStateOf("") }
        TextDialog(
            stringResource(if (isFolder) R.string.fl_new_folder else R.string.fl_new_file), stringResource(if (isFolder) R.string.fl_folder_name else R.string.fl_file_name),
            name, { name = it }, stringResource(R.string.fl_create), onDismiss = { creatingFolder = null },
        ) { creatingFolder = null; scope.launch { model.createItem(name, isFolder) } }
    }
    renaming?.let { entry ->
        var text by remember(entry.path) { mutableStateOf(entry.name) }
        TextDialog(stringResource(R.string.fl_rename), stringResource(R.string.fl_new_name), text, { text = it }, stringResource(R.string.save), onDismiss = { renaming = null }) {
            renaming = null; scope.launch { model.rename(entry, text) }
        }
    }
    deleting?.let { entry ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.fl_delete_q, entry.name)) },
            text = { Text(stringResource(if (entry.kind == RemoteFiles.Kind.Folder) R.string.fl_delete_folder_msg else R.string.fl_delete_file_msg)) },
            confirmButton = { TextButton(onClick = { deleting = null; scope.launch { model.delete(entry) } }) { Text(stringResource(R.string.fl_delete), color = Color(0xFFFF3B30)) } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text(stringResource(R.string.cancel)) } },
        )
    }
    model.notice?.let { failure ->
        AlertDialog(
            onDismissRequest = { model.notice = null },
            title = { Text(stringResource(R.string.fl_couldnt_load)) },
            text = { Text(failureText(failure)) },
            confirmButton = { TextButton(onClick = { model.notice = null }) { Text(stringResource(R.string.ok)) } },
        )
    }
}

private fun entryMenu(context: Context, entry: RemoteFiles.Entry, onRename: () -> Unit, onDelete: () -> Unit): MenuSpec {
    val rename = context.getString(R.string.fl_rename)
    val copy = context.getString(R.string.fl_copy_path)
    val delete = context.getString(R.string.fl_delete)
    return MenuSpec(
        entry.name, listOf(
            MenuSection("main", listOf(
                MenuItem("rename", rename, icon = Icons.Default.Edit) { onRename() },
                MenuItem("copy", copy, icon = Icons.Default.ContentCopy) {
                    (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, entry.path))
                },
            )),
            MenuSection("delete", listOf(MenuItem("delete", delete, icon = Icons.Default.Delete, destructive = true) { onDelete() })),
        ), entry.path, if (entry.kind == RemoteFiles.Kind.Folder) Icons.Default.Folder else Icons.Default.Description,
    )
}

/** A plain icon button of the toolbar strip: [size] square hit area, the glyph at SwiftUI font size [glyph]. */
@Composable
private fun ToolButton(name: String, label: String, size: Dp, glyph: Float, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Hub.colors
    Box(Modifier.size(size).plainClick(enabled = enabled, label = label, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon(name, glyph, if (enabled) c.foreground.copy(alpha = 0.88f) else c.muted.copy(alpha = 0.4f))
    }
}

/** The "more" button of the file actions (`ellipsis.circle`, 15 medium, foreground at 0.85); [size] null is the bare glyph. */
@Composable
private fun MenuButton(label: String, size: Dp?, onClick: () -> Unit) {
    val c = Hub.colors
    Box((if (size != null) Modifier.size(size) else Modifier).plainClick(label = label, onClick = onClick), contentAlignment = Alignment.Center) {
        SfIcon("ellipsis.circle", 15f, c.foreground.copy(alpha = 0.85f))
    }
}

@Composable
private fun BreadcrumbBar(
    listing: RemoteFiles.Listing, compact: Boolean, onUp: () -> Unit, onHome: () -> Unit, onOpen: (String) -> Unit, onGit: () -> Unit, onMenu: () -> Unit,
) {
    val c = Hub.colors
    val crumbs = remember(listing.path) { breadcrumbs(listing.path) }
    val scroll = rememberScrollState()
    LaunchedEffect(listing.path) { scroll.scrollTo(scroll.maxValue) }
    val side = if (compact) 24.dp else 28.dp
    val glyph = if (compact) 12.5f else 14f
    Row(
        Modifier.fillMaxWidth().padding(horizontal = if (compact) 10.dp else 14.dp, vertical = if (compact) 4.dp else 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (compact) 6.dp else 8.dp),
    ) {
        ToolButton("arrow.up", stringResource(R.string.fl_parent_folder), side, glyph, enabled = !listing.isTop, onClick = onUp)
        ToolButton("house", stringResource(R.string.fl_home_folder), side, glyph, onClick = onHome)
        Row(Modifier.weight(1f).horizontalScroll(scroll), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            crumbs.forEachIndexed { i, (label, path) ->
                if (i > 0) SfIcon("chevron.right", 9f, c.muted)
                val last = i == crumbs.lastIndex
                Box(Modifier.height(side).plainClick { onOpen(path) }, contentAlignment = Alignment.Center) {
                    Text(label, style = VibeType.caption, fontWeight = if (last) FontWeight.SemiBold else FontWeight.Normal, color = if (last) c.foreground else c.muted, maxLines = 1)
                }
            }
        }
        Box(Modifier.size(side).plainClick(label = stringResource(R.string.fl_source_control), onClick = onGit), contentAlignment = Alignment.Center) {
            SfIcon("arrow.triangle.branch", if (compact) 13f else 14.5f, c.foreground.copy(alpha = 0.85f))
        }
        MenuButton(stringResource(R.string.more), side, onMenu)
    }
}

@Composable
private fun SearchBar(
    query: String, onQuery: (String) -> Unit, scope: FilesModel.SearchScope, onScope: (FilesModel.SearchScope) -> Unit,
    caseSensitive: Boolean, onCase: () -> Unit, compact: Boolean, onSubmit: () -> Unit, onClear: () -> Unit,
) {
    val c = Hub.colors
    // `.subheadline` (15) in a roomy bar, `.caption` (12) in a compact one.
    val fieldStyle = (if (compact) VibeType.caption else VibeType.subheadline).copy(color = c.foreground)
    Column(Modifier.fillMaxWidth().padding(start = if (compact) 10.dp else 14.dp, end = if (compact) 10.dp else 14.dp, bottom = if (compact) 5.dp else 9.dp), verticalArrangement = Arrangement.spacedBy(if (compact) 4.dp else 7.dp)) {
        Row(
            Modifier.fillMaxWidth().height(if (compact) 28.dp else 36.dp).toolsBox(c.elevated, c.border, VibeRadius.control, VibeStroke.normal).padding(horizontal = if (compact) 9.dp else 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SfIcon("magnifyingglass", if (compact) 12f else 15f, c.muted)
            Box(Modifier.weight(1f)) {
                if (query.isEmpty()) Text(
                    stringResource(when (scope) { FilesModel.SearchScope.Folder -> R.string.fl_search_folder; FilesModel.SearchScope.Files -> R.string.fl_search_files; FilesModel.SearchScope.Code -> R.string.fl_search_code }),
                    style = fieldStyle, color = ToolsSystem.tertiaryLabel(c.isLight), maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                BasicTextField(
                    query, onQuery, singleLine = true, textStyle = fieldStyle, cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(imeAction = if (scope == FilesModel.SearchScope.Folder) ImeAction.Go else ImeAction.Search, autoCorrectEnabled = false),
                    keyboardActions = KeyboardActions(onGo = { onSubmit() }, onSearch = { onSubmit() }), modifier = Modifier.fillMaxWidth(),
                )
            }
            if (scope == FilesModel.SearchScope.Code) Text(
                "Aa", style = VibeType.system(11f, FontWeight.Bold), color = if (caseSensitive) Color.White else c.muted,
                modifier = Modifier.clip(ContinuousShape(VibeRadius.r5)).background(if (caseSensitive) c.accent else c.surface).plainClick(label = stringResource(R.string.fl_case_sensitive), onClick = onCase).padding(horizontal = 6.dp, vertical = 3.dp),
            )
            if (query.isNotEmpty()) Box(Modifier.plainClick(label = stringResource(R.string.fl_clear), onClick = onClear)) { SfIcon("xmark.circle.fill", 17f, c.muted) }
        }
        if (!compact) Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(FilesModel.SearchScope.Folder to R.string.fl_scope_folder, FilesModel.SearchScope.Files to R.string.fl_scope_files, FilesModel.SearchScope.Code to R.string.fl_scope_code).forEach { (item, label) ->
                val selected = scope == item
                Text(
                    stringResource(label), style = VibeType.caption, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium, color = if (selected) Color.White else c.muted,
                    modifier = Modifier.clip(CircleShape).background(if (selected) c.accent else c.elevated).border(BorderStroke(0.75.dp, if (selected) Color.Transparent else c.border), CircleShape)
                        .plainClick { onScope(item) }.padding(horizontal = 10.dp, vertical = 4.dp),
                )
            }
        }
    }
}

@Composable
private fun RecentFolders(session: ComputerSession, onOpen: (String) -> Unit) {
    val c = Hub.colors
    val recent = session.folders.filter { !it.path.isNullOrEmpty() }
    if (recent.isEmpty()) return
    Column(Modifier.padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(stringResource(R.string.fl_recent), style = VibeType.system(10.5f, FontWeight.SemiBold), color = c.muted, modifier = Modifier.padding(horizontal = 16.dp))
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            recent.forEach { ws ->
                val path = ws.path ?: return@forEach
                Row(
                    Modifier.widthIn(max = 170.dp).toolsBox(c.surface, c.border, VibeRadius.control, VibeStroke.normal)
                        .plainClick { onOpen(path) }.padding(horizontal = 10.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    SfIcon("folder", 12f, c.muted)
                    Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(ws.name, style = VibeType.caption, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(path, style = VibeType.system(10f, mono = true), color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                    }
                }
            }
        }
    }
}

/** A centred symbol and a line under it (`VStack(spacing: 6)`: `.title2` symbol, `.subheadline` text, both secondary). */
@Composable
private fun EmptyNote(symbol: String, text: String) {
    val c = Hub.colors
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        SfIcon(symbol, 22f, c.muted)
        Spacer(Modifier.height(6.dp))
        Text(text, style = VibeType.subheadline, color = c.muted)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun EntryRow(
    entry: RemoteFiles.Entry, compact: Boolean, onClick: () -> Unit, onLongClick: () -> Unit, onRename: () -> Unit, onDelete: () -> Unit,
) {
    val c = Hub.colors
    val context = LocalContext.current
    val actions = listOf(
        SwipeAction(stringResource(R.string.fl_delete), Icons.Default.Delete, VibeSystemColors.red.of(c.isLight), onDelete),
        SwipeAction(stringResource(R.string.fl_rename), Icons.Default.Edit, c.accent, onRename),
    )
    val isFolder = entry.kind == RemoteFiles.Kind.Folder
    SwipeActionsRow(actions) {
        // The list row: insets 5 (3) above and below around the content's own 3 (1), leading and trailing 16 (10); a row is at least 44 high.
        Row(
            Modifier.fillMaxWidth().background(c.background).heightIn(min = 44.dp).combinedClickable(onClick = onClick, onLongClick = onLongClick)
                .padding(horizontal = if (compact) 10.dp else 16.dp, vertical = if (compact) 4.dp else 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 12.dp),
        ) {
            Box(Modifier.width(if (compact) 20.dp else 24.dp), contentAlignment = Alignment.Center) {
                SfIcon(
                    when {
                        isFolder -> "folder"
                        entry.isImage && entry.kind == RemoteFiles.Kind.File -> "photo"
                        entry.kind == RemoteFiles.Kind.Binary -> "doc.zipper"
                        else -> "doc.text"
                    },
                    if (compact) 15f else 17f, if (isFolder) c.accent else c.muted,
                )
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(if (compact) 1.dp else 2.dp)) {
                Text(entry.name, style = if (compact) VibeType.subheadline else VibeType.body, color = c.foreground.copy(alpha = 0.94f), maxLines = if (compact) 1 else 2, overflow = TextOverflow.Ellipsis)
                if (!compact) entryDetail(context, entry)?.let { Text(it, style = VibeType.caption, color = c.muted) }
            }
            if (isFolder) SfIcon("chevron.right", 11f, c.muted.copy(alpha = 0.65f))
        }
    }
}

/** A hairline in the border colour between two rows of a plain list (`listRowSeparatorTint`). */
@Composable
private fun ListSeparator() {
    Box(Modifier.padding(start = 16.dp).fillMaxWidth().height(VibeStroke.hairline).background(Hub.colors.border))
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ProjectSearchResults(model: FilesModel, scope: FilesModel.SearchScope, trimmed: String, open: (RemoteFiles.Entry) -> Unit) {
    val c = Hub.colors
    when {
        model.searching -> Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            ToolsLoader(ToolsLoaderSize.regular)
            Spacer(Modifier.height(8.dp))
            Text(stringResource(R.string.fl_searching), style = VibeType.caption, color = c.muted)
        }
        model.searchError != null -> Box(Modifier.fillMaxSize().padding(horizontal = 20.dp), contentAlignment = Alignment.Center) { Text(failureText(model.searchError!!), style = VibeType.body, color = c.foreground, textAlign = TextAlign.Center) }
        scope == FilesModel.SearchScope.Files ->
            if (trimmed.codePointCount(0, trimmed.length) < 2) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text(stringResource(R.string.fl_type_two), style = VibeType.subheadline, color = c.muted) }
            else if (model.fileSearchHits.isEmpty()) EmptyNote("doc.text.magnifyingglass", stringResource(R.string.fl_no_files))
            else LazyColumn(Modifier.fillMaxSize()) {
                items(model.fileSearchHits, key = { it.path }) { hit ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).plainClick { open(hit.asEntry) }.padding(horizontal = 16.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Box(Modifier.width(22.dp), contentAlignment = Alignment.Center) { SfIcon(if (hit.kind == RemoteFiles.Kind.Binary) "doc.zipper" else "doc.text", 17f, c.accent) }
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(hit.name, style = VibeType.subheadline, fontWeight = FontWeight.Medium, color = c.foreground, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(hit.relativePath, style = VibeType.caption2.monospaced(), color = c.muted, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                        }
                    }
                    ListSeparator()
                }
            }
        scope == FilesModel.SearchScope.Code ->
            if (model.codeSearchResults.isEmpty()) EmptyNote("text.magnifyingglass", stringResource(R.string.fl_no_code))
            else LazyColumn(Modifier.fillMaxSize()) {
                items(model.codeSearchResults, key = { it.path }) { result ->
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Row(Modifier.fillMaxWidth().plainClick { open(result.asEntry) }, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            SfIcon("doc.text", 12f, c.accent)
                            Text(result.relativePath, Modifier.weight(1f), style = VibeType.caption.monospaced(), fontWeight = FontWeight.SemiBold, color = c.foreground, maxLines = 1, overflow = TextOverflow.StartEllipsis)
                            Text("${result.matches.size}", style = VibeType.caption2.tabular(), color = c.muted)
                        }
                        result.matches.take(5).forEach { m ->
                            Row(Modifier.fillMaxWidth().clip(ContinuousShape(VibeRadius.chip)).background(c.elevated).plainClick { open(result.asEntry) }.padding(horizontal = 6.dp, vertical = 3.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text(":${m.line}", Modifier.widthIn(min = 34.dp), style = VibeType.system(11f, FontWeight.SemiBold, mono = true), color = c.accent, textAlign = TextAlign.End)
                                Text(m.lineText.trim(), Modifier.weight(1f), style = VibeType.system(11.5f, mono = true), color = c.foreground.copy(alpha = 0.9f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                    ListSeparator()
                }
            }
    }
}

/** A one-field dialog: a new file or folder, a new name. */
@Composable
internal fun TextDialog(title: String, label: String, value: String, onValue: (String) -> Unit, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { OutlinedTextField(value, onValue, label = { Text(label) }, singleLine = true, keyboardOptions = KeyboardOptions(autoCorrectEnabled = false)) },
        confirmButton = { TextButton(onClick = onConfirm) { Text(action) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } },
    )
}
