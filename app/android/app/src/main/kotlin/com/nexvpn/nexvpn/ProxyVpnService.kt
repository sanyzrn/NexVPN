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
import android.os.ParcelFileDescriptor
import io.nekohasekai.libbox.BridgeOptions
import io.nekohasekai.libbox.BridgeSession
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.ConnectionOwner
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.LocalDNSTransport
import io.nekohasekai.libbox.NeighborUpdateListener
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.PlatformUser
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.io.File
import java.net.NetworkInterface
import java.util.UUID
import java.util.concurrent.Executors
import io.nekohasekai.libbox.Notification as LibboxNotification

/**
 * Android VpnService backed by sing-box's libbox v1.14.4 CommandServer.
 *
 * The sing-box config arrives in memory via an Intent extra and is passed
 * directly to [CommandServer.startOrReloadService]. Because libbox writes a
 * transient `configuration.json` snapshot inside its base directory, this
 * service immediately deletes that file after starting and on shutdown so
 * proxy credentials do not remain on disk. The app excludes its own package
 * from the tunnel so proxy sockets and the probe never loop back into TUN.
 */
class ProxyVpnService : VpnService(), PlatformInterface, CommandServerHandler {
    private var server: CommandServer? = null
    private val worker = Executors.newSingleThreadExecutor()
    private var tunFd: ParcelFileDescriptor? = null
    private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null

    @Volatile
    private var stopping = false

    private fun baseDir(): File = File(noBackupFilesDir, "libbox")
    private fun tempDir(): File = File(cacheDir, "libbox")

    private fun ensureLibboxSetup() {
        val base = baseDir()
        val temp = tempDir()
        base.mkdirs()
        temp.mkdirs()
        synchronized(setupLock) {
            if (libboxInitialized) return
            val opts = SetupOptions().apply {
                basePath = base.absolutePath
                workingPath = base.absolutePath
                tempPath = temp.absolutePath
                fixAndroidStack = true
                commandServerSecret = UUID.randomUUID().toString()
                crashReportSource = "NexVPN"
                debug = false
            }
            Libbox.setup(opts)
            libboxInitialized = true
        }
    }

    private fun scrubConfigSnapshot() {
        try {
            val base = baseDir()
            val snapshot = File(base, "configuration.json")
            if (snapshot.exists()) snapshot.delete()
            val crashDir = File(base, "crash_reports")
            if (crashDir.exists()) crashDir.deleteRecursively()
        } catch (_: Throwable) {
        }
    }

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
                ensureLibboxSetup()
                val current = server
                if (current != null) {
                    current.startOrReloadService(config, OverrideOptions())
                    scrubConfigSnapshot()
                    if (!stopping) {
                        TunnelBridge.onStarted()
                    }
                    return@execute
                }
                val commandServer = Libbox.newCommandServer(this, this)
                commandServer.start()
                commandServer.startOrReloadService(config, OverrideOptions())
                scrubConfigSnapshot()
                if (stopping) {
                    try {
                        commandServer.closeService()
                    } catch (_: Throwable) {
                    }
                    try {
                        commandServer.close()
                    } catch (_: Throwable) {
                    }
                    return@execute
                }
                server = commandServer
                TunnelBridge.onStarted()
            } catch (t: Throwable) {
                scrubConfigSnapshot()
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
        val current = server
        server = null
        try {
            current?.closeService()
        } catch (_: Throwable) {
        }
        try {
            current?.close()
        } catch (_: Throwable) {
        }
        try {
            tunFd?.close()
        } catch (_: Throwable) {
        }
        tunFd = null
        unregisterDefaultNetworkCallback()
        scrubConfigSnapshot()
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

    // --- PlatformInterface (libbox v1.14.4) ---

    override fun localDNSTransport(): LocalDNSTransport? = null

    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true

    override fun autoDetectInterfaceControl(fd: Int) {
        protect(fd)
    }

    override fun openTun(options: TunOptions): Int {
        if (prepare(this) != null) throw IllegalStateException("missing vpn permission")
        val builder = Builder()
            .setSession("NexVPN")
            .setMtu(options.mtu)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Throwable) {
        }

        val inet4 = options.inet4Address
        var hasV4 = false
        var selectedAddr: String? = null
        while (inet4.hasNext()) {
            val prefix = inet4.next()
            val addr = prefix.address()
            val bits = prefix.prefix()
            builder.addAddress(addr, bits)
            if (selectedAddr == null) selectedAddr = "$addr/$bits"
            hasV4 = true
        }
        val inet6 = options.inet6Address
        var hasV6 = false
        while (inet6.hasNext()) {
            val prefix = inet6.next()
            builder.addAddress(prefix.address(), prefix.prefix())
            hasV6 = true
        }

        if (options.autoRoute) {
            try {
                val dns = options.dnsServerAddress
                while (dns.hasNext()) builder.addDnsServer(dns.next())
            } catch (_: Throwable) {
            }
            if (hasV4) builder.addRoute("0.0.0.0", 0)
            if (hasV6) builder.addRoute("::", 0)
        }

        val pfd = builder.establish()
            ?: throw IllegalStateException("VpnService.Builder.establish returned null")
        tunFd?.close()
        tunFd = pfd
        if (selectedAddr != null) {
            TunnelBridge.onTunSelected(selectedAddr)
        }
        return pfd.detachFd()
    }

    override fun findConnectionOwner(
        ipProtocol: Int,
        sourceAddress: String,
        sourcePort: Int,
        destinationAddress: String,
        destinationPort: Int,
    ): ConnectionOwner? = null

    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
        if (listener == null) return
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        unregisterDefaultNetworkCallback()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                notifyInterface(cm, network, listener)
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                notifyInterface(cm, network, listener)
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                notifyInterface(cm, network, listener)
            }

            override fun onLost(network: Network) {
                listener.updateDefaultInterface("", -1, false, false)
            }
        }
        defaultNetworkCallback = cb
        try {
            cm.registerDefaultNetworkCallback(cb)
        } catch (_: Throwable) {
            defaultNetworkCallback = null
        }
    }

    private fun notifyInterface(
        cm: ConnectivityManager,
        network: Network,
        listener: InterfaceUpdateListener,
    ) {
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
            listener.updateDefaultInterface(name, index, isMetered, false)
        } catch (_: Throwable) {
        }
    }

    private fun unregisterDefaultNetworkCallback() {
        val cb = defaultNetworkCallback ?: return
        defaultNetworkCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {
        }
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
        unregisterDefaultNetworkCallback()
    }

    override fun getInterfaces(): NetworkInterfaceIterator? = null

    override fun underNetworkExtension(): Boolean = false

    override fun includeAllNetworks(): Boolean = false

    override fun readWIFIState(): WIFIState? = null

    override fun clearDNSCache() {
    }

    override fun sendNotification(notification: LibboxNotification?) {
    }

    override fun cancelNotification(identifier: String?, typeID: Int) {
    }

    override fun startNeighborMonitor(listener: NeighborUpdateListener?) {
    }

    override fun closeNeighborMonitor(listener: NeighborUpdateListener?) {
    }

    override fun registerMyInterface(name: String?) {
    }

    override fun usePlatformShell(): Boolean = false

    override fun checkPlatformShell() {
    }

    override fun openShellSession(
        user: PlatformUser?,
        command: String?,
        environ: StringIterator?,
        term: String?,
        rows: Int,
        cols: Int,
    ): ShellSession? = null

    override fun lookupUser(username: String?): PlatformUser? = null

    override fun lookupSFTPServer(): String = ""

    override fun readSystemSSHHostKey(): String = ""

    override fun tailscaleHostname(): String = ""

    override fun usePlatformBridge(): Boolean = false

    override fun createBridge(options: BridgeOptions?): BridgeSession? = null

    // --- CommandServerHandler ---

    override fun serviceStop() {
        stopping = true
        shutdown("service_stop")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun serviceReload() {
    }

    override fun getSystemProxyStatus(): SystemProxyStatus? = null

    override fun setSystemProxyEnabled(enabled: Boolean) {
    }

    override fun triggerNativeCrash() {
    }

    override fun writeDebugMessage(message: String?) {
    }

    override fun connectSSHAgent(): Int {
        throw UnsupportedOperationException("not supported")
    }

    companion object {
        const val ACTION_START = "com.nexvpn.nexvpn.action.START"
        const val ACTION_STOP = "com.nexvpn.nexvpn.action.STOP"
        const val EXTRA_CONFIG = "config"
        private const val CHANNEL_ID = "nexvpn_tunnel"
        private const val NOTIFICATION_ID = 4201
        private val setupLock = Any()

        @Volatile
        private var libboxInitialized = false
    }
}
