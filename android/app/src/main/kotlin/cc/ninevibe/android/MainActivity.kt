package cc.ninevibe.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import cc.ninevibe.android.model.AppModel
import cc.ninevibe.android.ui.AppRoot
import cc.ninevibe.android.ui.VibeTheme

class MainActivity : ComponentActivity() {
    private val model: AppModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        cc.ninevibe.android.conversation.AppTextBinding.install(applicationContext)
        // Back in the foreground: a dropped link is tried again, a live one fetches what it missed.
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = model.resumed()
            override fun onStop(owner: LifecycleOwner) = model.backgrounded()
        })
        // A debug build can skip the sign-in gate for tests: `--ez devBypassAuth true`. Release builds never read it.
        if (BuildConfig.DEBUG && intent?.getBooleanExtra("devBypassAuth", false) == true) model.devBypassAuth = true
        handle(intent)
        setContent { VibeTheme { AppRoot(model) } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    /** `ninevibe://auth/callback?...`: the end of a sign-in in the browser. */
    private fun handle(intent: Intent?) {
        val data = intent?.data ?: return
        if (intent.action == Intent.ACTION_VIEW && data.scheme == "ninevibe" && data.host == "auth") model.handleIncomingUrl(data.toString())
    }
}
