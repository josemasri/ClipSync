package com.clipsync.ui

import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.clipsync.R
import com.clipsync.pairing.PairingStore
import com.clipsync.service.ClipSyncForegroundService
import com.clipsync.service.ClipboardAccessibilityService

class MainActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                MainScreen()
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MainScreen() {
    val context = LocalContext.current
    val store = remember { PairingStore(context) }
    var paired by remember { mutableStateOf(store.isPaired()) }
    var accessibilityOn by remember { mutableStateOf(ClipboardAccessibilityService.isEnabled()) }
    val conn by ClipSyncForegroundService.state.collectAsState()

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val obs = LifecycleEventObserver { _, ev ->
            if (ev == Lifecycle.Event.ON_RESUME) {
                paired = store.isPaired()
                accessibilityOn = ClipboardAccessibilityService.isEnabled()
            }
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    Scaffold(
        topBar = { TopAppBar(title = { Text(stringRes(R.string.app_name)) }) }
    ) { pad ->
        Column(
            modifier = Modifier.fillMaxSize().padding(pad).padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            val label = when {
                !paired -> stringRes(R.string.status_not_paired)
                !accessibilityOn -> stringRes(R.string.status_paired_accessibility_off)
                conn == ClipSyncForegroundService.ConnState.Connected -> stringRes(R.string.status_paired_running)
                else -> "Connecting…"
            }
            Text(label, style = MaterialTheme.typography.titleLarge)
            Spacer(Modifier.height(8.dp))

            when {
                !paired -> Button(onClick = {
                    context.startActivity(Intent(context, PairingActivity::class.java))
                }) { Text(stringRes(R.string.action_pair)) }

                !accessibilityOn -> Button(onClick = {
                    context.startActivity(
                        Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                }) { Text(stringRes(R.string.action_open_accessibility)) }

                else -> Button(onClick = {
                    ClipSyncForegroundService.stop(context)
                    store.clear()
                    paired = false
                }) { Text(stringRes(R.string.action_unpair)) }
            }

            Spacer(Modifier.size(8.dp))
            Text(
                if (paired) "Peer: ${store.load()?.peerName ?: "Mac"}" else "",
                style = MaterialTheme.typography.bodySmall
            )
        }
    }
}

@Composable
private fun stringRes(id: Int): String {
    val ctx = LocalContext.current
    return ctx.getString(id)
}
