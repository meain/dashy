package dev.meain.dashy

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.RemoteInput
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

const val ACTION_NOTIF = "dev.meain.dashy.NOTIF_ACTION"
private const val EXTRA_WHAT = "what"
private const val EXTRA_KEY = "key"
private const val EXTRA_REQUEST = "request"
private const val EXTRA_TITLE = "title"
const val REPLY_KEY = "reply"
const val TAG_ALERT = 1

/** A PendingIntent for one notification action; the receiver is not exported, so only we can send it. */
fun actionIntent(ctx: Context, action: NotifAction, alert: Alert): PendingIntent {
    val i = Intent(ctx, NotifActionReceiver::class.java).apply {
        this.action = ACTION_NOTIF
        putExtra(EXTRA_WHAT, action.name)
        putExtra(EXTRA_KEY, alert.key)
        putExtra(EXTRA_AGENT, alert.agentId)
        putExtra(EXTRA_REQUEST, alert.request?.id)
        putExtra(EXTRA_TITLE, alert.title)
    }
    // A reply needs a mutable intent so the system can add the typed text.
    val mut = if (action == NotifAction.REPLY) PendingIntent.FLAG_MUTABLE else PendingIntent.FLAG_IMMUTABLE
    return PendingIntent.getBroadcast(ctx, (alert.key + action.name).hashCode(), i, PendingIntent.FLAG_UPDATE_CURRENT or mut)
}

fun notificationAction(ctx: Context, action: NotifAction, alert: Alert): NotificationCompat.Action {
    val pi = actionIntent(ctx, action, alert)
    return when (action) {
        NotifAction.APPROVE -> NotificationCompat.Action.Builder(0, "Approve", pi).build()
        NotifAction.DENY -> NotificationCompat.Action.Builder(0, "Deny", pi).build()
        NotifAction.ARCHIVE -> NotificationCompat.Action.Builder(0, "Archive", pi).build()
        NotifAction.REPLY -> NotificationCompat.Action.Builder(0, "Reply", pi)
            .addRemoteInput(RemoteInput.Builder(REPLY_KEY).setLabel("Reply to the agent").build())
            .setAllowGeneratedReplies(false).build()
    }
}

/**
 * Runs a notification action through the shared [RemoteClient], also when the app is in the background: it
 * starts the client if needed, waits a little for the socket, sends the command and then clears the alert, or
 * replaces it with what went wrong.
 */
class NotifActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_NOTIF) return
        val app = context.applicationContext as DashyApp
        val action = runCatching { NotifAction.valueOf(intent.getStringExtra(EXTRA_WHAT).orEmpty()) }.getOrNull() ?: return
        val key = intent.getStringExtra(EXTRA_KEY) ?: return
        val agent = intent.getStringExtra(EXTRA_AGENT) ?: return
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(REPLY_KEY)?.toString()
        val cmd = notificationCommand(action, agent, intent.getStringExtra(EXTRA_REQUEST), text) ?: return
        val pending = goAsync()
        app.scope.launch {
            val started = app.client.state.value !is ConnectionState.Connected
            if (started) app.client.start()
            val error = try {
                withTimeoutOrNull(15_000) { app.client.state.first { it is ConnectionState.Connected || it is ConnectionState.Unpaired } }
                    ?.takeIf { it is ConnectionState.Connected } ?: throw Exception("Mac unreachable")
                app.client.call(cmd.first, buildJsonObject { cmd.second.forEach { (k, v) -> put(k, v) } })
                null
            } catch (e: Exception) {
                e.message ?: "failed"
            }
            report(app, key, agent, title, action, error)
            if (started && app.uiAlive == 0 && !app.serviceOn) app.client.stop()
            pending.finish()
        }
    }

    @SuppressLint("MissingPermission")
    private fun report(app: DashyApp, key: String, agent: String, title: String, action: NotifAction, error: String?) {
        val nm = NotificationManagerCompat.from(app)
        if (error == null) {
            nm.cancel(key, TAG_ALERT)
            return
        }
        val verb = when (action) { NotifAction.APPROVE -> "approve"; NotifAction.DENY -> "deny"; NotifAction.REPLY -> "send the reply"; NotifAction.ARCHIVE -> "archive" }
        if (!notificationsAllowed(app)) return
        val n = NotificationCompat.Builder(app, CH_AGENTS)
            .setSmallIcon(R.drawable.ic_stat)
            .setContentTitle(title.ifBlank { "Dashy" })
            .setContentText("Couldn't $verb: $error")
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAgentIntent(app, agent, key.hashCode()))
            .build()
        nm.notify(key, TAG_ALERT, n)
    }
}
