package com.nexvpn.nexvpn

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * In-process link between the Flutter MethodChannel/EventChannel handlers and
 * ProxyVpnService. Configs are passed in memory only and never logged.
 */
object TunnelBridge {
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var pendingStart: MethodChannel.Result? = null

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var running = false

    @Volatile
    var notification: ((String, String) -> Unit)? = null

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun expectStart(result: MethodChannel.Result) {
        val prev = pendingStart
        pendingStart = result
        if (prev != null) {
            mainHandler.post {
                try {
                    prev.error("tunnel_start_failed", "superseded by new start request", null)
                } catch (_: Throwable) {
                }
            }
        }
    }

    fun cancelPendingStart() {
        val pending = pendingStart
        pendingStart = null
        if (pending != null) {
            mainHandler.post {
                try {
                    pending.error("tunnel_start_failed", "start cancelled", null)
                } catch (_: Throwable) {
                }
            }
        }
    }

    fun onTunSelected(address: String) {
        emitEvent(
            hashMapOf(
                "event" to "status",
                "state" to "tun_selected",
                "tun_address" to address,
            ),
        )
    }

    fun onLifecycle(stage: String, detail: String = "") {
        emitEvent(
            hashMapOf(
                "event" to "lifecycle",
                "stage" to stage,
                "message" to detail,
            ),
        )
    }

    fun onNetworkChanged(reason: String) {
        emitEvent(
            hashMapOf(
                "event" to "network_changed",
                "message" to reason,
            ),
        )
    }

    fun onStarted() {
        running = true
        mainHandler.post {
            val pending = pendingStart
            pendingStart = null
            try {
                pending?.success(null)
            } catch (_: Throwable) {
            }
        }
        emitEvent(
            hashMapOf(
                "event" to "status",
                "state" to "running",
            ),
        )
    }

    fun onFailed(message: String, code: String = "tunnel_start_failed") {
        running = false
        mainHandler.post {
            val pending = pendingStart
            pendingStart = null
            try {
                pending?.error(code, message, null)
            } catch (_: Throwable) {
            }
        }
        emitEvent(
            hashMapOf(
                "event" to "error",
                "code" to code,
                "message" to message,
            ),
        )
    }

    fun onStopped(reason: String = "stopped") {
        val wasRunning = running
        running = false
        if (wasRunning || reason == "revoked" || reason == "manual") {
            emitEvent(
                hashMapOf(
                    "event" to "status",
                    "state" to "stopped",
                    "message" to reason,
                ),
            )
        }
    }

    fun traffic(down: Long, up: Long) {
        if (running) emitEvent(mapOf("event" to "traffic", "down" to down, "up" to up))
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            try {
                eventSink?.success(payload)
            } catch (_: Throwable) {
            }
        }
    }

    fun isRunning(): Boolean = running
}
