package dev.meain.dashy.ui

import android.app.Activity
import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.filled.Close
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import dev.meain.dashy.ImagePayload
import dev.meain.dashy.Shared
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
import dev.meain.dashy.PastChat
import dev.meain.dashy.Project
import dev.meain.dashy.StartOptions
import dev.meain.dashy.StartParams
import dev.meain.dashy.ValueName
import dev.meain.dashy.UNENCRYPTED_WARNING
import dev.meain.dashy.isUnencryptedExposed
import dev.meain.dashy.isNodeId
import dev.meain.dashy.parsePairTarget
import dev.meain.dashy.pastChats
import dev.meain.dashy.startOptions
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material3.FilterChip

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun Page(title: String, snackbar: SnackbarHostState, onBack: (() -> Unit)?, vm: DashyViewModel, content: @Composable (androidx.compose.foundation.layout.PaddingValues) -> Unit) {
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

/** A labelled row of single-choice chips; [current] is the effective value, so defaults show selected. */
@Composable
internal fun OptionPicker(
    label: String, options: List<ValueName>, current: String,
    /** Only for a long list (OpenCode's models): the stars and last picks shown first, and starring one. */
    starred: List<String> = emptyList(), recent: List<String> = emptyList(), onStar: ((String) -> Unit)? = null,
    onPick: (String) -> Unit,
) {
    if (options.isEmpty()) return
    var searching by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    Column {
        Text(label.uppercase(), fontSize = 11.sp, fontWeight = FontWeight.Bold, color = DC.faint)
        if (options.size > LONG_MODEL_LIST) {
            // Hundreds of choices: show the current one and open a search page instead of a row of all of them.
            Text(
                (options.firstOrNull { it.value == current }?.name?.ifBlank { current } ?: current) + "  ▾", fontSize = 15.sp, fontWeight = FontWeight.Bold, color = DC.accent,
                modifier = Modifier.clickable { searching = true }.padding(vertical = 8.dp),
            )
            if (searching) ModelSearchDialog(options, current, starred, recent, onStar, { onPick(it); searching = false }, { searching = false })
            return@Column
        }
        // Plain text choices; the selected one is accent and bold.
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            options.forEach { o ->
                val on = o.value == current
                Text(
                    o.name.ifBlank { o.value }, fontSize = 15.sp, fontWeight = if (on) FontWeight.Bold else FontWeight.Normal, color = if (on) DC.accent else DC.muted,
                    modifier = Modifier.clickable { onPick(o.value) }.padding(vertical = 8.dp),
                )
            }
        }
    }
}

@Composable
fun PairScreen(
    vm: DashyViewModel, snackbar: SnackbarHostState, adding: Boolean = false, onBack: (() -> Unit)? = null,
    /** From a dashy://pair link: the form is filled in, and pairing waits for the user's tap. */
    prefill: dev.meain.dashy.PairTarget? = null,
    onPaired: () -> Unit,
) {
    val ctx = LocalContext.current
    // Adding an instance starts blank: a prefilled address would match, and overwrite, the active one.
    var host by rememberSaveable { mutableStateOf(prefill?.lan ?: if (adding) "" else vm.prefs.host.orEmpty()) }
    var node by rememberSaveable { mutableStateOf(prefill?.node ?: if (adding) "" else vm.prefs.node.orEmpty()) }
    var instanceName by rememberSaveable { mutableStateOf(prefill?.name.orEmpty()) }
    var debugHint by rememberSaveable { mutableStateOf(prefill?.debug == true) }
    var code by rememberSaveable { mutableStateOf(prefill?.code.orEmpty()) }
    var name by rememberSaveable { mutableStateOf(vm.prefs.deviceName) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var manual by rememberSaveable { mutableStateOf(prefill != null) }

    fun pair(h: String, n: String, c: String) {
        busy = true
        error = null
        vm.pair(h.ifBlank { null }, c, name.ifBlank { vm.prefs.deviceName }, n.trim().lowercase().ifBlank { null }, instanceName.trim(), debugHint) { err ->
            busy = false
            if (err == null) onPaired() else error = err
        }
    }

    Page(if (adding) "Add instance" else "Pair with your Mac", snackbar, onBack, vm) { pad ->
        Column(Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (prefill != null) Text("Opened from a pairing link. Check the details below, then tap Pair.", color = DC.need, fontSize = 13.sp)
            Text("On the Mac open Dashy, Settings, Remote and show the pairing QR code. For a debug instance, use its own Settings, Remote.", color = DC.muted)
            PlainField(instanceName, { instanceName = it }, Modifier.fillMaxWidth(), label = "Name for this instance (optional)", placeholder = "Dashy debug")
            Button(
                onClick = {
                    GmsBarcodeScanning.getClient(ctx as Activity).startScan()
                        .addOnSuccessListener { b ->
                            val parsed = b.rawValue?.let(::parsePairTarget)
                            if (parsed != null) {
                                host = parsed.lan.orEmpty()
                                node = parsed.node.orEmpty()
                                code = parsed.code
                                debugHint = parsed.debug
                                pair(host, node, code)
                            } else error = "That QR code is not a Dashy pairing code"
                        }
                        .addOnFailureListener { manual = true; error = "Scanner unavailable: ${it.message}. Enter the details below." }
                },
                enabled = !busy, modifier = Modifier.fillMaxWidth().height(52.dp),
            ) {
                Icon(Icons.Default.QrCodeScanner, null)
                Text("  Scan QR code")
            }
            OutlinedButton({ manual = !manual }, Modifier.fillMaxWidth().height(44.dp)) { Text(if (manual) "Hide details ▴" else "Enter details by hand ▾") }
            error?.let { Text(it, color = DC.err) }
            if (manual) {
            PlainField(host, { host = it }, Modifier.fillMaxWidth(), label = "Mac address on this network", placeholder = "192.168.1.6:7878")
            if (isUnencryptedExposed(host)) Text(UNENCRYPTED_WARNING, fontSize = 12.sp, color = DC.err)
            PlainField(node, { node = it.trim() }, Modifier.fillMaxWidth(), label = "iroh endpoint id (optional, works anywhere)")
            if (node.isNotBlank() && !isNodeId(node)) Text("An endpoint id is 64 hex characters.", fontSize = 12.sp, color = DC.err)
            PlainField(
                code, { code = it.uppercase() }, Modifier.fillMaxWidth(), label = "Pairing code",
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
            )
            PlainField(name, { name = it }, Modifier.fillMaxWidth(), label = "This phone's name")
            OutlinedButton(
                onClick = { pair(host, node, code) },
                enabled = !busy && (host.isNotBlank() || isNodeId(node)) && code.isNotBlank() && (node.isBlank() || isNodeId(node)),
                modifier = Modifier.fillMaxWidth().height(48.dp),
            ) {
                Text(if (busy) "Pairing…" else "Pair")
            }
            }
        }
    }
}

