package com.clipsync.transport

import android.util.Base64
import com.clipsync.crypto.PSKAuth
import com.clipsync.pairing.Pairing
import kotlinx.coroutines.channels.Channel
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

sealed class WsEvent {
    object Connecting : WsEvent()
    object Authenticated : WsEvent()
    data class Frame(val clip: ClipFrame) : WsEvent()
    data class Closed(val code: Int, val reason: String) : WsEvent()
    data class Failed(val error: Throwable) : WsEvent()
}

class WsClient(
    private val pairing: Pairing,
    private val deviceName: String
) {

    val events: Channel<WsEvent> = Channel(Channel.BUFFERED)

    private var socket: WebSocket? = null
    @Volatile private var authenticated = false

    private val pinnedFp = pairing.fingerprintHex.lowercase()

    // why: pin the exact cert by SHA-256 of its DER encoding; no chain validation needed
    private val trustManager = object : X509TrustManager {
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {}
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            val cert = chain?.firstOrNull() ?: throw javax.net.ssl.SSLException("no cert")
            val fp = fingerprintHex(cert.encoded)
            if (!constantTimeEqualsHex(fp, pinnedFp)) {
                throw javax.net.ssl.SSLPeerUnverifiedException("pin mismatch: $fp")
            }
        }
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    private val client: OkHttpClient by lazy {
        val sslCtx = SSLContext.getInstance("TLSv1.3").apply {
            init(null, arrayOf<TrustManager>(trustManager), java.security.SecureRandom())
        }
        OkHttpClient.Builder()
            .sslSocketFactory(sslCtx.socketFactory, trustManager)
            .hostnameVerifier { _, _ -> true } // why: cert is pinned by fingerprint; CN/SAN unused
            .pingInterval(20, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .build()
    }

    fun connect(resolvedHost: String) {
        val req = Request.Builder()
            .url("wss://$resolvedHost:${pairing.port}/ws")
            .build()
        socket = client.newWebSocket(req, listener)
        events.trySend(WsEvent.Connecting)
    }

    fun sendText(text: String): Boolean {
        if (!authenticated) return false
        return socket?.send(Frame.buildText(text)) == true
    }

    fun sendImagePng(pngBytes: ByteArray): Boolean {
        if (!authenticated) return false
        return socket?.send(Frame.buildImagePng(pngBytes)) == true
    }

    fun close(code: Int = 1000, reason: String = "bye") {
        try { socket?.close(code, reason) } catch (_: Throwable) {}
        socket = null
        authenticated = false
    }

    private val listener = object : WebSocketListener() {
        override fun onOpen(webSocket: WebSocket, response: Response) {
            // wait for server's first binary frame (challenge)
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
            if (!authenticated) {
                handleChallenge(webSocket, bytes)
            } else {
                val frame = Frame.parse(bytes) ?: run {
                    webSocket.close(4400, "malformed")
                    return
                }
                events.trySend(WsEvent.Frame(frame))
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(code, reason)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            authenticated = false
            events.trySend(WsEvent.Closed(code, reason))
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            authenticated = false
            events.trySend(WsEvent.Failed(t))
        }
    }

    private fun handleChallenge(socket: WebSocket, bytes: ByteString) {
        try {
            val j = JSONObject(bytes.utf8())
            if (j.has("ok")) {
                if (j.optBoolean("ok")) {
                    authenticated = true
                    events.trySend(WsEvent.Authenticated)
                } else {
                    socket.close(4401, "auth")
                }
                return
            }
            val nonceB64 = j.getString("nonce")
            val nonceBytes = Base64.decode(nonceB64, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            val mac = PSKAuth.hmacSha256(pairing.pskBytes, nonceBytes)
            val macB64 = Base64.encodeToString(mac, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            val reply = JSONObject().apply {
                put("v", 1)
                put("mac", macB64)
                put("name", deviceName)
            }
            socket.send(reply.toString().toByteArray(Charsets.UTF_8).toByteString())
        } catch (_: Throwable) {
            socket.close(4400, "malformed")
        }
    }

    companion object {
        private fun fingerprintHex(der: ByteArray): String {
            val d = MessageDigest.getInstance("SHA-256").digest(der)
            val sb = StringBuilder(d.size * 2)
            for (b in d) sb.append("%02x".format(b.toInt() and 0xFF))
            return sb.toString()
        }

        private fun constantTimeEqualsHex(a: String, b: String): Boolean {
            if (a.length != b.length) return false
            var diff = 0
            for (i in a.indices) diff = diff or (a[i].code xor b[i].code)
            return diff == 0
        }
    }
}
