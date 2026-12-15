package cc.ninevibe.android.ui

import cc.ninevibe.android.design.TaoVertical
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import cc.ninevibe.android.BuildConfig
import cc.ninevibe.android.R
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.model.PairingStorageError
import cc.ninevibe.android.store.Computer
import cc.ninevibe.transport.BackendError
import cc.ninevibe.transport.PairingError
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import androidx.activity.compose.rememberLauncherForActivityResult
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairScreen(model: AppModel, onDone: (Computer) -> Unit, onBack: () -> Unit) {
    // The code is not saved across process death on purpose: it is a secret for a few minutes only.
    var code by androidx.compose.runtime.remember { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf("") }
    var backend by rememberSaveable { mutableStateOf(model.backendUrl) }
    // Not saved: the coroutine that clears them does not survive a recreated activity either.
    var busy by androidx.compose.runtime.remember { mutableStateOf(false) }
    var error by androidx.compose.runtime.remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    fun submit(text: String) {
        if (busy || text.isBlank()) return
        error = null
        // A Cloud Sync key (pasted or scanned from another phone) joins the vault instead of pairing.
        if (cc.ninevibe.protocol.SyncVaultKey.parse(text) != null) {
            busy = true
            scope.launch {
                try {
                    model.cloud.join(text)
                    code = ""
                    val hadNone = model.computers.isEmpty()
                    model.showPairing = false
                    if (hadNone) model.tab = cc.ninevibe.android.model.HubTab.Sessions else model.openCloudSyncSettings()
                } catch (e: cc.ninevibe.android.model.CloudSyncKeyException) {
                    error = context.getString(R.string.ac_sync_save_fail)
                } finally { busy = false }
            }
            return
        }
        val upper = text.trim().uppercase()
        if (upper.startsWith("9VSYNC") || upper.contains("VIBE9://SYNC") || upper.contains("/SYNC#")) { error = context.getString(R.string.ac_sync_bad_key); return }
        busy = true
        if (BuildConfig.DEBUG) model.setBackend(backend)
        scope.launch {
            try {
                val c = model.pair(text, name)
                onDone(c)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = context.getString(pairingErrorText(e).first, *pairingErrorText(e).second)
            } finally {
                busy = false
            }
        }
    }

    val scanPrompt = stringResource(R.string.pair_scan_prompt)
    val scanner = rememberLauncherForActivityResult(ScanContract()) { result ->
        val text = result.contents ?: return@rememberLauncherForActivityResult
        code = text
        submit(text)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.add_computer)) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back)) } },
            )
        },
    ) { inner ->
        Column(
            Modifier.fillMaxSize().padding(inner).padding(horizontal = 24.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Spacer(Modifier.height(4.dp))
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                TaoVertical(Hub.colors.isLight, 80.dp)
                Text(stringResource(R.string.pair_explain), color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            }
            OutlinedButton(
                onClick = {
                    scanner.launch(ScanOptions().apply {
                        setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        setPrompt(scanPrompt)
                        setBeepEnabled(false)
                        setOrientationLocked(false)
                    })
                },
                enabled = !busy,
                modifier = Modifier.fillMaxWidth(),
            ) { Text(stringResource(R.string.pair_scan)) }
            OutlinedTextField(
                value = code,
                onValueChange = { code = it; error = null },
                label = { Text(stringResource(R.string.pair_code_label)) },
                singleLine = true,
                enabled = !busy,
                // A password field to the keyboard, so it does not learn or suggest the code (it holds the tail and the
                // check); shown in clear, since it is read off the computer's screen.
                keyboardOptions = KeyboardOptions(
                    capitalization = KeyboardCapitalization.Characters,
                    autoCorrectEnabled = false,
                    keyboardType = KeyboardType.Password,
                    imeAction = ImeAction.Next,
                ),
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                label = { Text(stringResource(R.string.pair_name_label)) },
                singleLine = true,
                enabled = !busy,
                modifier = Modifier.fillMaxWidth(),
            )
            if (BuildConfig.DEBUG) {
                OutlinedTextField(
                    value = backend,
                    onValueChange = { backend = it },
                    label = { Text(stringResource(R.string.pair_backend_label)) },
                    singleLine = true,
                    enabled = !busy,
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            Button(onClick = { submit(code) }, enabled = !busy && code.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (busy) {
                        CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(10.dp))
                    }
                    Text(stringResource(R.string.pair_button))
                }
            }
        }
    }
}

/** The message for a failed pairing, as a string resource and its arguments. */
fun pairingErrorText(e: Throwable): Pair<Int, Array<Any>> = when (e) {
    is PairingStorageError -> R.string.err_storage to emptyArray()
    PairingError.NotACode -> R.string.err_not_a_code to emptyArray()
    PairingError.MissingCheck -> R.string.err_missing_check to emptyArray()
    PairingError.HostKeysMissing -> R.string.err_host_keys_missing to emptyArray()
    PairingError.CheckMismatch -> R.string.err_check_mismatch to emptyArray()
    PairingError.WrongComputer -> R.string.err_wrong_computer to emptyArray()
    is PairingError.Backend -> when (e.error) {
        BackendError.InvalidCode -> R.string.err_invalid_code to emptyArray()
        BackendError.ExpiredCode -> R.string.err_expired_code to emptyArray()
        BackendError.NoSession -> R.string.err_no_session to emptyArray()
        BackendError.NotReady, BackendError.HostOffline -> R.string.err_offline to emptyArray()
        BackendError.TooManyAttempts -> R.string.err_too_many to emptyArray()
        is BackendError.Unreachable -> R.string.err_unreachable to emptyArray()
        is BackendError.BadReply -> R.string.err_other to arrayOf(e.error.message ?: "")
    }
    else -> R.string.err_other to arrayOf(cc.ninevibe.transport.ErrorText.UNEXPECTED)
}
