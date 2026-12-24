package app.transi.watch

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import com.pravera.flutter_foreground_task.service.ForegroundServiceManager
import org.json.JSONArray
import org.json.JSONObject

/** The one moment at which the phone has to be awake next. */
internal object Alarm {
    private const val TIME = "time"
    private const val START = "start"

    private fun prefs(context: Context) = context.getSharedPreferences("watch", Context.MODE_PRIVATE)

    /** How the service is started, as the Flutter side would do it. */
    fun remember(context: Context, start: String) = prefs(context).edit().putString(START, start).apply()

    /** Null: not any more. False: the phone does not promise to do it. */
    fun set(context: Context, time: Long?): Boolean {
        val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = PendingIntent.getBroadcast(
            context, 0, Intent(context, WakeReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        alarms.cancel(intent)
        prefs(context).edit().apply { if (time == null) remove(TIME) else putLong(TIME, time) }.apply()
        if (time == null) return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarms.canScheduleExactAlarms()) return false
        alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, time, intent)
        return true
    }

    /** After a restart: the time may have gone by meanwhile, then the alarm comes at once. */
    fun again(context: Context) {
        val time = prefs(context).getLong(TIME, 0)
        if (time > 0) set(context, time)
    }

    /** Starts the service, unless it runs. It finds out by itself what there is to do. */
    fun start(context: Context) {
        val how = prefs(context).getString(START, null) ?: return
        val manager = ForegroundServiceManager()
        if (manager.isRunningService()) return
        try {
            manager.start(context, map(JSONObject(how)))
        } catch (e: Exception) {
            // Some phones do not allow it: the app does it when it is opened.
            Log.e("transi", "The service was not started", e)
        }
    }

    private fun map(o: JSONObject): Map<String, Any?> = o.keys().asSequence().associateWith { value(o.get(it)) }

    private fun value(v: Any?): Any? = when (v) {
        JSONObject.NULL -> null
        is JSONObject -> map(v)
        is JSONArray -> List(v.length()) { value(v.get(it)) }
        else -> v
    }
}

/** Keeps the phone awake for a minute: in that time the service looks, and decides how to go on. */
class WakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != null) return Alarm.again(context)
        power(context).acquire(60_000)
        Alarm.start(context)
    }
}
