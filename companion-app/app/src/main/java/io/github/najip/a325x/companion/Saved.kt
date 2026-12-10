package io.github.najip.a325x.companion

import android.content.Context
import android.content.SharedPreferences

/**
 * What the app remembers: the chosen plan and the ultra switch. Kept in
 * device-protected storage, so it can be read right after a restart, before
 * the phone is unlocked.
 */
object Saved {
    private const val FILE = "plan"
    private const val KEY_PLAN = "plan"
    private const val KEY_ULTRA = "ultra"

    private fun prefs(context: Context): SharedPreferences =
        context.createDeviceProtectedStorageContext().getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun plan(context: Context): String? = prefs(context).getString(KEY_PLAN, null)

    fun setPlan(context: Context, plan: String) {
        prefs(context).edit().putString(KEY_PLAN, plan).apply()
    }

    fun setUltra(context: Context, on: Boolean) {
        prefs(context).edit().putBoolean(KEY_ULTRA, on).apply()
    }
}
