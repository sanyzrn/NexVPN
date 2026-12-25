package com.nexvpn.nexvpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Build
import io.nekohasekai.mobile.Mobile
import io.nekohasekai.mobile.PlatformBridge
import org.json.JSONArray
import org.json.JSONObject
import java.net.NetworkInterface
import java.util.concurrent.Executors

/**
 * Android VpnService backed by NexVPN's in-memory sing-box core (`core/mobile`).
 *
 * Unlike `experimental/libbox`'s CommandServer, this bridge passes the
 * sing-box configuration JSON strictly in memory and never writes a
 * `configuration.json` snapshot or proxy credentials to disk. The app excludes
 * its own package from the tunnel so outbound proxy sockets and probes never
 * loop back into the TUN interface.
 */
class ProxyVpnService : VpnService(), PlatformBridge {
    private val worker = Executors.newSingleThreadExecutor()
    private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null

    @Volatile
    private var stopping = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            stopping = true
            shutdown("command")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        if (intent.action != ACTION_START) return START_NOT_STICKY
        val config = intent.getStringExtra(EXTRA_CONFIG)
        if (config.isNullOrEmpty()) {
            TunnelBridge.onFailed("missing config")
            stopSelf()
            return START_NOT_STICKY
        }
        stopping = false
        startForeground(NOTIFICATION_ID, buildNotification())
        worker.execute {
            try {
                if (stopping) return@execute
                Mobile.startTunnel(config, this)
                if (stopping) {
                    Mobile.stopTunnel()
                    return@execute
                }
                TunnelBridge.onStarted()
            } catch (t: Throwable) {
                if (!stopping) {
                    TunnelBridge.onFailed(t.message ?: "core start failed")
                }
                shutdown("error")
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        stopping = true
        shutdown("revoked")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        stopping = true
        shutdown("destroyed")
        worker.shutdownNow()
        super.onDestroy()
    }

    @Synchronized
    private fun shutdown(reason: String) {
        try {
            Mobile.stopTunnel()
        } catch (_: Throwable) {
        }
        unregisterDefaultNetworkCallback()
        TunnelBridge.onStopped(reason)
    }

    private fun buildNotification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "NexVPN tunnel",
                NotificationManager.IMPORTANCE_LOW,
            )
            manager.createNotificationChannel(channel)
        }
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("NexVPN")
            .setContentText("Tunnel is active")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .build()
    }

    // --- io.nekohasekai.mobile.PlatformBridge ---

    override fun protectFD(fd: Int) {
        if (!protect(fd)) {
            throw IllegalStateException("VpnService.protect($fd) returned false")
        }
    }

    override fun openTun(optionsJSON: String?): Int {
        if (prepare(this) != null) throw IllegalStateException("missing vpn permission")
        val opts = JSONObject(optionsJSON ?: "{}")
        val mtu = opts.optInt("mtu", 1400).let { if (it > 0) it else 1400 }
        val builder = Builder()
            .setSession("NexVPN")
            .setMtu(mtu)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Throwable) {
        }

        val inet4 = opts.optJSONArray("inet4_address")
        var hasV4 = false
        var selectedAddr: String? = null
        if (inet4 != null) {
            for (i in 0 until inet4.length()) {
                val cidr = inet4.optString(i)
                val slash = cidr.indexOf('/')
                if (slash > 0) {
                    val addr = cidr.substring(0, slash)
                    val bits = cidr.substring(slash + 1).toIntOrNull() ?: continue
                    builder.addAddress(addr, bits)
                    if (selectedAddr == null) selectedAddr = cidr
                    hasV4 = true
                }
            }
        }

        val inet6 = opts.optJSONArray("inet6_address")
        var hasV6 = false
        if (inet6 != null) {
            for (i in 0 until inet6.length()) {
                val cidr = inet6.optString(i)
                val slash = cidr.indexOf('/')
                if (slash > 0) {
                    val addr = cidr.substring(0, slash)
                    val bits = cidr.substring(slash + 1).toIntOrNull() ?: continue
                    builder.addAddress(addr, bits)
                    hasV6 = true
                }
            }
        }

        if (opts.optBoolean("auto_route", true)) {
            val dns = opts.optJSONArray("dns_servers")
            if (dns != null) {
                for (i in 0 until dns.length()) {
                    val server = dns.optString(i)
                    if (server.isNotEmpty()) {
                        try {
                            builder.addDnsServer(server)
                        } catch (_: Throwable) {
                        }
                    }
                }
            }
            if (hasV4) builder.addRoute("0.0.0.0", 0)
            if (hasV6) builder.addRoute("::", 0)
        }

        val pfd = builder.establish()
            ?: throw IllegalStateException("VpnService.Builder.establish returned null")
        if (selectedAddr != null) {
            TunnelBridge.onTunSelected(selectedAddr)
        }
        // Transfer ownership to Go; Go dups and closes the detached fd.
        return pfd.detachFd()
    }

    override fun startNetworkMonitor() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        unregisterDefaultNetworkCallback()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                notifyDefaultInterface(cm, network)
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                notifyDefaultInterface(cm, network)
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                notifyDefaultInterface(cm, network)
            }

            override fun onLost(network: Network) {
                Mobile.updateDefaultInterface("", -1, false, false)
            }
        }
        defaultNetworkCallback = cb
        cm.registerDefaultNetworkCallback(cb)
        val active = cm.activeNetwork
        if (active != null) {
            notifyDefaultInterface(cm, active)
        }
    }

    private fun notifyDefaultInterface(cm: ConnectivityManager, network: Network) {
        try {
            val lp = cm.getLinkProperties(network) ?: return
            val name = lp.interfaceName ?: return
            val caps = cm.getNetworkCapabilities(network)
            val isMetered = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false
            val index = try {
                NetworkInterface.getByName(name)?.index ?: -1
            } catch (_: Throwable) {
                -1
            }
            Mobile.updateDefaultInterface(name, index, isMetered, false)
        } catch (_: Throwable) {
        }
    }

    override fun stopNetworkMonitor() {
        unregisterDefaultNetworkCallback()
    }

    private fun unregisterDefaultNetworkCallback() {
        val cb = defaultNetworkCallback ?: return
        defaultNetworkCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {
        }
    }

    override fun getInterfacesJSON(): String {
        val cm = getSystemService(ConnectivityManager::class.java)
        val linkByName = HashMap<String, Pair<LinkProperties, NetworkCapabilities?>>()
        if (cm != null) {
            try {
                for (network in cm.allNetworks) {
                    val lp = cm.getLinkProperties(network) ?: continue
                    val name = lp.interfaceName ?: continue
                    linkByName[name] = lp to cm.getNetworkCapabilities(network)
                }
            } catch (_: Throwable) {
            }
        }

        val arr = JSONArray()
        val ifaces = try {
            NetworkInterface.getNetworkInterfaces()
        } catch (_: Throwable) {
            null
        } ?: return "[]"

        while (ifaces.hasMoreElements()) {
            val iface = ifaces.nextElement()
            val name = iface.name ?: continue
            val obj = JSONObject()
            obj.put("index", iface.index)
            obj.put("mtu", try { iface.mtu } catch (_: Throwable) { 0 })
            obj.put("name", name)

            val addrs = JSONArray()
            for (ia in iface.interfaceAddresses) {
                val hostAddr = ia.address?.hostAddress ?: continue
                val clean = hostAddr.substringBefore('%')
                addrs.put("$clean/${ia.networkPrefixLength}")
            }
            obj.put("addresses", addrs)

            var flags = 0
            try {
                if (iface.isUp) {
                    flags = flags or IFF_UP or IFF_RUNNING
                }
                if (iface.isLoopback) {
                    flags = flags or IFF_LOOPBACK
                } else if (iface.isPointToPoint) {
                    flags = flags or IFF_POINTOPOINT
                } else {
                    flags = flags or IFF_BROADCAST
                }
                if (iface.supportsMulticast()) {
                    flags = flags or IFF_MULTICAST
                }
            } catch (_: Throwable) {
            }
            obj.put("flags", flags)

            val meta = linkByName[name]
            val dnsArr = JSONArray()
            val gwArr = JSONArray()
            var type = INTERFACE_TYPE_OTHER
            var metered = false
            if (meta != null) {
                val (lp, caps) = meta
                for (dns in lp.dnsServers) {
                    dns.hostAddress?.let { dnsArr.put(it.substringBefore('%')) }
                }
                for (route in lp.routes) {
                    if (route.isDefaultRoute) {
                        route.gateway?.hostAddress?.let { gwArr.put(it.substringBefore('%')) }
                    }
                }
                if (caps != null) {
                    type = when {
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> INTERFACE_TYPE_WIFI
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> INTERFACE_TYPE_CELLULAR
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> INTERFACE_TYPE_ETHERNET
                        else -> INTERFACE_TYPE_OTHER
                    }
                    metered = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
                }
            }
            obj.put("type", type)
            obj.put("dns_servers", dnsArr)
            obj.put("gateways", gwArr)
            obj.put("metered", metered)
            arr.put(obj)
        }
        return arr.toString()
    }

    override fun clearDNSCache() {
        // Nothing to clear on Android side (in-memory FakeIP only).
    }

    companion object {
        const val ACTION_START = "com.nexvpn.nexvpn.action.START"
        const val ACTION_STOP = "com.nexvpn.nexvpn.action.STOP"
        const val EXTRA_CONFIG = "config"
        private const val CHANNEL_ID = "nexvpn_tunnel"
        private const val NOTIFICATION_ID = 4201

        private const val IFF_UP = 1
        private const val IFF_BROADCAST = 2
        private const val IFF_LOOPBACK = 8
        private const val IFF_POINTOPOINT = 16
        private const val IFF_RUNNING = 64
        private const val IFF_MULTICAST = 4096

        private const val INTERFACE_TYPE_WIFI = 0
        private const val INTERFACE_TYPE_CELLULAR = 1
        private const val INTERFACE_TYPE_ETHERNET = 2
        private const val INTERFACE_TYPE_OTHER = 3
    }
}
