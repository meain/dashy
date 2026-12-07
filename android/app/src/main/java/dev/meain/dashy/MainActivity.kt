package dev.meain.dashy

import android.content.Intent
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.view.WindowManager
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_WEAK
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.material3.Button
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.core.view.WindowCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import dev.meain.dashy.ui.DC
import dev.meain.dashy.ui.DashyTheme
import dev.meain.dashy.ui.BoardEntryScreen
import dev.meain.dashy.ui.BoardScreen
import dev.meain.dashy.ui.BrowseScreen
import dev.meain.dashy.ui.Incoming
import dev.meain.dashy.ui.ShareSheet
import dev.meain.dashy.ui.CommentsScreen
import dev.meain.dashy.ui.MainScreen
import dev.meain.dashy.ui.ReviewScreen
import dev.meain.dashy.ui.ScheduleSheet
import dev.meain.dashy.ui.NewAgentSheet
import dev.meain.dashy.ui.NoteScreen
import dev.meain.dashy.ui.PairScreen
import dev.meain.dashy.ui.SettingsScreen
import dev.meain.dashy.ui.ThreadScreen

/** Content handed over by the system share sheet. */
data class Shared(val text: String?, val image: Uri?)

private const val STATE_LOCKED = "locked"

class MainActivity : FragmentActivity() {
    private val vm: DashyViewModel by viewModels()
    private val dashy get() = application as DashyApp

    private var locked by mutableStateOf(false)
    private var backgroundedAt: Long? = null
    private var prompting = false
    private var openAgent by mutableStateOf<String?>(null)
    private var openBoard by mutableStateOf<String?>(null)
    private var shared by mutableStateOf<Shared?>(null)
    private var shareTick by mutableStateOf(0)
    private var incoming by mutableStateOf<Incoming?>(null)
    private var incomingTick by mutableStateOf(0)
    private var link by mutableStateOf<DashyLink?>(null)
    private var pairLink by mutableStateOf<PairTarget?>(null)
    private var newOpen by mutableStateOf(false)
    /** The schedule sheet: the schedule's name (null for a new one) and a prompt to start it with. */
    private var scheduleOpen by mutableStateOf<Pair<String?, String>?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        locked = initialLocked(vm.settings.value.appLock, savedInstanceState?.getBoolean(STATE_LOCKED), dashy.unlocked)
        if (!locked) dashy.unlocked = true
        handleIntent(intent)
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            private var started = false
            override fun onStart(owner: LifecycleOwner) {
                dashy.foreground = true
                dashy.board.kick()
                if (started) vm.onForeground()
                started = true
                if (shouldLock(vm.settings.value.appLock, backgroundedAt, SystemClock.elapsedRealtime())) locked = true
                backgroundedAt = null
                if (vm.settings.value.stayConnected && vm.prefs.token != null) ConnectionService.sync(this@MainActivity, true)
            }

            override fun onStop(owner: LifecycleOwner) {
                dashy.foreground = false
                backgroundedAt = SystemClock.elapsedRealtime()
            }
        })
        setContent {
            val settings by vm.settings.collectAsState()
            DashyTheme(settings.theme, settings.textScale) {
                val view = LocalView.current
                SideEffect {
                    window.setBackgroundDrawable(ColorDrawable(DC.bg.toArgb()))
                    WindowCompat.getInsetsController(window, view).apply {
                        isAppearanceLightStatusBars = !DC.dark
                        isAppearanceLightNavigationBars = !DC.dark
                    }
                }
                LaunchedEffect(settings.secure) {
                    if (settings.secure) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
                val nav = rememberNavController()
                val snackbar = remember { SnackbarHostState() }
                val paneSnackbar = remember { SnackbarHostState() }
                val conn by vm.connection.collectAsState()
                val unpaired = conn is ConnectionState.Unpaired
                LaunchedEffect(Unit) { vm.messages.collect { snackbar.showSnackbar(it) } }
                LaunchedEffect(unpaired) {
                    if (unpaired && nav.currentDestination?.route != "pair") nav.navigate("pair") { popUpTo(0) }
                }
                // At 600dp and wider (tablet, landscape, an open foldable) Home shows the list and the thread side by side.
                val wide = twoPane(LocalConfiguration.current.screenWidthDp)
                var paneAgent by rememberSaveable { mutableStateOf<String?>(null) }
                val openThread: (String) -> Unit = { id ->
                    if (wide) {
                        paneAgent = id
                        if (nav.currentDestination?.route != "home") nav.navigate("home") { popUpTo("home") { inclusive = false }; launchSingleTop = true }
                    } else nav.navigate("thread/$id") { launchSingleTop = true }
                }
                LaunchedEffect(wide) {
                    val id = paneAgent
                    if (!wide && id != null) { paneAgent = null; if (nav.currentDestination?.route == "home") nav.navigate("thread/$id") }
                }
                LaunchedEffect(openAgent) {
                    openAgent?.let { id ->
                        openAgent = null
                        if (vm.prefs.token != null) openThread(id)
                    }
                }
                LaunchedEffect(openBoard) {
                    openBoard?.let { id ->
                        openBoard = null
                        if (vm.prefs.token != null) nav.navigate("board/${Uri.encode(id)}") { launchSingleTop = true }
                    }
                }
                LaunchedEffect(shareTick) {
                    if (shareTick > 0 && shared != null && vm.prefs.token != null) {
                        nav.navigate("home") { popUpTo("home") { inclusive = false }; launchSingleTop = true }
                        newOpen = true
                    }
                }
                LaunchedEffect(incomingTick) {
                    if (incomingTick > 0 && incoming != null) {
                        if (vm.prefs.token == null) { incoming = null; vm.toast("Pair with your Mac first") }
                        else nav.navigate("home") { popUpTo("home") { inclusive = false }; launchSingleTop = true }
                    }
                }
                // A dashy:// link waits for the agent list (a cold start connects first), then fills, never sends.
                val agentsNow by vm.agents.collectAsState()
                LaunchedEffect(link, agentsNow) {
                    val l = link ?: return@LaunchedEffect
                    when (l) {
                        is DashyLink.Pair -> {
                            link = null
                            pairLink = l.target
                            if (vm.prefs.token == null) nav.navigate("pair") { popUpTo(0) } else nav.navigate("addinstance")
                        }
                        is DashyLink.Refused -> { link = null; vm.toast(l.reason) }
                        is DashyLink.Send, is DashyLink.Open -> {
                            if (vm.prefs.token == null) { link = null; vm.toast("Pair with your Mac first"); return@LaunchedEffect }
                            if (agentsNow.isEmpty()) return@LaunchedEffect
                            link = null
                            val ref = if (l is DashyLink.Send) l.agent else (l as DashyLink.Open).agent
                            matchAgent(ref, agentsNow).onSuccess { a ->
                                if (l is DashyLink.Send) vm.addLinkDraft(a.id, l.text)
                                openThread(a.id)
                            }.onFailure { vm.toast(it.message ?: "No such agent") }
                        }
                    }
                }
                LaunchedEffect(link) {
                    if (link == null) return@LaunchedEffect
                    kotlinx.coroutines.delay(20_000)
                    if (link != null) { link = null; vm.toast("The link's agent did not load: is the Mac reachable?") }
                }
                LaunchedEffect(locked) { if (locked) promptUnlock() }
                // Outside a thread (the board, notes) only web images load; a thread reads Mac files through its agent.
                val webImages: suspend (String) -> MdImageResult = remember { { src -> vm.loadImage(null, src) } }
                androidx.compose.runtime.CompositionLocalProvider(dev.meain.dashy.ui.LocalMdImages provides webImages) {
                Box(Modifier.fillMaxSize()) {
                    NavHost(nav, startDestination = if (vm.prefs.token == null) "pair" else "home") {
                        composable("pair") {
                            key(pairLink) {
                                PairScreen(vm, snackbar, prefill = pairLink) { pairLink = null; nav.navigate("home") { popUpTo("pair") { inclusive = true } } }
                            }
                        }
                        composable("home") {
                            val home: @Composable (Modifier) -> Unit = { m ->
                                Box(m) {
                                    MainScreen(
                                        vm, snackbar, openThread, { shared = null; newOpen = true }, { nav.navigate("settings") },
                                        onAddInstance = { nav.navigate("addinstance") },
                                        onSchedule = { name -> scheduleOpen = name to "" },
                                        onNote = { id -> nav.navigate(if (id == null) "note" else "note?id=${Uri.encode(id)}") },
                                        onBoard = { nav.navigate("board") },
                                    )
                                }
                            }
                            if (!wide) home(Modifier.fillMaxSize())
                            else Row(Modifier.fillMaxSize()) {
                                home(Modifier.weight(0.42f).fillMaxHeight())
                                Box(Modifier.width(1.dp).fillMaxHeight().background(DC.line))
                                Box(Modifier.weight(0.58f).fillMaxHeight()) {
                                    val id = paneAgent
                                    if (id == null) Box(Modifier.fillMaxSize().background(DC.bg), Alignment.Center) {
                                        Text("Pick an agent", color = DC.muted)
                                    } else key(id) {
                                        // Its own snackbar host, so a message shows once (in the list pane), not twice.
                                        ThreadScreen(
                                            vm, id, false, paneSnackbar,
                                            onOpenSub = { nav.navigate("thread/$it?ro=true") }, onBack = { paneAgent = null },
                                            onReview = { nav.navigate("review/$id") }, onComments = { nav.navigate("comments/$id") },
                                            onBrowse = { nav.navigate("browse/$id") },
                                            onOpenFile = { nav.navigate("browse/$id?open=${Uri.encode(it)}") },
                                            onOpenPath = { nav.navigate(chatFileRoute(id, it)) },
                                        )
                                    }
                                }
                            }
                            if (newOpen) key(shareTick) {
                                NewAgentSheet(
                                    vm, shared, onDismiss = { shared = null; newOpen = false },
                                    onSchedule = { text -> shared = null; newOpen = false; scheduleOpen = null to text },
                                ) { id ->
                                    shared = null
                                    newOpen = false
                                    openThread(id)
                                }
                            }
                            incoming?.let { inc ->
                                key(incomingTick) {
                                    ShareSheet(vm, inc, onDismiss = { incoming = null }) { id -> incoming = null; openThread(id) }
                                }
                            }
                            // Editing or creating a schedule is a sheet over Home, like starting an agent.
                            scheduleOpen?.let { (name, prompt) -> ScheduleSheet(vm, name, prompt) { scheduleOpen = null } }
                        }
                        composable(
                            "thread/{id}?ro={ro}",
                            arguments = listOf(navArgument("ro") { type = NavType.BoolType; defaultValue = false }),
                        ) { e ->
                            val id = e.arguments?.getString("id").orEmpty()
                            ThreadScreen(
                                vm, id, e.arguments?.getBoolean("ro") == true, snackbar,
                                onOpenSub = { nav.navigate("thread/$it?ro=true") }, onBack = { nav.popBackStack() },
                                onReview = { nav.navigate("review/$id") }, onComments = { nav.navigate("comments/$id") },
                                onBrowse = { nav.navigate("browse/$id") },
                                onOpenFile = { nav.navigate("browse/$id?open=${Uri.encode(it)}") },
                                onOpenPath = { nav.navigate(chatFileRoute(id, it)) },
                            )
                        }
                        composable("review/{id}") { e ->
                            val id = e.arguments?.getString("id").orEmpty()
                            ReviewScreen(
                                vm, id, snackbar, onBack = { nav.popBackStack() },
                                onComments = { nav.navigate("comments/$id") }, onBrowse = { nav.navigate("browse/$id") },
                            )
                        }
                        composable("comments/{id}") { e ->
                            CommentsScreen(vm, e.arguments?.getString("id").orEmpty(), snackbar) { nav.popBackStack() }
                        }
                        composable(
                            "browse/{id}?open={open}&line={line}&repo={repo}&outside={outside}",
                            arguments = listOf(
                                navArgument("open") { type = NavType.StringType; nullable = true; defaultValue = null },
                                navArgument("line") { type = NavType.IntType; defaultValue = 0 },
                                navArgument("repo") { type = NavType.StringType; nullable = true; defaultValue = null },
                                navArgument("outside") { type = NavType.BoolType; defaultValue = false },
                            ),
                        ) { e ->
                            BrowseScreen(
                                vm, e.arguments?.getString("id").orEmpty(), snackbar, e.arguments?.getString("open"),
                                openLine = e.arguments?.getInt("line")?.takeIf { it > 0 }, openRepo = e.arguments?.getString("repo"),
                                openOutside = e.arguments?.getBoolean("outside") == true,
                            ) { nav.popBackStack() }
                        }
                        composable(
                            "note?id={id}",
                            arguments = listOf(navArgument("id") { type = NavType.StringType; nullable = true; defaultValue = null }),
                        ) { e ->
                            NoteScreen(
                                vm, e.arguments?.getString("id"), snackbar, onBack = { nav.popBackStack() },
                                // The note's text becomes the prompt of the new-agent sheet, over Home.
                                onSendToAgent = { text -> shared = Shared(text, null); shareTick++ },
                            )
                        }
                        composable("board") {
                            BoardScreen(vm, snackbar, onOpen = { nav.navigate("board/${Uri.encode(it)}") }) { nav.popBackStack() }
                        }
                        composable("board/{id}") { e ->
                            BoardEntryScreen(vm, e.arguments?.getString("id").orEmpty(), snackbar) { nav.popBackStack() }
                        }
                        composable("settings") { SettingsScreen(vm, snackbar, onAddInstance = { nav.navigate("addinstance") }) { nav.popBackStack() } }
                        composable("addinstance") {
                            key(pairLink) {
                                PairScreen(vm, snackbar, adding = true, onBack = { pairLink = null; nav.popBackStack() }, prefill = pairLink) {
                                    pairLink = null
                                    nav.navigate("home") { popUpTo("home") { inclusive = false }; launchSingleTop = true }
                                }
                            }
                        }
                    }
                    if (locked) LockScreen { promptUnlock() }
                }
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_LOCKED, locked)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(i: Intent?) {
        when (i?.action) {
            // Only our own notification PendingIntents carry the per-install nonce; anything else just opens home.
            "dev.meain.dashy.OPEN" ->
                if (i.getStringExtra(EXTRA_NONCE) == vm.prefs.openNonce) openAgent = i.getStringExtra(EXTRA_AGENT)
            ACTION_OPEN_BOARD ->
                if (i.getStringExtra(EXTRA_NONCE) == vm.prefs.openNonce) openBoard = i.getStringExtra(EXTRA_BOARD)
            Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE -> {
                val text = i.getStringExtra(Intent.EXTRA_TEXT)
                val uris = (if (i.action == Intent.ACTION_SEND) listOfNotNull(IntentCompat.getParcelableExtra(i, Intent.EXTRA_STREAM, Uri::class.java))
                else IntentCompat.getParcelableArrayListExtra(i, Intent.EXTRA_STREAM, Uri::class.java).orEmpty())
                    .filter { isContentUri(it.scheme) }
                if (text != null || uris.isNotEmpty()) {
                    incoming = Incoming(text, uris, uris.map { contentResolver.getType(it) ?: i.type })
                    incomingTick++
                }
            }
            Intent.ACTION_VIEW -> i.dataString?.let(::parseDashyLink)?.let { link = it }
        }
        i?.action = null // handled once, even if the activity is recreated
    }

    private fun promptUnlock() {
        if (prompting) return
        prompting = true
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock Dashy")
            .setAllowedAuthenticators(BIOMETRIC_WEAK or DEVICE_CREDENTIAL)
            .build()
        BiometricPrompt(
            this, ContextCompat.getMainExecutor(this),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    prompting = false
                    dashy.unlocked = true
                    locked = false
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    prompting = false
                }
            },
        ).authenticate(info)
    }
}

/** The viewer route for a file a chat link named: the Mac says which repo it is in, or that it is outside them (read-only). */
private fun chatFileRoute(agent: String, r: dev.meain.dashy.ResolvedPath): String =
    "browse/$agent?open=${Uri.encode(r.abs)}&line=${r.line ?: 0}&outside=${r.outside}" + (r.repo?.let { "&repo=${Uri.encode(it)}" } ?: "")

@androidx.compose.runtime.Composable
private fun LockScreen(onUnlock: () -> Unit) {
    Box(Modifier.fillMaxSize().background(DC.bg).clickable(remember { MutableInteractionSource() }, null) {}, Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Dashy is locked", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = DC.text)
            Button(onUnlock) { Text("Unlock") }
        }
    }
}
