package app.transi.watch

import android.content.Context
import android.net.wifi.WifiManager
import android.os.PowerManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class WatchPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var processor: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.transi/watch")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        hold(false)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hold" -> {
                hold(call.arguments == true)
                result.success(null)
            }
            "wake" -> result.success(Alarm.set(context, (call.arguments as Number?)?.toLong()))
            "start" -> {
                Alarm.remember(context, call.arguments as String)
                result.success(null)
            }
            "show" -> {
                Notifier.show(context, call.arguments as Map<*, *>)
                result.success(null)
            }
            "cancel" -> {
                Notifier.cancel(context, call.arguments as Int)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("WakelockTimeout", "DEPRECATION")
    private fun hold(on: Boolean) {
        if (!on) {
            processor?.release()
            wifi?.release()
            processor = null
            wifi = null
        } else if (processor == null) {
            processor = power(context).apply { acquire() }
            wifi = (context.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "transi:follow")
                .apply { acquire() }
        }
    }
}

internal fun power(context: Context): PowerManager.WakeLock =
    (context.getSystemService(Context.POWER_SERVICE) as PowerManager)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "transi:follow")
