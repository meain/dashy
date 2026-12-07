package dev.meain.dashy

import android.content.Context
import android.os.Build
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

data class AppSettings(
    val theme: String = "light", // light, dark, system
    val stayConnected: Boolean = false,
    val alerts: Boolean = false,
    val quiet: QuietHours = QuietHours(),
    val appLock: Boolean = false,
    val secure: Boolean = false,
    /** Multiplier on the system font size; 0 follows the system. */
    val textScale: Float = 0f,
    /** File type of a new note: md or txt. */
    val notesType: String = "md",
    val notesWrap: Boolean = true,
    val notesKeyRow: Boolean = true,
    val notesMono: Boolean = true,
)

class Prefs(ctx: Context) : Credentials {
    private val sp = ctx.getSharedPreferences("dashy", Context.MODE_PRIVATE)
    // The paired instances. Tokens are encrypted (when the keystore works) inside the stored JSON.
    private val _instances = MutableStateFlow(loadInstances())
    val instances: StateFlow<InstanceList> = _instances

    private fun seal(i: Instance) = i.copy(token = i.token?.let { t -> TokenVault.encrypt(t)?.let { "enc:$it" } ?: t })
    private fun open(i: Instance) = i.copy(token = i.token?.let { t -> if (t.startsWith("enc:")) TokenVault.decrypt(t.removePrefix("enc:")) else t })

    private fun loadInstances(): InstanceList {
        InstanceList.fromJson(sp.getString("instances", null))?.let { l -> return l.copy(items = l.items.map(::open)) }
        // Migrate the single pairing of an older version into the first instance.
        val enc = sp.getString("token_enc", null)
        val token = enc?.let { TokenVault.decrypt(it) } ?: sp.getString("token", null)
        val host = sp.getString("host", null)
        val node = sp.getString("node", null)
        if (token == null && host == null && node == null) return InstanceList()
        val inst = Instance(java.util.UUID.randomUUID().toString(), host = host, node = node, token = token)
        return InstanceList(listOf(inst), inst.id).also { save(it) }
    }

    private fun save(l: InstanceList) {
        sp.edit().putString("instances", l.copy(items = l.items.map(::seal)).toJson())
            .remove("host").remove("node").remove("token").remove("token_enc").apply()
    }

    private fun change(f: (InstanceList) -> InstanceList) {
        val l = f(_instances.value)
        if (l != _instances.value) { save(l); _instances.value = l }
    }

    override var host: String?
        get() = _instances.value.active?.host
        set(v) = change { it.withHost(v) }
    override var token: String?
        get() = _instances.value.active?.token
        set(v) = change { it.withToken(v) }
    override var node: String?
        get() = _instances.value.active?.node
        set(v) = change { it.withNode(v) }

    override var lastRoute: String?
        get() = _instances.value.activeId?.let { sp.getString("route:$it", null) }
        set(v) {
            val id = _instances.value.activeId ?: return
            if (sp.getString("route:$id", null) != v) sp.edit().putString("route:$id", v).apply()
        }

    override fun paired(host: String?, node: String?, token: String, name: String, hostName: String?, debug: Boolean) {
        deviceName = name
        change { it.paired(host, node, token, hostName, debug) { java.util.UUID.randomUUID().toString() } }
    }

    override fun hostInfo(hostName: String?, debug: Boolean) = change { it.withHostInfo(hostName, debug) }
    override fun forgetActive() = change { l -> l.activeId?.let { l.forget(it) } ?: l }

    fun switchTo(id: String) = change { it.activate(id) }
    fun rename(id: String, name: String) = change { it.rename(id, name) }
    fun forget(id: String) = change { it.forget(id) }

    /** Random per-install secret that notification PendingIntents carry so only they can open a thread. */
    val openNonce: String
        get() = sp.getString("openNonce", null) ?: java.util.UUID.randomUUID().toString().also { sp.edit().putString("openNonce", it).apply() }
    /** Path of the project the last agent was started in; the new-agent sheet preselects it. */
    var lastProject: String?
        get() = sp.getString("lastProject", null)
        set(v) = sp.edit().putString("lastProject", v).apply()
    /** How Home orders the agents (an [AgentSort] name). */
    var agentSort: AgentSort
        get() = AgentSort.of(sp.getString("agentSort", null))
        set(v) = sp.edit().putString("agentSort", v.name).apply()
    override var deviceName: String
        get() = sp.getString("device", null) ?: Build.MODEL
        set(v) = sp.edit().putString("device", v).apply()

    private val _settings = MutableStateFlow(load())
    val settings: StateFlow<AppSettings> = _settings

    private fun load() = AppSettings(
        theme = sp.getString("theme", "light") ?: "light",
        stayConnected = sp.getBoolean("stayConnected", false),
        alerts = sp.getBoolean("alerts", false),
        quiet = QuietHours(sp.getBoolean("quiet", false), sp.getInt("quietStart", 22 * 60), sp.getInt("quietEnd", 7 * 60)),
        appLock = sp.getBoolean("appLock", false),
        secure = sp.getBoolean("secure", false),
        textScale = sp.getFloat("textScale", 0f),
        notesType = sp.getString("notesType", "md") ?: "md",
        notesWrap = sp.getBoolean("notesWrap", true),
        notesKeyRow = sp.getBoolean("notesKeyRow", true),
        notesMono = sp.getBoolean("notesMono", true),
    )

    fun update(f: (AppSettings) -> AppSettings) {
        val s = f(_settings.value)
        sp.edit()
            .putString("theme", s.theme).putBoolean("stayConnected", s.stayConnected).putBoolean("alerts", s.alerts)
            .putBoolean("quiet", s.quiet.enabled).putInt("quietStart", s.quiet.startMin).putInt("quietEnd", s.quiet.endMin)
            .putBoolean("appLock", s.appLock).putBoolean("secure", s.secure)
            .putFloat("textScale", s.textScale).putString("notesType", s.notesType).putBoolean("notesWrap", s.notesWrap)
            .putBoolean("notesKeyRow", s.notesKeyRow).putBoolean("notesMono", s.notesMono).apply()
        _settings.value = s
    }
}
