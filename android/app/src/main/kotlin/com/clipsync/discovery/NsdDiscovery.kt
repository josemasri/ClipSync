package com.clipsync.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume

class NsdDiscovery(context: Context) {

    private val nsd = context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager

    // why: pairing QR may give a hostname like Jose-MBP.local; on Android we resolve mDNS
    // via NsdManager since plain DNS won't see .local
    suspend fun resolveHost(host: String, timeoutMs: Long = 4000L): InetAddress? {
        val plain = host.removeSuffix(".local").removeSuffix(".")
        val resolved = withTimeoutOrNull(timeoutMs) {
            suspendCancellableCoroutine<InetAddress?> { cont ->
                val done = AtomicBoolean(false)
                lateinit var discovery: NsdManager.DiscoveryListener
                discovery = object : NsdManager.DiscoveryListener {
                    override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                        if (done.compareAndSet(false, true) && cont.isActive) cont.resume(null)
                    }
                    override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
                    override fun onDiscoveryStarted(serviceType: String) {}
                    override fun onDiscoveryStopped(serviceType: String) {}
                    override fun onServiceFound(info: NsdServiceInfo) {
                        val name = info.serviceName.orEmpty()
                        if (!name.contains(plain, ignoreCase = true)) return
                        nsd.resolveService(info, object : NsdManager.ResolveListener {
                            override fun onResolveFailed(s: NsdServiceInfo, e: Int) {
                                if (done.compareAndSet(false, true) && cont.isActive) cont.resume(null)
                            }
                            override fun onServiceResolved(s: NsdServiceInfo) {
                                val addr: InetAddress? = s.host
                                runCatching { nsd.stopServiceDiscovery(discovery) }
                                if (done.compareAndSet(false, true) && cont.isActive) cont.resume(addr)
                            }
                        })
                    }
                    override fun onServiceLost(info: NsdServiceInfo) {}
                }
                runCatching {
                    nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discovery)
                }.onFailure {
                    if (done.compareAndSet(false, true) && cont.isActive) cont.resume(null)
                }
                cont.invokeOnCancellation {
                    runCatching { nsd.stopServiceDiscovery(discovery) }
                }
            }
        }
        return resolved ?: tryDirect(host)
    }

    private fun tryDirect(host: String): InetAddress? = try {
        // why: if mDNS discovery times out, the QR may have advertised a raw IP — try that
        InetAddress.getAllByName(host).firstOrNull { it is Inet4Address }
            ?: InetAddress.getByName(host)
    } catch (_: Throwable) {
        null
    }

    companion object {
        private const val SERVICE_TYPE = "_clipsync._tcp."
    }
}
