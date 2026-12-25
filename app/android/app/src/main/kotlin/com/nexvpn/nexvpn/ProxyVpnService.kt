package com.nexvpn.nexvpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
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
import io.nekohasekai.libbox.ShellSession
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState
import java.util.concurrent.Executors
import io.nekohasekai.libbox.Notification as LibboxNotification

/**
 * Android VpnService backed by sing-box's libbox v1.14.4 CommandServer.
 *
 * The sing-box config arrives in memory via an Intent extra and is handed
 * directly to [CommandServer.startOrReloadService]; it is never written to
 * disk or logged. The app excludes its own package from the tunnel so the
 * core's proxy sockets and the Dart probe never loop back into the TUN.
 */
class ProxyVpnService : VpnService(), PlatformInterface, CommandServerHandler {
    private var server: CommandServer? = null
    private val worker = Executors.newSingleThreadExecutor()
    private var tunFd: ParcelFileDescriptor? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == ACTION_STOP) {
            shutdown()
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
        startForeground(NOTIFICATION_ID, buildNotification())
        worker.execute {
            try {
                val commandServer = Libbox.newCommandServer(this, this)
                commandServer.start()
                commandServer.startOrReloadService(config, OverrideOptions())
                server = commandServer
                TunnelBridge.onStarted()
            } catch (t: Throwable) {
                TunnelBridge.onFailed(t.message ?: "core start failed")
                shutdown()
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() {
        shutdown()
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        shutdown()
        super.onDestroy()
    }

    @Synchronized
    private fun shutdown() {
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
        TunnelBridge.onStopped()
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
            .setMtu(options.getMTU())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Throwable) {
        }

        val inet4 = options.getInet4Address()
        var hasV4 = false
        while (inet4.hasNext()) {
            val prefix = inet4.next()
            builder.addAddress(prefix.address, prefix.prefix)
            hasV4 = true
        }
        val inet6 = options.getInet6Address()
        var hasV6 = false
        while (inet6.hasNext()) {
            val prefix = inet6.next()
            builder.addAddress(prefix.address, prefix.prefix)
            hasV6 = true
        }

        if (options.getAutoRoute()) {
            try {
                val dns = options.getDNSServerAddress()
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
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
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
        shutdown()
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
    }
}
