package com.nexvpn.nexvpn

import android.content.Intent
import android.os.Build
import android.Manifest
import android.content.pm.PackageManager
import android.net.VpnService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.mobile.Mobile
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private val probeHostsExecutor = Executors.newSingleThreadExecutor()
    private val updateInstaller = UpdateInstaller(this)
    private var pendingConfig: String? = null
    private var pendingStartResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        EventChannel(messenger, "com.nexvpn/tunnel_events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    TunnelBridge.setEventSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    TunnelBridge.setEventSink(null)
                }
            })

        MethodChannel(messenger, "com.nexvpn/update")
            .setMethodCallHandler { call, result ->
                if (call.method == "install") {
                    updateInstaller.install(
                        call.argument<String>("path"),
                        call.argument<String>("sha256"),
                        call.argument<String>("version"),
                        call.argument<Int>("build"),
                        result,
                    )
                } else {
                    result.notImplemented()
                }
            }

        MethodChannel(messenger, "com.nexvpn/tunnel")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> handleStart(call.argument<String>("config"), result)
                    "reload", "finishReload" -> {
                        val finish = call.method == "finishReload"
                        val id = call.argument<String>("id").orEmpty()
                        val accept = call.argument<Boolean>("accept") == true
                        val config = call.argument<String>("config").orEmpty()
                        executor.execute {
                            try {
                                val response = if (finish) Mobile.finishReloadJSON(id, accept)
                                    else Mobile.reloadTunnelJSON(config)
                                runOnUiThread { result.success(response) }
                            } catch (_: Throwable) {
                                runOnUiThread { result.error("reload_failed", "Reload failed", null) }
                            }
                        }
                    }
                    "notification" -> {
                        TunnelBridge.notification?.invoke(
                            call.argument<String>("status").orEmpty(),
                            call.argument<String>("location").orEmpty(),
                        )
                        result.success(null)
                    }
                    "stop" -> {
                        pendingStartResult?.error("cancelled", "Cancelled", null)
                        pendingStartResult = null
                        pendingConfig = null
                        TunnelBridge.cancelPendingStart()
                        startService(
                            Intent(this, ProxyVpnService::class.java)
                                .setAction(ProxyVpnService.ACTION_STOP),
                        )
                        result.success(null)
                    }
                    "probe" -> handleProbe(
                        call.argument<String>("targetHost") ?: "cp.cloudflare.com",
                        call.argument<Int>("timeoutMs") ?: 8000,
                        call.argument<Boolean>("detailed") ?: false,
                        result,
                    )
                    "probeHosts" -> handleProbeHosts(
                        call.argument<String>("request") ?: "{}",
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleStart(config: String?, result: MethodChannel.Result) {
        if (config.isNullOrEmpty()) {
            result.error("tunnel_start_failed", "missing config", null)
            return
        }
        val prepareIntent = VpnService.prepare(this)
        if (prepareIntent != null) {
            pendingStartResult?.error("tunnel_start_failed", "superseded by new start request", null)
            pendingConfig = config
            pendingStartResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(prepareIntent, REQUEST_VPN)
            return
        }
        launchService(config, result)
    }

    private fun launchService(config: String, result: MethodChannel.Result) {
        val prefs = getPreferences(MODE_PRIVATE)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            !prefs.getBoolean("asked_notifications", false)) {
            prefs.edit().putBoolean("asked_notifications", true).apply()
            pendingConfig = config
            pendingStartResult = result
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATION)
            return
        }
        TunnelBridge.expectStart(result)
        val intent = Intent(this, ProxyVpnService::class.java)
            .setAction(ProxyVpnService.ACTION_START)
            .putExtra(ProxyVpnService.EXTRA_CONFIG, config)
        startForegroundService(intent)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code != REQUEST_NOTIFICATION) return
        val config = pendingConfig
        val result = pendingStartResult
        pendingConfig = null
        pendingStartResult = null
        // VPN consent is independent of notification permission.
        if (config != null && result != null) launchService(config, result)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_VPN) return
        val result = pendingStartResult
        val config = pendingConfig
        pendingStartResult = null
        pendingConfig = null
        if (result == null || config == null) return
        if (resultCode == RESULT_OK) {
            launchService(config, result)
        } else {
            result.error("permission_required", "VPN permission was not granted", null)
        }
    }

    private fun handleProbe(
        targetHost: String,
        timeoutMs: Int,
        detailed: Boolean,
        result: MethodChannel.Result,
    ) {
        executor.execute {
            try {
                // A temporary core would falsely report success after Disconnect.
                val json = Mobile.probeActiveTunnelJSON(targetHost, timeoutMs, detailed)
                val obj = JSONObject(json)
                val map = hashMapOf<String, Any?>(
                    "ok" to obj.optBoolean("ok"),
                    "status" to obj.optString("status"),
                    "phase" to if (obj.has("phase")) obj.optString("phase") else null,
                    "port" to if (obj.has("port")) obj.optInt("port") else null,
                    "rtt_ms" to if (obj.has("rtt_ms")) obj.optLong("rtt_ms") else null,
                    "total_ms" to if (obj.has("total_ms")) obj.optLong("total_ms") else null,
                    "establish_ms" to if (obj.has("establish_ms")) obj.optLong("establish_ms") else null,
                    "dns_ms" to if (obj.has("dns_ms")) obj.optLong("dns_ms") else null,
                    "tcp_ms" to if (obj.has("tcp_ms")) obj.optLong("tcp_ms") else null,
                    "proxy_tls_ms" to if (obj.has("proxy_tls_ms")) obj.optLong("proxy_tls_ms") else null,
                    "proxy_auth_ms" to if (obj.has("proxy_auth_ms")) obj.optLong("proxy_auth_ms") else null,
                    "target_tls_ms" to if (obj.has("target_tls_ms")) obj.optLong("target_tls_ms") else null,
                    "http_ms" to if (obj.has("http_ms")) obj.optLong("http_ms") else null,
                    "warm_rtt_ms" to if (obj.has("warm_rtt_ms")) obj.optLong("warm_rtt_ms") else null,
                    "rtt_is_warm" to obj.optBoolean("rtt_is_warm"),
                    "http_status" to if (obj.has("http_status")) obj.optInt("http_status") else null,
                    "error" to if (obj.has("error")) obj.optString("error") else null,
                    "target" to if (obj.has("target")) obj.optString("target") else null,
                )
                runOnUiThread { result.success(map) }
            } catch (t: Throwable) {
                runOnUiThread {
                    result.error("probe_failed", t.message ?: "probe failed", null)
                }
            }
        }
    }

    private fun handleProbeHosts(requestJson: String, result: MethodChannel.Result) {
        probeHostsExecutor.execute {
            try {
                val json = Mobile.probeHostsJSON(requestJson)
                runOnUiThread { result.success(json) }
            } catch (t: Throwable) {
                runOnUiThread { result.success("[]") }
            }
        }
    }

    override fun onDestroy() {
        pendingStartResult = null
        pendingConfig = null
        TunnelBridge.setEventSink(null)
        TunnelBridge.cancelPendingStart()
        executor.shutdown()
        probeHostsExecutor.shutdown()
        updateInstaller.close()
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_NOTIFICATION = 4012
        private const val REQUEST_VPN = 4011
    }
}
