package com.clipsync.crypto

import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

object PSKAuth {
    fun hmacSha256(psk: ByteArray, message: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(psk, "HmacSHA256"))
        return mac.doFinal(message)
    }
}
