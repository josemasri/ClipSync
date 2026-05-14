package com.clipsync.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.core.content.FileProvider
import com.clipsync.transport.ClipFrame
import com.clipsync.transport.Frame
import com.clipsync.transport.FrameType
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentLinkedDeque

class ClipboardBridge(private val context: Context) {

    private val cm = context.applicationContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
    private val recentHashes = ConcurrentLinkedDeque<String>()
    private val ringCap = 8

    fun apply(frame: ClipFrame) {
        // why: record hash BEFORE setPrimaryClip so the accessibility-driven echo is suppressed
        rememberHash(frame.hashHex)
        when (frame.type) {
            FrameType.TEXT -> {
                val text = String(frame.payload, Charsets.UTF_8)
                cm.setPrimaryClip(ClipData.newPlainText("ClipSync", text))
            }
            FrameType.IMAGE -> {
                val uri = writeIncomingPng(frame.payload) ?: return
                cm.setPrimaryClip(ClipData.newUri(context.contentResolver, "ClipSync image", uri))
            }
        }
    }

    fun readPrimary(): ReadResult? {
        if (!cm.hasPrimaryClip()) return null
        val clip = cm.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        val item = clip.getItemAt(0)
        item.uri?.let { uri ->
            val mime = context.contentResolver.getType(uri).orEmpty()
            if (mime.startsWith("image/")) {
                val bytes = readUriBytes(uri) ?: return null
                val png = transcodeToPng(bytes) ?: return null
                return ReadResult.Image(png)
            }
        }
        val text = item.coerceToText(context)?.toString()?.takeIf { it.isNotEmpty() } ?: return null
        return ReadResult.Text(text)
    }

    fun shouldSkipBroadcast(hashHex: String): Boolean {
        return recentHashes.contains(hashHex)
    }

    fun rememberHash(hashHex: String) {
        if (recentHashes.contains(hashHex)) return
        recentHashes.addFirst(hashHex)
        while (recentHashes.size > ringCap) recentHashes.pollLast()
    }

    private fun writeIncomingPng(bytes: ByteArray): Uri? = try {
        val dir = File(context.cacheDir, "incoming").apply { mkdirs() }
        val file = File(dir, "${UUID.randomUUID()}.png")
        file.outputStream().use { it.write(bytes) }
        FileProvider.getUriForFile(context, "com.clipsync.fileprovider", file)
    } catch (_: Throwable) {
        null
    }

    private fun readUriBytes(uri: Uri): ByteArray? = try {
        context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
    } catch (_: Throwable) {
        null
    }

    private fun transcodeToPng(bytes: ByteArray): ByteArray? = try {
        val bmp: Bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        out.toByteArray()
    } catch (_: Throwable) {
        null
    }

    sealed class ReadResult {
        data class Text(val text: String) : ReadResult()
        data class Image(val pngBytes: ByteArray) : ReadResult()
    }

    fun hashOf(payload: ByteArray): String = Frame.sha256Hex(payload)
}
