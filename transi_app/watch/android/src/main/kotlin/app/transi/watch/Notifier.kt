package app.transi.watch

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat

/** Shows what is told on a journey. The line of the service is one of them, under the number of the service. */
internal object Notifier {
    private fun manager(context: Context) =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    fun cancel(context: Context, id: Int) = manager(context).cancel(id)

    fun show(context: Context, about: Map<*, *>) {
        val id = about["id"] as Int
        val channel = about["channel"] as String
        val rings = about["rings"] == true
        val stays = about["stays"] == true
        val text = about["text"] as String
        manager(context).createNotificationChannel(
            NotificationChannel(
                channel,
                about["channelName"] as String,
                if (rings) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_LOW,
            ),
        )
        val app = context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(app.metaData.getInt("app.transi.notification_icon"))
            .setContentTitle(about["title"] as String)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(if (rings) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(stays)
            .setAutoCancel(!stays)
            .setOnlyAlertOnce(stays)
            .setShowWhen(false)
            .setContentIntent(opens(context))
        if (stays) builder.setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        // The phone counts down by itself, so the minutes are right between two looks.
        (about["until"] as Number?)?.let {
            builder.setWhen(it.toLong()).setShowWhen(true).setUsesChronometer(true).setChronometerCountDown(true)
        }
        for ((i, button) in (about["buttons"] as List<*>).withIndex()) {
            val (what, name) = button as List<*>
            builder.addAction(0, name as String, tells(context, id * 10 + i, what as String))
        }
        if (stays && Build.VERSION.SDK_INT >= 36) promote(builder, about)
        manager(context).notify(id, builder.build())
    }

    /** From Android 16 on it stands on top of the lock screen and as a chip in the status bar, with the way as a bar. */
    private fun promote(builder: NotificationCompat.Builder, about: Map<*, *>) {
        builder.setRequestPromotedOngoing(true)
        val parts = (about["parts"] as List<*>?).orEmpty().map { it as List<*> }
        if (parts.isEmpty()) return
        val style = NotificationCompat.ProgressStyle().setStyledByProgress(true)
        for ((length, colour) in parts) {
            style.addProgressSegment(
                NotificationCompat.ProgressStyle.Segment((length as Number).toInt())
                    .setColor((colour as Number).toInt()),
            )
        }
        builder.setStyle(style.setProgress((about["at"] as Number).toInt()))
    }

    private fun opens(context: Context): PendingIntent = PendingIntent.getActivity(
        context, 0, context.packageManager.getLaunchIntentForPackage(context.packageName)!!,
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /** The service of flutter_foreground_task listens for its own buttons, and takes these for them. */
    private fun tells(context: Context, code: Int, what: String): PendingIntent = PendingIntent.getBroadcast(
        context, code,
        Intent("onNotificationButtonPressed").setPackage(context.packageName).putExtra("intentData", what),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
