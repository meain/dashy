package dev.meain.dashy

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.material3.SnackbarHostState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import dev.meain.dashy.ui.DashyTheme
import dev.meain.dashy.ui.HomeScreen
import dev.meain.dashy.ui.NewAgentScreen
import dev.meain.dashy.ui.PairScreen
import dev.meain.dashy.ui.SettingsScreen
import dev.meain.dashy.ui.ThreadScreen

class MainActivity : ComponentActivity() {
    private val vm: DashyViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycle.addObserver(object : DefaultLifecycleObserver {
            private var started = false
            override fun onStart(owner: LifecycleOwner) {
                if (started) vm.onForeground()
                started = true
            }
        })
        setContent {
            DashyTheme {
                val nav = rememberNavController()
                val snackbar = remember { SnackbarHostState() }
                val conn by vm.connection.collectAsState()
                val unpaired = conn is ConnectionState.Unpaired
                LaunchedEffect(Unit) { vm.messages.collect { snackbar.showSnackbar(it) } }
                LaunchedEffect(unpaired) {
                    if (unpaired && nav.currentDestination?.route != "pair") nav.navigate("pair") { popUpTo(0) }
                }
                NavHost(nav, startDestination = if (vm.prefs.token == null) "pair" else "home") {
                    composable("pair") {
                        PairScreen(vm, snackbar) { nav.navigate("home") { popUpTo("pair") { inclusive = true } } }
                    }
                    composable("home") {
                        HomeScreen(vm, snackbar, { nav.navigate("thread/$it") }, { nav.navigate("new") }, { nav.navigate("settings") })
                    }
                    composable("thread/{id}") { e ->
                        ThreadScreen(vm, e.arguments?.getString("id").orEmpty(), snackbar) { nav.popBackStack() }
                    }
                    composable("new") {
                        NewAgentScreen(vm, snackbar, { nav.popBackStack() }) { id ->
                            nav.navigate("thread/$id") { popUpTo("home") }
                        }
                    }
                    composable("settings") { SettingsScreen(vm, snackbar) { nav.popBackStack() } }
                }
            }
        }
    }
}
