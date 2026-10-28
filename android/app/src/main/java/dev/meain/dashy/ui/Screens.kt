package dev.meain.dashy.ui

import android.app.Activity
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import dev.meain.dashy.ConnectionState
import dev.meain.dashy.DashyViewModel
import dev.meain.dashy.PROTOCOL_VERSION
import dev.meain.dashy.Project
import dev.meain.dashy.parsePairLink

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Page(title: String, snackbar: SnackbarHostState, onBack: (() -> Unit)?, vm: DashyViewModel, content: @Composable (androidx.compose.foundation.layout.PaddingValues) -> Unit) {
    val conn by vm.connection.collectAsState()
    val host by vm.hostName.collectAsState()
    Scaffold(
        containerColor = DC.bg,
        snackbarHost = { SnackbarHost(snackbar) },
        topBar = {
            Column {
                TopAppBar(
                    title = { Text(title, fontWeight = FontWeight.Bold) },
                    navigationIcon = { if (onBack != null) IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = DC.bg),
                )
                ConnectionStrip(conn, host)
            }
        },
        content = content,
    )
}

@Composable
fun NewAgentScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onBack: () -> Unit, onStarted: (String) -> Unit) {
    val conn by vm.connection.collectAsState()
    val enabled = conn is ConnectionState.Connected
    var projects by remember { mutableStateOf<List<Project>?>(null) }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var prompt by rememberSaveable { mutableStateOf("") }
    var plan by rememberSaveable { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(enabled) { if (enabled) vm.loadProjects { projects = it } }

    Page("New agent", snackbar, onBack, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("PROJECT", fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
            val list = projects
            Column(Modifier.weight(1f).card()) {
                when {
                    list == null -> Text(if (enabled) "Loading…" else "Waiting for the Mac…", color = DC.muted, modifier = Modifier.padding(16.dp))
                    list.isEmpty() -> Text("No projects found on the Mac.", color = DC.muted, modifier = Modifier.padding(16.dp))
                    else -> LazyColumn {
                        items(list, key = { it.path }) { p ->
                            Row(Modifier.fillMaxWidth().clickable { selected = p.path }.padding(horizontal = 8.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                                RadioButton(selected == p.path, { selected = p.path })
                                Column {
                                    Text(p.name.ifBlank { p.path.substringAfterLast('/') }, fontWeight = FontWeight.SemiBold)
                                    Text(p.path, fontSize = 11.sp, color = DC.muted, maxLines = 1)
                                }
                            }
                        }
                    }
                }
            }
            OutlinedTextField(prompt, { prompt = it }, Modifier.fillMaxWidth(), label = { Text("What should it do?") }, minLines = 3, maxLines = 6)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Switch(plan, { plan = it })
                Text("  Plan first", modifier = Modifier.weight(1f))
            }
            Button(
                onClick = {
                    busy = true
                    vm.start(selected!!, prompt.trim(), plan) { id ->
                        busy = false
                        if (id != null) onStarted(id)
                    }
                },
                enabled = enabled && !busy && selected != null && prompt.isNotBlank(),
                modifier = Modifier.fillMaxWidth().height(48.dp),
            ) { Text(if (busy) "Starting…" else "Start") }
        }
    }
}

@Composable
fun PairScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onPaired: () -> Unit) {
    val ctx = LocalContext.current
    var host by rememberSaveable { mutableStateOf(vm.prefs.host.orEmpty()) }
    var code by rememberSaveable { mutableStateOf("") }
    var name by rememberSaveable { mutableStateOf(vm.prefs.deviceName) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    fun pair(h: String, c: String) {
        busy = true
        error = null
        vm.pair(h, c, name.ifBlank { vm.prefs.deviceName }) { err ->
            busy = false
            if (err == null) onPaired() else error = err
        }
    }

    Page("Pair with your Mac", snackbar, null, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("On the Mac open Dashy, Settings, Remote and show the pairing QR code.", color = DC.muted)
            Button(
                onClick = {
                    GmsBarcodeScanning.getClient(ctx as Activity).startScan()
                        .addOnSuccessListener { b ->
                            val parsed = b.rawValue?.let(::parsePairLink)
                            if (parsed != null) {
                                host = parsed.first
                                code = parsed.second
                                pair(parsed.first, parsed.second)
                            } else error = "That QR code is not a Dashy pairing code"
                        }
                        .addOnFailureListener { error = "Scanner unavailable: ${it.message}. Enter the details below." }
                },
                enabled = !busy, modifier = Modifier.fillMaxWidth().height(52.dp),
            ) {
                Icon(Icons.Default.QrCodeScanner, null)
                Text("  Scan QR code")
            }
            Text("Or enter it by hand", fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
            OutlinedTextField(host, { host = it }, Modifier.fillMaxWidth(), label = { Text("Mac address, e.g. 192.168.1.6:7878") }, singleLine = true)
            OutlinedTextField(
                code, { code = it.uppercase() }, Modifier.fillMaxWidth(), label = { Text("Pairing code") }, singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
            )
            OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth(), label = { Text("This phone's name") }, singleLine = true)
            error?.let { Text(it, color = DC.err) }
            OutlinedButton(onClick = { pair(host, code) }, enabled = !busy && host.isNotBlank() && code.isNotBlank(), modifier = Modifier.fillMaxWidth().height(48.dp)) {
                Text(if (busy) "Pairing…" else "Pair")
            }
        }
    }
}

@Composable
fun SettingsScreen(vm: DashyViewModel, snackbar: SnackbarHostState, onBack: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(vm.prefs.deviceName) }
    var confirm by remember { mutableStateOf(false) }
    val mac by vm.hostName.collectAsState()
    Page("Settings", snackbar, onBack, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Info("Mac", mac ?: "-")
            Info("Address", vm.prefs.host ?: "-")
            Info("Protocol", "dashy-remote/$PROTOCOL_VERSION")
            OutlinedTextField(
                name, { name = it; if (it.isNotBlank()) vm.prefs.deviceName = it }, Modifier.fillMaxWidth(),
                label = { Text("Device name (used when pairing)") }, singleLine = true,
            )
            Spacer(Modifier.weight(1f))
            OutlinedButton(onClick = { confirm = true }, modifier = Modifier.fillMaxWidth().height(48.dp)) {
                Text("Forget this Mac", color = DC.err)
            }
        }
    }
    if (confirm) AlertDialog(
        onDismissRequest = { confirm = false },
        title = { Text("Forget this Mac?") },
        text = { Text("You will need to pair again with a new code.") },
        confirmButton = { TextButton({ confirm = false; vm.forget() }) { Text("Forget", color = DC.err) } },
        dismissButton = { TextButton({ confirm = false }) { Text("Cancel") } },
    )
}

@Composable
private fun Info(label: String, value: String) {
    Column {
        Text(label.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
        Text(value, fontSize = 16.sp)
    }
}
