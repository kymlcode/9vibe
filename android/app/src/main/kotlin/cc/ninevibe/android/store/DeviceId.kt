package cc.ninevibe.android.store

import android.content.Context
import java.util.UUID

/** This install's id. The host remembers its approval by it, so it never changes while the app is installed. */
object DeviceId {
    fun get(context: Context): String {
        val prefs = context.getSharedPreferences("device", Context.MODE_PRIVATE)
        prefs.getString("deviceId", null)?.let { return it }
        val fresh = UUID.randomUUID().toString().uppercase()
        prefs.edit().putString("deviceId", fresh).commit()
        return fresh
    }
}
