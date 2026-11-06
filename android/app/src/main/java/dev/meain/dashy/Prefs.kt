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
    override var host: String?
        get() = sp.getString("host", null)
        set(v) = sp.edit().putString("host", v).apply()
    override var token: String?
        get() {
            sp.getString("token_enc", null)?.let { return TokenVault.decrypt(it) }
            // Migrate a token stored in plain text by an older version.
            val plain = sp.getString("token", null) ?: return null
            TokenVault.encrypt(plain)?.let { sp.edit().putString("token_enc", it).remove("token").apply() }
            return plain
        }
        set(v) {
            val e = sp.edit().remove("token")
            if (v == null) e.remove("token_enc")
            else {
                val enc = TokenVault.encrypt(v)
                if (enc != null) e.putString("token_enc", enc) else e.remove("token_enc").putString("token", v)
            }
            e.apply()
        }

    /** Random per-install secret that notification PendingIntents carry so only they can open a thread. */
    val openNonce: String
        get() = sp.getString("openNonce", null) ?: java.util.UUID.randomUUID().toString().also { sp.edit().putString("openNonce", it).apply() }
    override var node: String?
        get() = sp.getString("node", null)
        set(v) = sp.edit().putString("node", v).apply()
    /** Path of the project the last agent was started in; the new-agent sheet preselects it. */
    var lastProject: String?
        get() = sp.getString("lastProject", null)
        set(v) = sp.edit().putString("lastProject", v).apply()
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
