package dev.meain.dashy.ui

import android.Manifest
import android.app.TimePickerDialog
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import dev.meain.dashy.ConnectionService
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.PROTOCOL_VERSION
import dev.meain.dashy.ValueName
import dev.meain.dashy.UNENCRYPTED_WARNING
import dev.meain.dashy.isUnencryptedExposed
import dev.meain.dashy.formatMinutes
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onAddInstance: () -> Unit = {}, onBack: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val s by vm.settings.collectAsState()
    val mac by vm.hostName.collectAsState()
    val conn by vm.connection.collectAsState()
    val route by vm.route.collectAsState()
    var name by rememberSaveable { mutableStateOf(vm.prefs.deviceName) }
    var confirm by remember { mutableStateOf(false) }
    val instances by vm.instances.collectAsState()
    val clipboard = androidx.compose.ui.platform.LocalClipboardManager.current
    fun say(m: String) = scope.launch { snackbar.showSnackbar(m) }

    // Battery exemption state changes outside the app, so re-read it on resume.
    var tick by remember { mutableIntStateOf(0) }
    DisposableEffect(ctx) {
        val lc = (ctx as? ComponentActivity)?.lifecycle
        val obs = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_RESUME) tick++ }
        lc?.addObserver(obs)
        onDispose { lc?.removeObserver(obs) }
    }
    val ignoring = remember(tick) { ctx.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(ctx.packageName) }

    var afterGrant by remember { mutableStateOf<(() -> Unit)?>(null) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        val f = afterGrant
        afterGrant = null
        if (ok) f?.invoke() else say("Notifications are blocked. Allow them in the system settings for Dashy.")
    }
    fun withNotifications(apply: () -> Unit) {
        val granted = Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.POST_NOTIFICATIONS) == android.content.pm.PackageManager.PERMISSION_GRANTED
        if (granted) apply() else {
            afterGrant = apply
            permission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    fun pickTime(initial: Int, set: (Int) -> Unit) =
        TimePickerDialog(ctx, { _, h, m -> set(h * 60 + m) }, initial / 60, initial % 60, true).show()

    var page by rememberSaveable { mutableStateOf(SettingsPage.Root) }
    BackHandler(page != SettingsPage.Root) { page = SettingsPage.Root }
    val connLabel = when (conn) {
        is ConnectionState.Connected -> "Connected"
        is ConnectionState.Unpaired -> "Not paired"
        is ConnectionState.Unreachable -> "Unreachable"
        else -> "Connecting"
    }
    val version = ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "-"

    Page(if (page == SettingsPage.Root) "Settings" else page.label, snackbar, { if (page == SettingsPage.Root) onBack() else page = SettingsPage.Root }, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxWidthScroll().padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            when (page) {
                SettingsPage.Root -> {
                    // The Mac as a status card; every row shows its current value so most pages never need opening.
                    Row(Modifier.fillMaxWidth().card().padding(14.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                        StateDot(if (conn is ConnectionState.Connected) "working" else "idle", 10)
                        Column(Modifier.padding(start = 10.dp)) {
                            Text(mac ?: "Mac", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                            Text(connLabel + if (conn is ConnectionState.Connected) " over ${route ?: "LAN"}" else "", fontSize = 12.sp, color = DC.muted)
                        }
                    }
                    Column(Modifier.fillMaxWidth().card()) {
                        NavRow("Instances", instances.items.joinToString(", ") { it.label }.ifBlank { "None paired" }) { page = SettingsPage.Instances }
                        NavRow("Connection", vm.prefs.host ?: "Address, route, device name") { page = SettingsPage.Connection }
                        NavRow("Notifications", if (s.alerts) "On" + if (s.quiet.enabled) " · quiet ${formatMinutes(s.quiet.startMin)} to ${formatMinutes(s.quiet.endMin)}" else "" else "Off") { page = SettingsPage.Notifications }
                        NavRow("Appearance", s.theme.replaceFirstChar { it.uppercase() }) { page = SettingsPage.Appearance }
                        NavRow("Security", if (s.appLock) "App lock on" else "App lock off") { page = SettingsPage.Security }
                        NavRow("Notes", "Editor and defaults") { page = SettingsPage.Notes }
                        NavRow("About", "Version $version", last = true) { page = SettingsPage.About }
                    }
                }
                SettingsPage.Instances -> {
                    InstanceRows(vm)
                    OutlinedButton(onClick = onAddInstance, modifier = Modifier.fillMaxWidth().height(48.dp)) { Text("Add instance") }
                    Text("Tap an instance to switch to it. Notifications and background connection follow the active one.", fontSize = 12.sp, color = DC.muted)
                }
                SettingsPage.Connection -> {
                    Info("Mac", mac ?: "-")
                    Info("Address", vm.prefs.host ?: "-")
                    vm.prefs.node?.let { Info("iroh", it.take(12) + "…" + if (route == "iroh") " (in use)" else "") }
                    if (isUnencryptedExposed(vm.prefs.host)) Text(UNENCRYPTED_WARNING, fontSize = 12.sp, color = DC.err)
                    Info("Protocol", "dashy-remote/$PROTOCOL_VERSION")
                    Info("Connection", connLabel)
                    PlainField(
                        name, { name = it; if (it.isNotBlank()) vm.prefs.deviceName = it }, Modifier.fillMaxWidth(),
                        label = "Device name (used when pairing)",
                    )
                    Spacer(Modifier.height(4.dp))
                    OutlinedButton(onClick = onAddInstance, modifier = Modifier.fillMaxWidth().height(48.dp)) {
                        Text("Add instance")
                    }
                    OutlinedButton(onClick = { confirm = true }, modifier = Modifier.fillMaxWidth().height(48.dp)) {
                        Text("Forget this instance", color = DC.err)
                    }
                }
                SettingsPage.Appearance -> {
                    OptionPicker("Theme", listOf(ValueName("light", "Light"), ValueName("dark", "Dark"), ValueName("system", "System")), s.theme) { k -> vm.prefs.update { it.copy(theme = k) } }
                    OptionPicker(
                        "Text size",
                        listOf(ValueName("0.0", "System"), ValueName("0.85", "Small"), ValueName("1.0", "Default"), ValueName("1.15", "Large"), ValueName("1.3", "Larger")),
                        s.textScale.toString(),
                    ) { k -> vm.prefs.update { it.copy(textScale = k.toFloat()) } }
                    Text("System follows the font size in Android's display settings.", fontSize = 12.sp, color = DC.muted)
                    Column(Modifier.fillMaxWidth().card().padding(14.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text("Preview", fontSize = 11.sp, color = DC.faint, fontWeight = FontWeight.Bold)
                        Text("Fix review crash", fontWeight = FontWeight.SemiBold)
                        Text("Needs you · dashy · 2m", fontSize = 12.sp, color = DC.muted)
                    }
                }
                SettingsPage.Notes -> {
                    OptionPicker("New notes are", listOf(ValueName("md", "Markdown"), ValueName("txt", "Plain text")), s.notesType) { k -> vm.prefs.update { it.copy(notesType = k) } }
                    Toggle("Wrap long lines", "Off scrolls a long line sideways instead.", s.notesWrap) { on -> vm.prefs.update { it.copy(notesWrap = on) } }
                    Toggle("Markdown key row", "A row of heading, list, checkbox and code keys above the keyboard.", s.notesKeyRow) { on -> vm.prefs.update { it.copy(notesKeyRow = on) } }
                    Toggle("Monospace editor", "Off writes in the normal app font.", s.notesMono) { on -> vm.prefs.update { it.copy(notesMono = on) } }
                }
                SettingsPage.Notifications -> {
                    Toggle("Stay connected in background", "Keeps a connection to the Mac with a quiet notification, so alerts arrive while the app is closed.", s.stayConnected) { on ->
                        if (on) withNotifications {
                            vm.prefs.update { it.copy(stayConnected = true) }
                            ConnectionService.sync(ctx, true)
                        } else {
                            vm.prefs.update { it.copy(stayConnected = false) }
                            ConnectionService.sync(ctx, false)
                        }
                    }
                    Toggle("Alert me about agents", "A notification when an agent needs you or finishes. Permission alerts never show the command.", s.alerts) { on ->
                        if (on) withNotifications { vm.prefs.update { it.copy(alerts = true) } } else vm.prefs.update { it.copy(alerts = false) }
                    }
                    Toggle("Quiet hours", "Alerts still arrive, but without sound.", s.quiet.enabled) { on -> vm.prefs.update { it.copy(quiet = it.quiet.copy(enabled = on)) } }
                    if (s.quiet.enabled) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton({ pickTime(s.quiet.startMin) { m -> vm.prefs.update { it.copy(quiet = it.quiet.copy(startMin = m)) } } }, Modifier.weight(1f)) {
                            Text("From ${formatMinutes(s.quiet.startMin)}")
                        }
                        OutlinedButton({ pickTime(s.quiet.endMin) { m -> vm.prefs.update { it.copy(quiet = it.quiet.copy(endMin = m)) } } }, Modifier.weight(1f)) {
                            Text("Until ${formatMinutes(s.quiet.endMin)}")
                        }
                    }
                    Group("If alerts are late")
                    Text(
                        if (ignoring) "Battery optimisation is off for Dashy." else "Android may stop the background connection to save battery.",
                        fontSize = 12.sp, color = DC.muted,
                    )
                    OutlinedButton(
                        onClick = {
                            runCatching {
                                ctx.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${ctx.packageName}")))
                            }.onFailure { say("Could not open the battery settings") }
                        },
                        enabled = !ignoring, modifier = Modifier.fillMaxWidth().height(44.dp),
                    ) { Text("Allow background activity") }
                }
                SettingsPage.Security -> {
                    Toggle("App lock", "Ask for fingerprint, face or screen lock on launch and after 30 seconds in the background.", s.appLock) { on ->
                        if (on && androidx.biometric.BiometricManager.from(ctx).canAuthenticate(BIOMETRIC_WEAK or DEVICE_CREDENTIAL) != androidx.biometric.BiometricManager.BIOMETRIC_SUCCESS) {
                            say("Set up a screen lock or biometric on this phone first")
                        } else vm.prefs.update { it.copy(appLock = on) }
                    }
                    Toggle("Hide content in recents", "Blocks screenshots and blanks the app preview.", s.secure) { on -> vm.prefs.update { it.copy(secure = on) } }
                }
                SettingsPage.About -> {
                    Info("Version", version)
                    Info("Protocol", "dashy-remote/$PROTOCOL_VERSION")
                    // For bug reports: no token, no pairing code, no notes or agent content.
                    OutlinedButton(
                        onClick = {
                            val text = listOf(
                                "Dashy Android $version", "Protocol dashy-remote/$PROTOCOL_VERSION",
                                "Phone ${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}",
                                "Mac ${mac ?: "-"}", "Connection $connLabel via ${route ?: "-"}",
                                "Background connection ${if (s.stayConnected) "on" else "off"}, alerts ${if (s.alerts) "on" else "off"}, battery optimisation ${if (ignoring) "off" else "on"}",
                            ).joinToString("\n")
                            clipboard.setText(androidx.compose.ui.text.AnnotatedString(text))
                            say("Copied diagnostics")
                        },
                        modifier = Modifier.fillMaxWidth().height(48.dp),
                    ) { Text("Copy diagnostics") }
                }
            }
        }
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("Forget ${instances.active?.label ?: "this instance"}?") },
        text = { Text("You will need to pair again with a new code.") },
        confirmButton = { TextButton({ confirm = false; vm.forget() }) { Text("Forget", color = DC.err) } },
        dismissButton = { TextButton({ confirm = false }) { Text("Cancel") } },
    )
}

private enum class SettingsPage(val label: String) {
    Root("Settings"), Instances("Instances"), Connection("Connection"), Notifications("Notifications"), Appearance("Appearance"), Security("Security"), Notes("Notes"), About("About"),
}

@Composable
private fun NavRow(title: String, value: String, last: Boolean = false, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().clickable(onClick = onClick)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, fontSize = 16.sp)
                Text(value, fontSize = 12.sp, color = DC.muted, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
            }
            Text("›", fontSize = 20.sp, color = DC.faint)
        }
        if (!last) androidx.compose.foundation.layout.Box(Modifier.fillMaxWidth().height(1.dp).background(DC.line))
    }
}

@Composable
private fun Modifier.fillMaxWidthScroll() = this.fillMaxWidth().verticalScroll(rememberScrollState())

@Composable
private fun Group(title: String) {
    Text(title.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint, modifier = Modifier.padding(top = 10.dp))
}

@Composable
private fun Toggle(title: String, subtitle: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, fontSize = 16.sp)
            Text(subtitle, fontSize = 12.sp, color = DC.muted)
        }
        Switch(on, onChange)
    }
}

@Composable
private fun Info(label: String, value: String) {
    Column {
        Text(label.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
        Text(value, fontSize = 16.sp)
    }
}
