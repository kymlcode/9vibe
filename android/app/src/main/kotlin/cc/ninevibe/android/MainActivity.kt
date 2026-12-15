package cc.ninevibe.android

import android.Manifest
import android.content.Intent
import android.os.Bundle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import cc.ninevibe.android.look.AgentNotifier
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.AppRoot
import cc.ninevibe.android.ui.VibeTheme

/** An AppCompat activity, which is what lets the app's own language apply on every Android version (`AppCompatDelegate.setApplicationLocales`). */
class MainActivity : AppCompatActivity() {
    private val model: AppModel by viewModels()
    private val notificationPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { _ ->
        // The model keeps the waiting callback, so this works for an activity made again while the dialog was up.
        model.alerts.permissionAnswered()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        cc.ninevibe.android.conversation.AppTextBinding.install(applicationContext, model.language.code)
        model.alerts.permissionRequester = { notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS) }
        // Back in the foreground: a dropped link is tried again, a live one fetches what it missed.
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = model.resumed()
            override fun onStop(owner: LifecycleOwner) = model.backgrounded()
        })
        // A debug build can skip the sign-in gate for tests: `--ez devBypassAuth true`. Release builds never read it.
        if (BuildConfig.DEBUG && intent?.getBooleanExtra("devBypassAuth", false) == true) model.devBypassAuth = true
        // A made-again activity (rotation, language change) or a start from Recents still holds the old intent: only a fresh launch acts on it; a new intent arrives through `onNewIntent`.
        val relaunched = savedInstanceState != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!relaunched) handle(intent)
        setContent { VibeTheme(model) { AppRoot(model) } }
    }

    override fun onDestroy() {
        model.alerts.permissionRequester = null
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    /** `ninevibe://auth/callback?...`: the end of a sign-in in the browser. A tap on a task alert opens its terminal. */
    private fun handle(intent: Intent?) {
        if (intent?.action == AgentNotifier.ACTION_OPEN_TERMINAL) {
            val computer = intent.getStringExtra(AgentNotifier.EXTRA_COMPUTER)
            val terminal = intent.getStringExtra(AgentNotifier.EXTRA_TERMINAL)
            if (!computer.isNullOrEmpty() && !terminal.isNullOrEmpty()) model.openFromNotification(computer, terminal)
            // The same intent must not open the terminal again when the activity is made again.
            intent.action = null
            return
        }
        val data = intent?.data ?: return
        if (intent.action == Intent.ACTION_VIEW && data.scheme == "ninevibe" && data.host == "auth") model.handleIncomingUrl(data.toString())
    }
}
