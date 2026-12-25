package com.nexvpn.nexvpn

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/**
 * In-process link between the Flutter MethodChannel handlers and
 * ProxyVpnService. Configs are passed in memory only and never logged.
 */
object TunnelBridge {
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var pendingStart: MethodChannel.Result? = null

    @Volatile
    private var running = false

    fun expectStart(result: MethodChannel.Result) {
        pendingStart = result
    }

    fun onStarted() {
        running = true
        mainHandler.post {
            pendingStart?.success(null)
            pendingStart = null
        }
    }

    fun onFailed(message: String) {
        running = false
        mainHandler.post {
            pendingStart?.error("tunnel_start_failed", message, null)
            pendingStart = null
        }
    }

    fun onStopped() {
        running = false
    }

    fun isRunning(): Boolean = running
}
