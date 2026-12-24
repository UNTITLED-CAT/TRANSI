package app.transi.awake

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class AwakePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var processor: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.transi/awake")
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
            "wake" -> result.success(wake((call.arguments as Number?)?.toLong()))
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

    private fun wake(time: Long?): Boolean {
        val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = PendingIntent.getBroadcast(
            context, 0, Intent(context, WakeReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        alarms.cancel(intent)
        if (time == null) return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarms.canScheduleExactAlarms()) return false
        alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, intent)
        return true
    }
}

/** Keeps the phone awake for a minute: in that time the service looks, and decides how to go on. */
class WakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = power(context).acquire(60_000)
}

private fun power(context: Context): PowerManager.WakeLock =
    (context.getSystemService(Context.POWER_SERVICE) as PowerManager)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "transi:follow")
