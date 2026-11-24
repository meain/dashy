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
                val conn by vm.connection.collectAsState()
                val unpaired = conn is ConnectionState.Unpaired
                LaunchedEffect(Unit) { vm.messages.collect { snackbar.showSnackbar(it) } }
                LaunchedEffect(unpaired) {
                    if (unpaired && nav.currentDestination?.route != "pair") nav.navigate("pair") { popUpTo(0) }
                }
                LaunchedEffect(openAgent) {
                    openAgent?.let { id ->
                        openAgent = null
                        if (vm.prefs.token != null) nav.navigate("thread/$id") { launchSingleTop = true }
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
                LaunchedEffect(locked) { if (locked) promptUnlock() }
                // Outside a thread (the board, notes) only web images load; a thread reads Mac files through its agent.
                val webImages: suspend (String) -> MdImageResult = remember { { src -> vm.loadImage(null, src) } }
                androidx.compose.runtime.CompositionLocalProvider(dev.meain.dashy.ui.LocalMdImages provides webImages) {
                Box(Modifier.fillMaxSize()) {
                    NavHost(nav, startDestination = if (vm.prefs.token == null) "pair" else "home") {
                        composable("pair") {
                            PairScreen(vm, snackbar) { nav.navigate("home") { popUpTo("pair") { inclusive = true } } }
                        }
                        composable("home") {
                            MainScreen(
                                vm, snackbar, { nav.navigate("thread/$it") }, { shared = null; newOpen = true }, { nav.navigate("settings") },
                                onAddInstance = { nav.navigate("addinstance") },
                                onSchedule = { name -> scheduleOpen = name to "" },
                                onNote = { id -> nav.navigate(if (id == null) "note" else "note?id=${Uri.encode(id)}") },
                                onBoard = { nav.navigate("board") },
                            )
                            if (newOpen) key(shareTick) {
                                NewAgentSheet(
                                    vm, shared, onDismiss = { shared = null; newOpen = false },
                                    onSchedule = { text -> shared = null; newOpen = false; scheduleOpen = null to text },
                                ) { id ->
                                    shared = null
                                    newOpen = false
                                    nav.navigate("thread/$id")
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
                        composable("browse/{id}") { e ->
                            BrowseScreen(vm, e.arguments?.getString("id").orEmpty(), snackbar) { nav.popBackStack() }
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
                            PairScreen(vm, snackbar, adding = true, onBack = { nav.popBackStack() }) {
                                nav.navigate("home") { popUpTo("home") { inclusive = false }; launchSingleTop = true }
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
            Intent.ACTION_SEND -> {
                val text = i.getStringExtra(Intent.EXTRA_TEXT)
                val image = if (i.type?.startsWith("image/") == true) {
                    IntentCompat.getParcelableExtra(i, Intent.EXTRA_STREAM, Uri::class.java)?.takeIf { isContentUri(it.scheme) }
                } else null
                if (text != null || image != null) {
                    shared = Shared(text, image)
                    shareTick++
                }
            }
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

@androidx.compose.runtime.Composable
private fun LockScreen(onUnlock: () -> Unit) {
    Box(Modifier.fillMaxSize().background(DC.bg).clickable(remember { MutableInteractionSource() }, null) {}, Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text("Dashy is locked", fontSize = 20.sp, fontWeight = FontWeight.Bold, color = DC.text)
            Button(onUnlock) { Text("Unlock") }
        }
    }
}
