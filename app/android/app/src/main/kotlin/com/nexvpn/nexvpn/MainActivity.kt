package com.nexvpn.nexvpn

import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import com.nexvpn.mobile.Mobile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val executor = Executors.newSingleThreadExecutor()
    private var pendingConfig: String? = null
    private var pendingStartResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.nexvpn/tunnel")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> handleStart(call.argument<String>("config"), result)
                    "stop" -> {
                        startService(
                            Intent(this, ProxyVpnService::class.java)
                                .setAction(ProxyVpnService.ACTION_STOP),
                        )
                        result.success(null)
                    }
                    "probe" -> handleProbe(
                        call.argument<String>("probeConfig") ?: "",
                        call.argument<String>("targetHost") ?: "cp.cloudflare.com",
                        call.argument<Int>("timeoutMs") ?: 8000,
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
            pendingConfig = config
            pendingStartResult = result
            @Suppress("DEPRECATION")
            startActivityForResult(prepareIntent, REQUEST_VPN)
            return
        }
        launchService(config, result)
    }

    private fun launchService(config: String, result: MethodChannel.Result) {
        TunnelBridge.expectStart(result)
        val intent = Intent(this, ProxyVpnService::class.java)
            .setAction(ProxyVpnService.ACTION_START)
            .putExtra(ProxyVpnService.EXTRA_CONFIG, config)
        startForegroundService(intent)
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
        probeConfig: String,
        targetHost: String,
        timeoutMs: Int,
        result: MethodChannel.Result,
    ) {
        executor.execute {
            try {
                val json = Mobile.probeProxyJSON(probeConfig, targetHost, timeoutMs)
                val obj = JSONObject(json)
                val map = hashMapOf<String, Any?>(
                    "ok" to obj.optBoolean("ok"),
                    "status" to obj.optString("status"),
                    "rtt_ms" to obj.optLong("rtt_ms"),
                    "http_status" to obj.optInt("http_status"),
                    "error" to obj.optString("error"),
                    "target" to obj.optString("target"),
                )
                runOnUiThread { result.success(map) }
            } catch (t: Throwable) {
                runOnUiThread {
                    result.error("probe_failed", t.message ?: "probe failed", null)
                }
            }
        }
    }

    override fun onDestroy() {
        executor.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_VPN = 4011
    }
}
