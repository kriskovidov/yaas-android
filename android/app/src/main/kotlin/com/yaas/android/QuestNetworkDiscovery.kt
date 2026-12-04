package com.yaas.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.util.Collections
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

data class DiscoveredAdbTarget(
    val host: String,
    val port: Int,
    val name: String,
    val source: String,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "host" to host,
        "port" to port,
        "name" to name,
        "source" to source,
        "address" to "$host:$port",
    )
}

object QuestNetworkDiscovery {

    private fun getLocalSubnets(): List<Pair<String, String>> {
        val subnets = mutableListOf<Pair<String, String>>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
            for (intf in Collections.list(interfaces)) {
                if (!intf.isUp || intf.isLoopback) continue
                val name = intf.name.lowercase()
                if (name.startsWith("tun") || name.startsWith("rmnet") || name.startsWith("ccmni")) continue

                for (addr in Collections.list(intf.inetAddresses)) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        val parts = ip.split(".")
                        if (parts.size == 4) {
                            val prefix = "${parts[0]}.${parts[1]}.${parts[2]}"
                            subnets.add(Pair(prefix, ip))
                        }
                    }
                }
            }
        } catch (_: Throwable) {}
        return subnets.distinctBy { it.first }
    }

    private fun testPort(host: String, port: Int, timeoutMs: Int = 180): Boolean {
        return try {
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), timeoutMs)
                true
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun cleanServiceLabel(host: String, port: Int): String {
        return "$host:$port"
    }

    fun discover(context: Context, timeoutMs: Long = 2600, onResult: (List<Map<String, Any>>) -> Unit) {
        val found = Collections.synchronizedMap(LinkedHashMap<String, DiscoveredAdbTarget>())

        val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        val multicastLock = try {
            wifiManager?.createMulticastLock("yaas_mdns_lock")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Throwable) {
            null
        }

        // 1. Scan local Wi-Fi and Hotspot /24 subnets on port 5555 in background
        val subnetThread = thread(isDaemon = true) {
            val subnets = getLocalSubnets()
            if (subnets.isEmpty()) return@thread

            val pool = Executors.newFixedThreadPool(48)
            for ((prefix, selfIp) in subnets) {
                for (lastOctet in 1..254) {
                    val candidate = "$prefix.$lastOctet"
                    if (candidate == selfIp) continue
                    pool.submit {
                        if (testPort(candidate, 5555, 180)) {
                            val key = "connect:$candidate:5555"
                            val isHotspot = prefix.startsWith("192.168.43") || prefix.startsWith("192.168.137")
                            found.putIfAbsent(
                                key,
                                DiscoveredAdbTarget(
                                    host = candidate,
                                    port = 5555,
                                    name = "$candidate:5555",
                                    source = if (isHotspot) "hotspot" else "subnet",
                                ),
                            )
                        }
                    }
                }
            }
            pool.shutdown()
            try {
                pool.awaitTermination(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (_: Throwable) {}
        }

        // 2. NSD (mDNS) discovery for connect and pairing services
        val nsdManager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
        val listeners = mutableListOf<NsdManager.DiscoveryListener>()

        if (nsdManager != null) {
            val serviceTypes = listOf(
                Pair("_adb-tls-connect._tcp", "mdns"),
                Pair("_adb._tcp", "mdns"),
                Pair("_adb-tls-pairing._tcp", "pairing"),
            )
            for ((svcType, sourceTag) in serviceTypes) {
                val listener = object : NsdManager.DiscoveryListener {
                    override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {}
                    override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) {}
                    override fun onDiscoveryStarted(serviceType: String?) {}
                    override fun onDiscoveryStopped(serviceType: String?) {}
                    override fun onServiceLost(serviceInfo: NsdServiceInfo?) {}
                    override fun onServiceFound(serviceInfo: NsdServiceInfo?) {
                        if (serviceInfo == null) return
                        try {
                            @Suppress("DEPRECATION")
                            nsdManager.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                                override fun onResolveFailed(info: NsdServiceInfo?, errorCode: Int) {}
                                override fun onServiceResolved(info: NsdServiceInfo?) {
                                    @Suppress("DEPRECATION")
                                    val hostAddr = info?.host?.hostAddress
                                    val port = info?.port ?: 0
                                    if (!hostAddr.isNullOrBlank() && port > 0 && !hostAddr.contains(":")) {
                                        val key = "$sourceTag:$hostAddr:$port"
                                        found[key] = DiscoveredAdbTarget(
                                            host = hostAddr,
                                            port = port,
                                            name = cleanServiceLabel(hostAddr, port),
                                            source = sourceTag,
                                        )
                                    }
                                }
                            })
                        } catch (_: Throwable) {}
                    }
                }
                try {
                    nsdManager.discoverServices(svcType, NsdManager.PROTOCOL_DNS_SD, listener)
                    listeners.add(listener)
                } catch (_: Throwable) {}
            }
        }

        Handler(Looper.getMainLooper()).postDelayed({
            for (listener in listeners) {
                try {
                    nsdManager?.stopServiceDiscovery(listener)
                } catch (_: Throwable) {}
            }
            try {
                if (multicastLock?.isHeld == true) {
                    multicastLock.release()
                }
            } catch (_: Throwable) {}
            thread(isDaemon = true) {
                try {
                    subnetThread.join(600)
                } catch (_: Throwable) {}
                val resultList = synchronized(found) {
                    found.values.map { it.toMap() }
                }
                Handler(Looper.getMainLooper()).post {
                    onResult(resultList)
                }
            }
        }, timeoutMs)
    }
}
