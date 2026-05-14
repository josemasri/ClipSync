package com.clipsync.service

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.Build.VERSION
import androidx.core.app.NotificationCompat
import androidx.lifecycle.LifecycleService
import androidx.lifecycle.lifecycleScope
import com.clipsync.ClipSyncApplication
import com.clipsync.R
import com.clipsync.clipboard.ClipboardBridge
import com.clipsync.discovery.NsdDiscovery
import com.clipsync.pairing.PairingStore
import com.clipsync.transport.FrameType
import com.clipsync.transport.WsClient
import com.clipsync.transport.WsEvent
import kotlinx.coroutines.CompletableJob
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class ClipSyncForegroundService : LifecycleService() {

    private var supervisor: Job? = null
    private var ws: WsClient? = null
    private lateinit var bridge: ClipboardBridge
    private lateinit var store: PairingStore

    override fun onCreate() {
        super.onCreate()
        bridge = ClipboardBridge(this)
        store = PairingStore(this)
        _state.value = ConnState.Connecting
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)
        startForegroundNotification()
        if (intent?.action == ACTION_STOP) {
            stopSelfClean()
            return START_NOT_STICKY
        }
        if (supervisor == null || supervisor?.isActive != true) {
            supervisor = lifecycleScope.launch { supervise() }
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent): IBinder? {
        super.onBind(intent)
        return null
    }

    override fun onDestroy() {
        runningInstance = null
        supervisor?.cancel()
        ws?.close(1000, "service-destroyed")
        ws = null
        super.onDestroy()
    }

    private fun startForegroundNotification() {
        runningInstance = this
        val stopIntent = Intent(this, ClipSyncForegroundService::class.java).apply { action = ACTION_STOP }
        val stopPi = PendingIntent.getService(
            this, 1, stopIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notif: Notification = NotificationCompat.Builder(this, ClipSyncApplication.CHANNEL_ID)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.status_paired_running))
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setOngoing(true)
            .addAction(0, getString(R.string.action_unpair), stopPi)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIF_ID, notif)
        }
    }

    private fun stopSelfClean() {
        ws?.close(1000, "user-stop")
        supervisor?.cancel()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private suspend fun supervise() {
        val backoffs = longArrayOf(1000, 2000, 4000, 8000, 16000, 30000)
        var attempt = 0
        val nsd = NsdDiscovery(this)
        while (lifecycleScope.isActive) {
            val pairing = store.load()
            if (pairing == null) {
                _state.value = ConnState.Disconnected
                stopSelfClean()
                return
            }
            _state.value = ConnState.Connecting
            val addr = withContext(Dispatchers.IO) { nsd.resolveHost(pairing.host) }
            if (addr == null) {
                _state.value = ConnState.Disconnected
                delay(backoffs[minOf(attempt, backoffs.lastIndex)])
                attempt++
                continue
            }
            val client = WsClient(pairing, deviceName = android.os.Build.MODEL ?: "Android")
            ws = client
            client.connect(addr.hostAddress ?: pairing.host)
            val terminated = consume(client)
            client.close(1000, "supervisor-rotate")
            ws = null
            if (terminated.cleanUserStop) return
            if (terminated.authenticatedOnce) attempt = 0
            delay(backoffs[minOf(attempt, backoffs.lastIndex)])
            attempt++
        }
    }

    private data class Termination(val authenticatedOnce: Boolean, val cleanUserStop: Boolean)

    private suspend fun consume(client: WsClient): Termination {
        var authedOnce = false
        var pollJob: Job? = null
        try {
            for (event in client.events) {
                when (event) {
                    is WsEvent.Connecting -> _state.value = ConnState.Connecting
                    is WsEvent.Authenticated -> {
                        authedOnce = true
                        _state.value = ConnState.Connected
                        pollJob = lifecycleScope.launch { clipboardPollLoop(client) }
                    }
                    is WsEvent.Frame -> handleIncoming(event.clip)
                    is WsEvent.Closed -> {
                        _state.value = ConnState.Disconnected
                        pollJob?.cancel()
                        return Termination(authedOnce, cleanUserStop = event.code == 1000 && event.reason == "user-stop")
                    }
                    is WsEvent.Failed -> {
                        _state.value = ConnState.Disconnected
                        pollJob?.cancel()
                        return Termination(authedOnce, cleanUserStop = false)
                    }
                }
            }
        } finally {
            pollJob?.cancel()
        }
        return Termination(authedOnce, cleanUserStop = false)
    }

    private fun handleIncoming(frame: com.clipsync.transport.ClipFrame) {
        if (frame.origin == "android") return
        bridge.apply(frame)
    }

    private suspend fun clipboardPollLoop(client: WsClient) {
        // why: even with the accessibility service connected, we still poll the primary clip
        // periodically as a safety net; Android offers no global change broadcast.
        while (true) {
            broadcastIfChanged(client)
            delay(750)
        }
    }

    private fun broadcastIfChanged(client: WsClient) {
        val read = bridge.readPrimary() ?: return
        when (read) {
            is ClipboardBridge.ReadResult.Text -> {
                val hash = bridge.hashOf(read.text.toByteArray(Charsets.UTF_8))
                if (bridge.shouldSkipBroadcast(hash)) return
                bridge.rememberHash(hash)
                client.sendText(read.text)
            }
            is ClipboardBridge.ReadResult.Image -> {
                val hash = bridge.hashOf(read.pngBytes)
                if (bridge.shouldSkipBroadcast(hash)) return
                bridge.rememberHash(hash)
                client.sendImagePng(read.pngBytes)
            }
        }
    }

    enum class ConnState { Disconnected, Connecting, Connected }

    companion object {
        private const val NOTIF_ID = 1001
        const val ACTION_STOP = "com.clipsync.action.STOP"

        @Volatile private var runningInstance: ClipSyncForegroundService? = null

        private val _state = MutableStateFlow(ConnState.Disconnected)
        val state: StateFlow<ConnState> = _state.asStateFlow()

        fun isRunning(): Boolean = runningInstance != null

        fun start(context: Context) {
            val i = Intent(context, ClipSyncForegroundService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(i)
            } else {
                context.startService(i)
            }
        }

        fun stop(context: Context) {
            val i = Intent(context, ClipSyncForegroundService::class.java).apply { action = ACTION_STOP }
            context.startService(i)
        }

        fun notifyClipboardMaybeChanged() {
            // hook for accessibility events; the poll loop will pick it up on next tick
        }
    }
}
