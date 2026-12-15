package cc.ninevibe.android.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Brush
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Laptop
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.R
import cc.ninevibe.android.account.AccountSettingsPane
import cc.ninevibe.android.account.CloudSyncSettingsPane
import cc.ninevibe.android.account.UserAvatar
import cc.ninevibe.android.look.LocalFoldState
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.AppModel.SettingsPane
import cc.ninevibe.android.store.Computer
import cc.ninevibe.android.ui.BarButton
import cc.ninevibe.android.ui.Hub
import cc.ninevibe.android.design.VibeAlpha
import cc.ninevibe.android.design.VibeType

/** One row of the settings list: where it goes, its icon and name, and the words a search finds it by (English and Chinese, as on the iPhone). */
private class IndexRow(val pane: SettingsPane, val icon: ImageVector, val label: String, val terms: List<String>, val detail: String?)

private class IndexGroup(val id: String, val title: String?, val rows: List<IndexRow>)

/** The width from which Settings shows the list and the page side by side. */
internal val SETTINGS_TWO_PANE_WIDTH = 720.dp

/**
 * Settings, the iPhone's `T3SettingsRootView`: a search field over three groups (Connections, preferences, About). On a wide window
 * (a tablet, an unfolded phone) the list stays on the left and the page opens on the right; across a vertical hinge the two sit on its
 * two sides.
 */
@Composable
internal fun SettingsTab(model: AppModel, onAdd: () -> Unit, rename: (Computer) -> Unit, delete: (Computer) -> Unit) {
    val c = Hub.colors
    BoxWithConstraints(Modifier.fillMaxSize().background(c.background)) {
        val wide = maxWidth >= SETTINGS_TWO_PANE_WIDTH
        val fold = LocalFoldState.current
        if (!wide) {
            val pane = model.settingsPane
            if (pane == null) SettingsIndex(model, selected = null, onOpen = { open(model, it) })
            else SettingsSubpage(model, pane, onAdd, rename, delete, showBack = true)
            return@BoxWithConstraints
        }
        val splitAtHinge = fold.hasHinge && fold.separating && !fold.horizontal && fold.leftDp > 240f
        val listWidth = if (splitAtHinge) fold.leftDp.dp else 380.dp
        val gutter = if (splitAtHinge) fold.widthDp.dp else 0.dp
        val shown = model.settingsPane ?: SettingsPane.Computers
        Row(Modifier.fillMaxSize()) {
            Box(Modifier.width(listWidth).fillMaxHeight()) { SettingsIndex(model, selected = shown, onOpen = { open(model, it) }) }
            if (gutter > 0.dp) Spacer(Modifier.width(gutter)) else Box(Modifier.width(0.5.dp).fillMaxHeight().background(c.border.copy(alpha = 0.6f)))
            Box(Modifier.weight(1f).fillMaxHeight()) { SettingsSubpage(model, shown, onAdd, rename, delete, showBack = false) }
        }
    }
}

private fun open(model: AppModel, pane: SettingsPane) {
    if (pane == SettingsPane.Account && !model.isSignedIn) { model.requireSignIn(null); return }
    model.settingsPane = pane
}

@Composable
private fun SettingsIndex(model: AppModel, selected: SettingsPane?, onOpen: (SettingsPane) -> Unit) {
    val c = Hub.colors
    var query by rememberSaveable { mutableStateOf("") }
    val account = model.authState.user?.let { it.email ?: it.primaryLabel } ?: stringResource(R.string.ac_step_sign_in)
    val on = stringResource(R.string.st_on)
    val off = stringResource(R.string.st_off)
    val groups = listOf(
        IndexGroup("connections", stringResource(R.string.st_connections), listOf(
            IndexRow(SettingsPane.Account, sfIcon("person.crop.circle"), stringResource(R.string.ac_account),
                listOf("account", "profile", "sign in", "login", "email", "apple", "google", "github", "subscription", "账号", "账户", "登录", "订阅", "个人"), account),
            IndexRow(SettingsPane.Computers, sfIcon("laptopcomputer"), stringResource(R.string.computers_title),
                listOf("computers", "hosts", "environments", "mac", "clipboard", "pair", "电脑", "主机", "设备", "剪贴板", "连接"), "${model.computers.size}"),
            IndexRow(SettingsPane.Alerts, sfIcon("bell.badge"), stringResource(R.string.st_notifications),
                listOf("notifications", "alerts", "sound", "agent", "push", "通知", "提醒", "声音", "推送"), if (model.alerts.isAuthorized) on else off),
        )),
        IndexGroup("preferences", null, listOf(
            IndexRow(SettingsPane.Themes, sfIcon("paintbrush"), stringResource(R.string.st_appearance),
                listOf("appearance", "theme", "themes", "dark", "light", "color", "scheme", "terminal", "外观", "主题", "配色", "深色", "浅色"), model.look.activePresetName),
            IndexRow(SettingsPane.Language, sfIcon("globe"), stringResource(R.string.st_language),
                listOf("language", "languages", "translation", "english", "chinese", "语言", "中文", "英文", "翻译"), model.language.choiceName ?: stringResource(R.string.st_system)),
            IndexRow(SettingsPane.Font, sfIcon("textformat.size"), stringResource(R.string.st_terminal_font),
                listOf("font", "font size", "text", "terminal", "pt", "字体", "字号", "终端"), "${model.look.fontSize} pt"),
            IndexRow(SettingsPane.CloudSync, sfIcon("icloud.and.arrow.up"), stringResource(R.string.ac_sync_title),
                listOf("cloud", "sync", "vault", "backup", "qr", "9vsync", "encrypt", "云同步", "同步", "加密", "备份"), if (model.cloud.isEnabled) on else off),
        )),
        IndexGroup("app", null, listOf(
            IndexRow(SettingsPane.About, sfIcon("info.circle"), stringResource(R.string.hub_about),
                listOf("about", "version", "legal", "terms", "privacy", "license", "关于", "版本", "条款", "隐私"), BuildConfig.VERSION_NAME),
        )),
    )
    val q = query.trim().lowercase()
    val shown = if (q.isEmpty()) groups else groups.mapNotNull { g ->
        val rows = g.rows.filter { r -> r.detail?.lowercase()?.contains(q) == true || r.label.lowercase().contains(q) || r.terms.any { it.contains(q) } }
        if (rows.isEmpty()) null else IndexGroup(g.id, g.title, rows)
    }
    Column(Modifier.fillMaxSize()) {
        Column(Modifier.background(c.background), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.hub_tab_settings), Modifier.padding(start = 20.dp, end = 20.dp, top = 10.dp), style = VibeType.system(30f, FontWeight.Bold), color = c.foreground)
            SearchField(query, { query = it }, Modifier.padding(start = 20.dp, end = 20.dp, bottom = 6.dp))
        }
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            if (shown.isEmpty()) Column(Modifier.fillMaxWidth().padding(top = 64.dp, start = 32.dp, end = 32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(sfIcon("magnifyingglass"), null, tint = c.muted.copy(alpha = 0.7f), modifier = Modifier.size(26.dp).padding(bottom = 2.dp))
                Text(stringResource(R.string.st_no_results), style = VibeType.headline, color = c.foreground)
                Text(stringResource(R.string.st_no_match, query.trim()), style = VibeType.footnote, color = c.muted, textAlign = TextAlign.Center)
            } else Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 10.dp, bottom = 112.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                shown.forEach { g ->
                    SettingsSection(title = g.title) {
                        g.rows.forEachIndexed { i, row ->
                            if (i > 0) SettingsDivider()
                            val highlight = if (row.pane == selected) Modifier.background(c.accent.copy(alpha = if (c.isLight) 0.08f else VibeAlpha.accentTintStrong)) else Modifier
                            if (row.pane == SettingsPane.Account && model.authState.user != null) {
                                SettingsRow(row.label, highlight, detail = row.detail, onClick = { onOpen(row.pane) }) { UserAvatar(model.authState.user!!, model.avatars, 25.dp) }
                            } else SettingsRow(row.icon, row.label, highlight, detail = row.detail, onClick = { onOpen(row.pane) })
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchField(query: String, onChange: (String) -> Unit, modifier: Modifier) {
    val c = Hub.colors
    Row(
        modifier.fillMaxWidth().height(40.dp).clip(CircleShape).background(groupedCardColor()).padding(horizontal = 13.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(sfIcon("magnifyingglass"), null, tint = c.muted, modifier = Modifier.size(15.dp))
        Box(Modifier.weight(1f)) {
            if (query.isEmpty()) Text(stringResource(R.string.st_search_settings), style = VibeType.subheadline, color = c.muted)
            BasicTextField(
                query, onChange, singleLine = true, textStyle = VibeType.subheadline.copy(color = c.foreground), cursorBrush = SolidColor(c.accent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search, autoCorrectEnabled = false), modifier = Modifier.fillMaxWidth(),
            )
        }
        if (query.isNotEmpty()) Icon(sfIcon("xmark.circle.fill"), stringResource(R.string.st_clear_search), tint = c.muted, modifier = Modifier.size(17.dp).clip(CircleShape).clickable { onChange("") })
    }
}

/** A page of Settings with the iPhone's navigation bar: back, and the name of the page in the middle. */
@Composable
private fun SettingsSubpage(model: AppModel, pane: SettingsPane, onAdd: () -> Unit, rename: (Computer) -> Unit, delete: (Computer) -> Unit, showBack: Boolean) {
    val c = Hub.colors
    if (showBack) BackHandler { model.settingsPane = null }
    Column(Modifier.fillMaxSize().background(c.background)) {
        Box(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 6.dp).height(44.dp), contentAlignment = Alignment.Center) {
            if (showBack) Box(Modifier.align(Alignment.CenterStart)) { BarButton(sfIcon("chevron.left"), stringResource(R.string.ac_back)) { model.settingsPane = null } }
            Text(paneTitle(pane), style = VibeType.headline, color = c.foreground)
            if (pane == SettingsPane.Computers) Box(Modifier.align(Alignment.CenterEnd)) { BarButton(sfIcon("plus"), stringResource(R.string.add_computer), onAdd) }
        }
        HorizontalDivider(color = c.border.copy(alpha = 0.5f), thickness = 0.5.dp)
        Box(Modifier.weight(1f)) {
            when (pane) {
                SettingsPane.Account -> AccountSettingsPane(model)
                SettingsPane.Computers -> ComputersPane(model, onAdd, rename, delete)
                SettingsPane.Alerts -> AlertsPane(model)
                SettingsPane.Themes -> AppearancePane(model.look)
                SettingsPane.Language -> LanguagePane(model)
                SettingsPane.Font -> FontPane(model.look)
                SettingsPane.CloudSync -> CloudSyncSettingsPane(model)
                SettingsPane.About -> AboutPane(model.look)
            }
        }
    }
}

@Composable
private fun paneTitle(pane: SettingsPane): String = stringResource(when (pane) {
    SettingsPane.Account -> R.string.ac_account
    SettingsPane.Computers -> R.string.computers_title
    SettingsPane.Alerts -> R.string.st_notifications
    SettingsPane.Themes -> R.string.st_appearance
    SettingsPane.Language -> R.string.st_language
    SettingsPane.Font -> R.string.st_terminal_font
    SettingsPane.CloudSync -> R.string.ac_sync_title
    SettingsPane.About -> R.string.hub_about
})
