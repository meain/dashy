package dev.meain.dashy

import android.Manifest
import android.annotation.SuppressLint
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import java.time.LocalTime
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

const val CH_CONNECTION = "connection"
const val CH_AGENTS = "agents"
const val EXTRA_AGENT = "dev.meain.dashy.agent"
const val EXTRA_NONCE = "dev.meain.dashy.nonce"
private const val TAG_ALERT_ID = TAG_ALERT
private const val CONNECTION_ID = 100

/** Process-wide state shared by the activity, the foreground service and the notifier. */
class DashyApp : Application() {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val prefs by lazy { Prefs(this) }
    val client by lazy { RemoteClient(scope, prefs, tunnel = IrohProcess(this), log = { android.util.Log.d("DashyConnect", it) }) }
    val notifier by lazy { Notifier(this) }
    val board by lazy { BoardStore(this) }
    val widgets by lazy { WidgetUpdater(this) }
    val speaker by lazy { Speaker(this) }

    /** True while the activity is started; [viewing] is the thread currently on screen. */
    @Volatile var foreground = false
    @Volatile var viewing: String? = null
    @Volatile var uiAlive = 0
    /** True while [ConnectionService] holds the socket in the background. */
    @Volatile var serviceOn = false

    /** False in a fresh process; true once the app was unlocked (or lock is off) in this process. */
    @Volatile var unlocked = false

    override fun onCreate() {
        super.onCreate()
        notifier.start()
        board.start()
        widgets.start()
    }
}

const val ACTION_OPEN_BOARD = "dev.meain.dashy.BOARD"
const val EXTRA_BOARD = "dev.meain.dashy.board"

private fun boardIntent(ctx: Context, entry: String): PendingIntent {
    val i = Intent(ctx, MainActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        action = ACTION_OPEN_BOARD
        putExtra(EXTRA_BOARD, entry)
        putExtra(EXTRA_NONCE, (ctx.applicationContext as DashyApp).prefs.openNonce)
    }
    return PendingIntent.getActivity(ctx, "board:$entry".hashCode(), i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
}

fun notificationsAllowed(ctx: Context): Boolean =
    (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) &&
        NotificationManagerCompat.from(ctx).areNotificationsEnabled()

private fun openIntent(ctx: Context, agent: String?, requestCode: Int): PendingIntent {
    val i = Intent(ctx, MainActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        agent?.let {
            action = "dev.meain.dashy.OPEN"
            putExtra(EXTRA_AGENT, it)
            putExtra(EXTRA_NONCE, (ctx.applicationContext as DashyApp).prefs.openNonce)
        }
    }
    return PendingIntent.getActivity(ctx, requestCode, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
}

fun openAgentIntent(ctx: Context, agent: String, requestCode: Int): PendingIntent = openIntent(ctx, agent, requestCode)

fun openAppIntent(ctx: Context): PendingIntent = openIntent(ctx, null, 0)

/** Posts "needs you" and "done" alerts, de-duplicated by [AlertTracker] and cleared when the request goes away. */
class Notifier(private val app: DashyApp) {
    private val tracker = AlertTracker()
    private val nm = NotificationManagerCompat.from(app)

    fun createChannels() {
        nm.createNotificationChannel(
            NotificationChannel(CH_CONNECTION, "Connection", NotificationManager.IMPORTANCE_LOW)
                .apply { description = "Shown while Dashy stays connected to your Mac" },
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_AGENTS, "Agents", NotificationManager.IMPORTANCE_DEFAULT)
                .apply { description = "An agent needs you, or finished" },
        )
    }

    fun start() {
        createChannels()
        app.scope.launch {
            app.client.events.filter { it.name == "agents" }.collect { ev ->
                runCatching { handle(parseAgents(ev.data), LocalTime.now().let { it.hour * 60 + it.minute }) }
            }
        }
        app.scope.launch {
            app.client.state.collect {
                if (it is ConnectionState.Unpaired) {
                    tracker.reset()
                    nm.cancelAll()
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun handle(agents: List<AgentCard>, minuteOfDay: Int) {
        val u = tracker.update(agents)
        u.cleared.forEach { nm.cancel(it, TAG_ALERT_ID) }
        val s = app.prefs.settings.value
        if (!s.alerts || !notificationsAllowed(app)) return
        val quiet = s.quiet.isQuiet(minuteOfDay)
        for (a in u.alerts) {
            if (app.foreground && app.viewing == a.agentId) continue
            val b = NotificationCompat.Builder(app, CH_AGENTS)
            // The expanded view shows the whole command, so an Approve from the shade is never blind.
            val detail = requestDetail(a.request)
            if (detail != null) b.setStyle(NotificationCompat.BigTextStyle().bigText(a.text + "\n" + detail))
            notificationActions(a).forEach { b.addAction(notificationAction(app, it, a)) }
            val n = b
                .setSmallIcon(R.drawable.ic_stat)
                .setContentTitle(a.title)
                .setContentText(a.text)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setPublicVersion(
                    NotificationCompat.Builder(app, CH_AGENTS)
                        .setSmallIcon(R.drawable.ic_stat)
                        .setContentTitle("Dashy")
                        .setContentText("Dashy: an agent needs you")
                        .build(),
                )
                .setAutoCancel(true)
                .setSilent(quiet)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setContentIntent(openIntent(app, a.agentId, a.key.hashCode()))
                .build()
            nm.notify(a.key, TAG_ALERT_ID, n)
        }
    }

    /** A board decision with buttons arrived while the app was in the background; tap opens the entry. */
    @SuppressLint("MissingPermission")
    fun boardDecision(e: BoardEntry) {
        val s = app.prefs.settings.value
        if (!s.alerts || !notificationsAllowed(app)) return
        val quiet = s.quiet.isQuiet(LocalTime.now().let { it.hour * 60 + it.minute })
        val n = NotificationCompat.Builder(app, CH_AGENTS)
            .setSmallIcon(R.drawable.ic_stat)
            .setContentTitle("Decision: " + e.title)
            .setContentText(e.summary.ifBlank { e.buttons.joinToString(" / ") { it.label } })
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(
                NotificationCompat.Builder(app, CH_AGENTS).setSmallIcon(R.drawable.ic_stat)
                    .setContentTitle("Dashy").setContentText("Dashy: a decision on the board").build(),
            )
            .setAutoCancel(true)
            .setSilent(quiet)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setContentIntent(boardIntent(app, e.id))
            .build()
        nm.notify("board:${e.id}", TAG_ALERT_ID, n)
    }
}

/** Keeps the [RemoteClient] connected while the app is in the background. */
class ConnectionService : Service() {
    private var job: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    private fun build(state: ConnectionState, host: String?) = NotificationCompat.Builder(this, CH_CONNECTION)
        .setSmallIcon(R.drawable.ic_stat)
        .setContentTitle("Dashy")
        .setContentText(
            when (state) {
                is ConnectionState.Connected -> "Connected" + (host?.let { " to $it" } ?: "")
                is ConnectionState.Unreachable -> "Mac unreachable"
                else -> "Connecting…"
            },
        )
        .setOngoing(true)
        .setOnlyAlertOnce(true)
        .setContentIntent(openIntent(this, null, 0))
        .build()

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val app = application as DashyApp
        app.notifier.createChannels()
        val type = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
        try {
            ServiceCompat.startForeground(this, CONNECTION_ID, build(app.client.state.value, app.prefs.instances.value.active?.label ?: app.client.hostName.value), type)
        } catch (e: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        app.client.start()
        app.serviceOn = true
        job?.cancel()
        job = app.scope.launch {
            app.client.state.collect { st ->
                if (st is ConnectionState.Unpaired) return@collect stopSelf()
                runCatching { getSystemService(NotificationManager::class.java).notify(CONNECTION_ID, build(st, app.prefs.instances.value.active?.label ?: app.client.hostName.value)) }
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        job?.cancel()
        val app = application as DashyApp
        app.serviceOn = false
        if (app.uiAlive == 0) app.client.stop()
        super.onDestroy()
    }

    companion object {
        fun sync(ctx: Context, enabled: Boolean) {
            val i = Intent(ctx, ConnectionService::class.java)
            if (enabled) runCatching { ContextCompat.startForegroundService(ctx, i) } else ctx.stopService(i)
        }
    }
}
