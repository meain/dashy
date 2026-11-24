package dev.meain.dashy

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.view.View
import android.widget.RemoteViews
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

/** What the home-screen widget shows: a headline, the top needs-you agent (if any) and a status line. */
data class WidgetSummary(
    val headline: String,
    val agentId: String? = null,
    val title: String? = null,
    val detail: String? = null,
    val status: String = "",
)

/** The first agent that needs you (an open request before an error), and how many do. */
fun widgetSummary(agents: List<AgentCard>?, state: ConnectionState): WidgetSummary {
    val status = when (state) {
        is ConnectionState.Connected -> ""
        is ConnectionState.Unpaired -> "Not paired"
        is ConnectionState.Unreachable -> "Mac unreachable"
        else -> "Connecting…"
    }
    if (agents == null) return WidgetSummary("Dashy", status = status.ifBlank { "Open Dashy to connect" })
    val need = agents.filter { agentBucket(it) == "need" }.sortedBy { if (it.state == "needs-you") 0 else 1 }
    val top = need.firstOrNull() ?: return WidgetSummary("Nothing needs you", status = status.ifBlank { if (agents.size == 1) "1 agent" else "${agents.size} agents" })
    val req = top.pendingRequests.firstOrNull()
    val detail = when {
        top.state == "error" -> top.error ?: "Error"
        req != null -> requestBody(req).let { b -> if (b == "Wants permission") req.summary.ifBlank { b } else b }
        else -> top.activity.ifBlank { "Waiting for you" }
    }
    return WidgetSummary(
        if (need.size == 1) "1 needs you" else "${need.size} need you",
        top.id, top.title.ifBlank { "Agent" }, detail.lines().firstOrNull()?.take(140), status,
    )
}

/** A classic RemoteViews widget (no Glance dependency); [WidgetUpdater] pushes new content to it. */
class DashyWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val app = context.applicationContext as DashyApp
        app.widgets.render(ids)
    }
}

/** Keeps the widget in step with the agent list the shared client receives (in the app or the foreground service). */
class WidgetUpdater(private val app: DashyApp) {
    @Volatile private var agents: List<AgentCard>? = null
    private var last: WidgetSummary? = null

    fun start() {
        app.scope.launch {
            app.client.events.filter { it.name == "agents" }.collect { ev ->
                runCatching { agents = parseAgents(ev.data) }
                push()
            }
        }
        app.scope.launch {
            app.client.state.collect {
                if (it is ConnectionState.Unpaired) agents = null
                push()
            }
        }
    }

    private fun push() {
        val s = widgetSummary(agents, app.client.state.value)
        if (s == last) return
        last = s
        render(null)
    }

    fun render(ids: IntArray?) {
        val m = AppWidgetManager.getInstance(app)
        val all = ids ?: runCatching { m.getAppWidgetIds(ComponentName(app, DashyWidget::class.java)) }.getOrNull() ?: return
        if (all.isEmpty()) return
        val s = last ?: widgetSummary(agents, app.client.state.value).also { last = it }
        val v = RemoteViews(app.packageName, R.layout.widget_needs)
        v.setTextViewText(R.id.widget_count, s.headline)
        v.setTextColor(R.id.widget_count, if (s.agentId != null) 0xFFE8780C.toInt() else 0xFF1D1D1F.toInt())
        if (s.title != null) {
            v.setViewVisibility(R.id.widget_card, View.VISIBLE)
            v.setTextViewText(R.id.widget_title, s.title)
            v.setTextViewText(R.id.widget_detail, s.detail.orEmpty())
        } else v.setViewVisibility(R.id.widget_card, View.GONE)
        v.setTextViewText(R.id.widget_status, s.status)
        v.setViewVisibility(R.id.widget_status, if (s.status.isBlank()) View.GONE else View.VISIBLE)
        // Tapping opens the top agent's thread, or just the app.
        v.setOnClickPendingIntent(R.id.widget_root, if (s.agentId != null) openAgentIntent(app, s.agentId, "widget:${s.agentId}".hashCode()) else openAppIntent(app))
        runCatching { m.updateAppWidget(all, v) }
    }
}
