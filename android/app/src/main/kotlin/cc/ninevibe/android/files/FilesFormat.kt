package cc.ninevibe.android.files

import android.content.Context
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import cc.ninevibe.android.R
import cc.ninevibe.transport.FilesModel
import cc.ninevibe.transport.GitModel
import cc.ninevibe.transport.RemoteFiles

/** Subscribes the composable that calls it to every change of the model (the models are single-threaded, not observable state). */
@Composable
internal inline fun FilesModel.observed(): FilesModel {
    var revision by remember(this) { mutableIntStateOf(0) }
    DisposableEffect(this) { onChange = { revision++ }; onDispose { onChange = null } }
    @Suppress("UNUSED_EXPRESSION") revision
    return this
}

@Composable
internal inline fun GitModel.observed(): GitModel {
    var revision by remember(this) { mutableIntStateOf(0) }
    DisposableEffect(this) { onChange = { revision++ }; onDispose { onChange = null } }
    @Suppress("UNUSED_EXPRESSION") revision
    return this
}

internal fun bytesText(context: Context, bytes: Long): String = Formatter.formatFileSize(context, bytes)

/** "12 kB · Dec 14, 10:31 PM": size and time as the listing gives them. */
internal fun entryDetail(context: Context, entry: RemoteFiles.Entry): String? {
    val parts = ArrayList<String>()
    entry.size?.let { parts += bytesText(context, it) }
    entry.modified?.let {
        parts += DateUtils.formatDateTime(context, it.toLong(), DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_RELATIVE)
    }
    return if (parts.isEmpty()) null else parts.joinToString(" · ")
}

/** The last path component for a title; the whole path is shown in the breadcrumb strip. */
internal fun leafOf(path: String): String = path.split('/', '\\').lastOrNull { it.isNotEmpty() } ?: path

/** Breadcrumb segments for Unix (`/`), Windows (`C:\`), or fallback paths. */
internal fun breadcrumbs(path: String): List<Pair<String, String>> {
    if (path.isEmpty()) return emptyList()
    if (path.startsWith("/")) {
        val out = arrayListOf("/" to "/")
        var acc = ""
        for (part in path.split('/').filter { it.isNotEmpty() }) { acc += "/$part"; out += part to acc }
        return out
    }
    val parts = path.split('/', '\\').filter { it.isNotEmpty() }
    if (parts.isEmpty()) return listOf(path to path)
    val sep = if (path.contains('\\')) "\\" else "/"
    val out = ArrayList<Pair<String, String>>()
    var acc = ""
    parts.forEachIndexed { i, part -> acc = if (i == 0) part else acc + sep + part; out += part to acc }
    return out
}

@Composable
internal fun failureText(failure: FilesModel.Failure): String = when (failure) {
    FilesModel.Failure.NotConnected -> stringResource(R.string.fl_fail_not_connected)
    FilesModel.Failure.AccessDenied -> stringResource(R.string.fl_fail_denied)
    FilesModel.Failure.NotFound -> stringResource(R.string.fl_fail_not_found)
    FilesModel.Failure.NotAFile -> stringResource(R.string.fl_not_a_file)
    FilesModel.Failure.TimedOut -> stringResource(R.string.fl_fail_timed_out)
    FilesModel.Failure.TransferFailed -> stringResource(R.string.fl_fail_transfer)
    FilesModel.Failure.BadImage -> stringResource(R.string.fl_fail_bad_image)
    FilesModel.Failure.AlreadyExists -> stringResource(R.string.fl_fail_exists)
    FilesModel.Failure.InvalidName -> stringResource(R.string.fl_fail_invalid_name)
    is FilesModel.Failure.Host -> failure.text
    FilesModel.Failure.Other -> stringResource(R.string.fl_fail_other)
}
