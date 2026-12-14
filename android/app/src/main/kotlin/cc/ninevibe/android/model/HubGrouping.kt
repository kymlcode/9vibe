package cc.ninevibe.android.model

import cc.ninevibe.transport.TerminalSession
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** How the hub lists a connected computer's terminals: by workspace folder, the rest together (the iPhone's `groupedSessions`). */
object HubGrouping {
    const val OTHER_ID = "__other__"

    data class Group(
        val id: String,
        /** The folder's id, null for the group of terminals in no known folder. */
        val workspaceId: String?,
        val title: String,
        val path: String?,
        val sessions: List<TerminalSession.Summary>,
    )

    /** The folders in the host's order, each with its terminals; the others follow in "Other terminals" (or "Workspace" while there is no folder). */
    fun groups(terminals: List<TerminalSession.Summary>, folders: List<TerminalSession.HostWorkspace>, workspaceTitle: String, otherTitle: String): List<Group> {
        val result = mutableListOf<Group>()
        val claimed = mutableSetOf<String>()
        for (ws in folders) {
            val matching = terminals.filter { it.workspaceId == ws.id }
            claimed += matching.map { it.id }
            result += Group(ws.id, ws.id, ws.name, ws.path, matching)
        }
        val ungrouped = terminals.filter { it.id !in claimed }
        if (ungrouped.isNotEmpty() || result.isEmpty()) result += Group(OTHER_ID, null, if (result.isEmpty()) workspaceTitle else otherTitle, null, ungrouped)
        return result
    }

    /** The terminals in no known folder (what "Close all other terminals" ends). */
    fun ungroupedIds(terminals: List<TerminalSession.Summary>, folders: List<TerminalSession.HostWorkspace>): List<String> {
        val known = folders.map { it.id }.toSet()
        return terminals.filter { it.workspaceId == null || it.workspaceId !in known }.map { it.id }
    }

    /** A terminal's title: the host's name unless it is a generic default (`Terminal`, `Term 2`), then `fallback`. */
    fun displayTitle(hostName: String?, fallback: String): String {
        val name = hostName?.trim().orEmpty()
        return if (name.isEmpty()) fallback else name
    }

    /** "Just now", minutes, hours, then month/day, as the grid cards show a terminal's age. */
    fun relativeTime(createdAtMs: Double?, nowMs: Long, justNow: String, minutes: (Int) -> String, hours: (Int) -> String, zone: java.util.TimeZone = java.util.TimeZone.getDefault()): String? {
        val created = createdAtMs ?: return null
        val seconds = ((nowMs - created) / 1000).toLong()
        return when {
            seconds < 60 -> justNow
            seconds < 3600 -> minutes((seconds / 60).toInt())
            seconds < 86_400 -> hours((seconds / 3600).toInt())
            else -> SimpleDateFormat("MM/dd", Locale.US).also { it.timeZone = zone }.format(Date(created.toLong()))
        }
    }
}
