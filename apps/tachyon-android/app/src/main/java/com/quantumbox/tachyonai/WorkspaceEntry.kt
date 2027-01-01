package com.quantumbox.tachyonai

import android.content.Context
import android.os.SystemClock
import android.provider.Settings

/** Whether Workspace opens without asking for the owner. Kept after the app was closed, but not across a restart. */
internal class WorkspaceEntry(
    context: Context,
    private val tenant: String,
    /** Counts sleep, and changing the date does not move it. */
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    private val boot: () -> Int = { Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1) },
) {
    private val preferences = preferences(context)

    /** Only the owner may turn the question off. */
    var asks: Boolean
        get() = !preferences.getBoolean("off", false)
        set(value) { preferences.edit().putBoolean("off", !value).apply() }

    val opens: Boolean
        get() {
            if (!asks) return true
            val passed = clock() - preferences.getLong("at", Long.MAX_VALUE)
            return preferences.getString("tenant", null) == tenant && boot() != -1 &&
                preferences.getInt("boot", -1) == boot() && passed in 0 until LIFETIME
        }

    fun verified() {
        preferences.edit().putString("tenant", tenant).putInt("boot", boot()).putLong("at", clock()).apply()
    }

    companion object {
        const val LIFETIME = 8 * 60 * 60 * 1000L

        private fun preferences(context: Context) = context.getSharedPreferences("workspace-entry", Context.MODE_PRIVATE)

        /** Another company asks again, also on the way back. The choice not to be asked stays. */
        fun leaveTenant(context: Context) = preferences(context).edit().remove("tenant").apply()

        /** Whoever signs in next is asked. */
        fun forget(context: Context) = preferences(context).edit().clear().apply()
    }
}
