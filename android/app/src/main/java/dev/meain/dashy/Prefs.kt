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
)

class Prefs(ctx: Context) : Credentials {
    private val sp = ctx.getSharedPreferences("dashy", Context.MODE_PRIVATE)
    override var host: String?
        get() = sp.getString("host", null)
        set(v) = sp.edit().putString("host", v).apply()
    override var token: String?
        get() = sp.getString("token", null)
        set(v) = sp.edit().putString("token", v).apply()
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
    )

    fun update(f: (AppSettings) -> AppSettings) {
        val s = f(_settings.value)
        sp.edit()
            .putString("theme", s.theme).putBoolean("stayConnected", s.stayConnected).putBoolean("alerts", s.alerts)
            .putBoolean("quiet", s.quiet.enabled).putInt("quietStart", s.quiet.startMin).putInt("quietEnd", s.quiet.endMin)
            .putBoolean("appLock", s.appLock).putBoolean("secure", s.secure).apply()
        _settings.value = s
    }
}
