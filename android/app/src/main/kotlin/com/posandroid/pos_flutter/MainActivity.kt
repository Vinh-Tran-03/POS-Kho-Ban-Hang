package com.posandroid.pos_flutter

import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private val beepChannel = "com.posandroid.pos_flutter/beep"
    private val networkEventChannel = "com.posandroid.pos_flutter/network"
    private var toneGenerator: ToneGenerator? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        acquireMulticastLock()

        // Beep tone channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, beepChannel)
            .setMethodCallHandler { call, result ->
                if (call.method == "beep") {
                    try {
                        if (toneGenerator == null) {
                            toneGenerator = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 95)
                        }
                        toneGenerator?.startTone(ToneGenerator.TONE_PROP_BEEP, 120)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                } else {
                    result.notImplemented()
                }
            }

        // Universal WiFi / 4G network change listener so Firebase sockets auto-recycle on ANY WiFi switch!
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, networkEventChannel)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    try {
                        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                        connectivityManager = cm
                        val cb = object : ConnectivityManager.NetworkCallback() {
                            override fun onAvailable(network: Network) {
                                mainHandler.post { events?.success("available") }
                            }

                            override fun onCapabilitiesChanged(
                                network: Network,
                                networkCapabilities: NetworkCapabilities
                            ) {
                                val hasInternet = networkCapabilities.hasCapability(
                                    NetworkCapabilities.NET_CAPABILITY_INTERNET
                                )
                                if (hasInternet) {
                                    mainHandler.post { events?.success("changed") }
                                }
                            }
                        }
                        networkCallback = cb
                        cm.registerDefaultNetworkCallback(cb)
                    } catch (_: Exception) {}
                }

                override fun onCancel(arguments: Any?) {
                    unregisterNetworkCallback()
                }
            })
    }

    private fun acquireMulticastLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null && multicastLock == null) {
                multicastLock = wm.createMulticastLock("pos_lan_config_lock").apply {
                    setReferenceCounted(true)
                    acquire()
                }
            }
        } catch (_: Exception) {}
    }

    private fun releaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        } catch (_: Exception) {}
        multicastLock = null
    }

    private fun unregisterNetworkCallback() {
        try {
            networkCallback?.let { connectivityManager?.unregisterNetworkCallback(it) }
        } catch (_: Exception) {}
        networkCallback = null
    }

    override fun onDestroy() {
        releaseMulticastLock()
        unregisterNetworkCallback()
        toneGenerator?.release()
        toneGenerator = null
        super.onDestroy()
    }
}
