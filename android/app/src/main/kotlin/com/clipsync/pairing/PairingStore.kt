package com.clipsync.pairing

import android.content.Context
import android.net.Uri
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import android.util.Base64

data class Pairing(
    val host: String,
    val port: Int,
    val fingerprintHex: String,
    val pskBytes: ByteArray,
    val peerName: String
)

class PairingStore(context: Context) {

    private val prefs = run {
        val masterKey = MasterKey.Builder(context.applicationContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context.applicationContext,
            PREFS_NAME,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }

    fun isPaired(): Boolean = prefs.contains(KEY_HOST)

    fun load(): Pairing? {
        if (!isPaired()) return null
        val host = prefs.getString(KEY_HOST, null) ?: return null
        val port = prefs.getInt(KEY_PORT, -1).takeIf { it > 0 } ?: return null
        val fp = prefs.getString(KEY_FP, null) ?: return null
        val pskB64 = prefs.getString(KEY_PSK, null) ?: return null
        val name = prefs.getString(KEY_NAME, "Mac") ?: "Mac"
        val psk = Base64.decode(pskB64, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        return Pairing(host, port, fp, psk, name)
    }

    fun save(p: Pairing) {
        prefs.edit()
            .putString(KEY_HOST, p.host)
            .putInt(KEY_PORT, p.port)
            .putString(KEY_FP, p.fingerprintHex.lowercase())
            .putString(
                KEY_PSK,
                Base64.encodeToString(p.pskBytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            )
            .putString(KEY_NAME, p.peerName)
            .apply()
    }

    fun clear() {
        prefs.edit().clear().apply()
    }

    companion object {
        private const val PREFS_NAME = "clipsync_pairing"
        private const val KEY_HOST = "host"
        private const val KEY_PORT = "port"
        private const val KEY_FP = "fp"
        private const val KEY_PSK = "psk"
        private const val KEY_NAME = "name"

        // why: QR encodes a clipsync://pair?... URL; parse it once here
        fun parseUri(uri: String): Pairing? {
            return try {
                val u = Uri.parse(uri)
                if (u.scheme != "clipsync" || u.host != "pair") return null
                val host = u.getQueryParameter("host") ?: return null
                val port = u.getQueryParameter("port")?.toIntOrNull() ?: return null
                val fp = u.getQueryParameter("fp") ?: return null
                val pskB64 = u.getQueryParameter("psk") ?: return null
                val name = u.getQueryParameter("name") ?: "Mac"
                val psk = Base64.decode(pskB64, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
                Pairing(host, port, fp.lowercase(), psk, name)
            } catch (_: Throwable) {
                null
            }
        }
    }
}
