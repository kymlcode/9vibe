package cc.ninevibe.android.look

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import cc.ninevibe.android.MainActivity
import cc.ninevibe.android.R
import cc.ninevibe.transport.TerminalSession.AgentStatus
import cc.ninevibe.transport.TerminalSession.AgentStatus.State

/**
 * The task alerts: a notification when an agent finishes its turn or waits for the person (the iPhone's `AgentNotificationManager`).
 *
 * Differences from the iPhone, all of them forced by the system: notification permission is asked at run time only from Android 13
 * (before that it is on and can only be switched off in the system's settings); the sound belongs to the notification channel on
 * Android, so there are four channels (done and needs-input, each with and without sound) and the "Notification sound" switch picks the
 * channel; "time-sensitive" is a channel of high importance, which shows over other apps; a tap opens the terminal in the canvas.
 */
class AgentNotifier(private val context: Context, private val settings: LookSettings, private val store: SettingsStore) {
    /** The permission as the settings pane shows it. */
    enum class Authorization { NotDetermined, Authorized, Denied }

    val feed = AgentAlertFeed()
    var authorization by mutableStateOf(Authorization.NotDetermined)
        private set
    val isAuthorized: Boolean get() = authorization == Authorization.Authorized

    /** Whether the app is in the front: set from the activity's start and stop. */
    @Volatile var isAppActive = false

    /** Asks the system for the permission (the activity's result launcher); the answer comes back through `permissionAnswered`. */
    var permissionRequester: (() -> Unit)? = null

    private val manager = NotificationManagerCompat.from(context)

    init { createChannels(); refreshAuthorization() }

    fun refreshAuthorization() {
        val enabled = manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)
        authorization = when {
            enabled -> Authorization.Authorized
            // Before the first ask Android 13 shows its dialog; after a refusal (or on an older version, once switched off) only the system's settings can turn it on.
            Build.VERSION.SDK_INT >= 33 && !store.getBoolean(ASKED_KEY, false) -> Authorization.NotDetermined
            else -> Authorization.Denied
        }
    }

    /** Waits here, not in the activity, so an answer that arrives after the activity was made again (a rotation behind the dialog) still lands. */
    private var pendingResult: ((Boolean) -> Unit)? = null

    /** Asks for the permission where the system allows it; true when it is granted. */
    fun requestAuthorization(onResult: (Boolean) -> Unit) {
        val request = permissionRequester
        if (Build.VERSION.SDK_INT < 33 || request == null) { refreshAuthorization(); onResult(isAuthorized); return }
        store.putBoolean(ASKED_KEY, true)
        pendingResult = onResult
        request()
    }

    /** The system's answer, from whichever activity instance is alive when it arrives. */
    fun permissionAnswered() {
        refreshAuthorization()
        val done = pendingResult
        pendingResult = null
        done?.invoke(isAuthorized)
    }

    /** Opens this app's notification page of the system settings. */
    fun openSystemSettings() {
        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try { context.startActivity(intent) } catch (_: android.content.ActivityNotFoundException) {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    /**
     * An agent changed state: logs it in the recent list and posts a notification, unless the person is looking at that terminal.
     * `agent` is the name of the program.
     */
    fun handleTransition(
        computerId: String, computerName: String, terminalId: String, terminalTitle: String, agent: String?,
        previous: State?, next: AgentStatus, isViewingSameTerminal: Boolean,
    ) {
        val policy = AgentNotificationPolicy(settings.notifyOnAgentDone, settings.notifyOnAgentBlocked)
        if (!policy.shouldNotify(previous, next.state, isViewingSameTerminal)) return
        val record = AgentAlertRecord(
            computerId = computerId, computerName = computerName, terminalId = terminalId, terminalTitle = terminalTitle,
            agent = agent ?: next.tool, state = next.state, message = next.message, timestampMs = System.currentTimeMillis(),
        )
        feed.append(record)
        refreshAuthorization()
        if (!isAuthorized) return
        post(AgentAlertFeed.content(record, settings.notifySoundEnabled, texts), computerId, terminalId)
    }

    /** Takes away the notification of a terminal once the person has seen it. */
    fun clearDelivered(computerId: String, terminalId: String) {
        val id = AgentNotificationPolicy.identifier(computerId, terminalId)
        manager.cancel(id, id.hashCode())
        refreshSummary(computerId)
    }

    /** A notification to show that banners and sound work. False when the permission is missing. */
    fun sendTest(onResult: (Boolean) -> Unit) {
        val go = {
            refreshAuthorization()
            if (!isAuthorized) onResult(false) else {
                val id = "9vibe.agent.test.${System.nanoTime()}"
                val notification = builder(channel(blocked = false, sound = settings.notifySoundEnabled))
                    .setContentTitle(context.getString(R.string.al_test_title)).setContentText(context.getString(R.string.al_test_body))
                    .setContentIntent(openApp(null, null, id.hashCode())).build()
                notify(id, notification)
                onResult(true)
            }
        }
        if (authorization == Authorization.NotDetermined) requestAuthorization { if (it) go() else onResult(false) } else go()
    }

    private fun post(content: AlertContent, computerId: String, terminalId: String) {
        val n = builder(channel(content.blocked, content.playSound))
            .setContentTitle(content.title).setContentText(content.body).setSubText(content.subtitle)
            .setStyle(NotificationCompat.BigTextStyle().bigText(content.body))
            .setPriority(if (content.blocked) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(if (content.blocked) NotificationCompat.CATEGORY_MESSAGE else NotificationCompat.CATEGORY_STATUS)
            .setGroup(content.subtitle.let { "9vibe.computer.$computerId" })
            .setContentIntent(openApp(computerId, terminalId, content.identifier.hashCode()))
            .setAutoCancel(true)
            .setWhen(System.currentTimeMillis()).setShowWhen(true)
            .build()
        notify(content.identifier, n)
        postSummary(computerId, content.subtitle)
    }

    /** The collapsed form of a computer's notifications (the iPhone groups them by thread). */
    private fun postSummary(computerId: String, computerName: String) {
        val summary = builder(channel(blocked = false, sound = false)).setContentTitle(computerName).setGroup("9vibe.computer.$computerId").setGroupSummary(true)
            .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN).setAutoCancel(true).build()
        notify("9vibe.summary.$computerId", summary)
    }

    private fun refreshSummary(computerId: String) {
        val prefix = "9vibe.agent.$computerId."
        val active = try { (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).activeNotifications } catch (_: Exception) { return }
        if (active.none { it.tag?.startsWith(prefix) == true }) manager.cancel("9vibe.summary.$computerId", "9vibe.summary.$computerId".hashCode())
    }

    @android.annotation.SuppressLint("MissingPermission")
    private fun notify(tag: String, notification: Notification) {
        if (!manager.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        manager.notify(tag, tag.hashCode(), notification)
    }

    private fun builder(channelId: String) = NotificationCompat.Builder(context, channelId)
        .setSmallIcon(R.drawable.ic_notification).setColor(0xFF3B82F6.toInt()).setOnlyAlertOnce(false)

    private fun openApp(computerId: String?, terminalId: String?, requestCode: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).setAction(ACTION_OPEN_TERMINAL)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
        if (computerId != null && terminalId != null) intent.putExtra(EXTRA_COMPUTER, computerId).putExtra(EXTRA_TERMINAL, terminalId)
        return PendingIntent.getActivity(context, requestCode, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun channel(blocked: Boolean, sound: Boolean) = when {
        blocked && sound -> CHANNEL_BLOCKED
        blocked -> CHANNEL_BLOCKED_SILENT
        sound -> CHANNEL_DONE
        else -> CHANNEL_DONE_SILENT
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < 26) return
        val system = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val soundUri = Settings.System.DEFAULT_NOTIFICATION_URI
        val attrs = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        fun make(id: String, name: Int, importance: Int, sound: Boolean) {
            val c = NotificationChannel(id, context.getString(name), importance)
            c.description = context.getString(R.string.al_channel_description)
            if (sound) c.setSound(soundUri, attrs) else c.setSound(null, null)
            c.enableVibration(sound)
            system.createNotificationChannel(c)
        }
        make(CHANNEL_DONE, R.string.al_channel_done, NotificationManager.IMPORTANCE_DEFAULT, true)
        make(CHANNEL_DONE_SILENT, R.string.al_channel_done_silent, NotificationManager.IMPORTANCE_LOW, false)
        make(CHANNEL_BLOCKED, R.string.al_channel_blocked, NotificationManager.IMPORTANCE_HIGH, true)
        make(CHANNEL_BLOCKED_SILENT, R.string.al_channel_blocked_silent, NotificationManager.IMPORTANCE_HIGH, false)
    }

    private val texts = object : AlertTexts {
        override fun neededInput(terminalTitle: String) = context.getString(R.string.al_needs_input, terminalTitle)
        override fun taskCompleted(terminalTitle: String) = context.getString(R.string.al_task_completed, terminalTitle)
        override fun waitingForConfirmation(agent: String, computer: String) = context.getString(R.string.al_waiting, agent, computer)
        override fun finishedItsTurn(agent: String, computer: String) = context.getString(R.string.al_finished, agent, computer)
        override fun genericAgent() = context.getString(R.string.al_agent)
    }

    companion object {
        const val ACTION_OPEN_TERMINAL = "cc.ninevibe.android.OPEN_TERMINAL"
        const val EXTRA_COMPUTER = "computerId"
        const val EXTRA_TERMINAL = "terminalId"
        private const val ASKED_KEY = "notificationPermissionAsked"
        private const val CHANNEL_DONE = "agent_done"
        private const val CHANNEL_DONE_SILENT = "agent_done_silent"
        private const val CHANNEL_BLOCKED = "agent_blocked"
        private const val CHANNEL_BLOCKED_SILENT = "agent_blocked_silent"
    }
}
