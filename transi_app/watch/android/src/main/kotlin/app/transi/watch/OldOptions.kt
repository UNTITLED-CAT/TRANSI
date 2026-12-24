package app.transi.watch

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import com.pravera.flutter_foreground_task.PreferencesKey

/**
 * After an update of the app the service starts with the options that the version before has left. Up to
 * 0.13 they kept the processor on from beginning to end, now [WatchPlugin] does that when it is needed.
 * No data are provided: Android creates a provider before it calls any receiver.
 */
class OldOptions : ContentProvider() {
    override fun onCreate(): Boolean {
        val prefs = context!!.getSharedPreferences(PreferencesKey.FOREGROUND_TASK_OPTIONS_PREFS, Context.MODE_PRIVATE)
        val locks = listOf(PreferencesKey.ALLOW_WAKE_LOCK, PreferencesKey.ALLOW_WIFI_LOCK)
        if (locks.any { prefs.getBoolean(it, false) }) {
            prefs.edit().apply { for (lock in locks) putBoolean(lock, false) }.commit()
        }
        return true
    }

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, args: Array<String>?, order: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<String>?) = 0
}
