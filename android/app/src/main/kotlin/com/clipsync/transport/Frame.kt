package com.clipsync.transport

import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID

enum class FrameType(val wire: String, val mime: String) {
    TEXT("text", "text/plain;charset=utf-8"),
    IMAGE("image", "image/png")
}

data class ClipFrame(
    val id: String,
    val type: FrameType,
    val mime: String,
    val size: Int,
    val ts: Long,
    val origin: String,
    val hashHex: String,
    val payload: ByteArray
)

object Frame {

    const val MAX_PAYLOAD = 10 * 1024 * 1024
    private const val LF: Byte = 0x0A

    fun buildText(text: String, origin: String = "android"): ByteString {
        val bytes = text.toByteArray(Charsets.UTF_8)
        return build(FrameType.TEXT, bytes, origin)
    }

    fun buildImagePng(pngBytes: ByteArray, origin: String = "android"): ByteString =
        build(FrameType.IMAGE, pngBytes, origin)

    fun build(type: FrameType, payload: ByteArray, origin: String): ByteString {
        require(payload.size <= MAX_PAYLOAD) { "payload too large" }
        val header = JSONObject().apply {
            put("id", UUID.randomUUID().toString())
            put("type", type.wire)
            put("mime", type.mime)
            put("size", payload.size)
            put("ts", System.currentTimeMillis())
            put("origin", origin)
            put("hash", sha256Hex(payload))
        }
        val headerBytes = header.toString().toByteArray(Charsets.UTF_8)
        val out = ByteArray(headerBytes.size + 1 + payload.size)
        System.arraycopy(headerBytes, 0, out, 0, headerBytes.size)
        out[headerBytes.size] = LF
        System.arraycopy(payload, 0, out, headerBytes.size + 1, payload.size)
        return out.toByteString()
    }

    fun parse(bytes: ByteString): ClipFrame? {
        val arr = bytes.toByteArray()
        val nlIdx = arr.indexOfFirst { it == LF }
        if (nlIdx <= 0) return null
        val headerStr = String(arr, 0, nlIdx, Charsets.UTF_8)
        val payload = arr.copyOfRange(nlIdx + 1, arr.size)
        return try {
            val j = JSONObject(headerStr)
            val typeWire = j.getString("type")
            val type = when (typeWire) {
                "text" -> FrameType.TEXT
                "image" -> FrameType.IMAGE
                else -> return null
            }
            val declaredSize = j.getInt("size")
            if (declaredSize != payload.size) return null
            ClipFrame(
                id = j.getString("id"),
                type = type,
                mime = j.optString("mime", type.mime),
                size = declaredSize,
                ts = j.optLong("ts", 0L),
                origin = j.optString("origin", "mac"),
                hashHex = j.optString("hash", sha256Hex(payload)),
                payload = payload
            )
        } catch (_: Throwable) {
            null
        }
    }

    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) sb.append("%02x".format(b.toInt() and 0xFF))
        return sb.toString()
    }
}
