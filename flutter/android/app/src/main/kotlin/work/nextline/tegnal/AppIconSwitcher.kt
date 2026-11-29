package work.nextline.tegnal

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build

/// The launcher icon bought in the learning-mode shop (`LabAppIcon`, as iOS's alternate icons): each icon is an
/// `activity-alias` of MainActivity in the manifest (`.IconDefault` enabled, the others disabled), and exactly one alias is
/// enabled at a time. MainActivity itself, its name and the app ID never change.
///
/// Switching aliases is done at a safe moment, never while the app is in front: on some systems disabling the alias that
/// started the task closes the task or briefly restarts the process, and launchers move the home-screen shortcut to the new
/// alias as the package changes. So `choose` only records the wish, and `applyPending` runs it from `onStop` (the person has
/// left the app); a wish not applied before the process ends is applied at the next `onStop`. The new alias is enabled
/// before the old one is disabled, so the package never has no launcher entry. `DONT_KILL_APP` keeps the process.
object AppIconSwitcher {
    private const val PREFERENCES = "app_icon"
    private const val PENDING = "pending"

    /// Icon names as Dart knows them, each with its alias.
    val aliases = linkedMapOf(
        "default" to ".IconDefault",
        "midnight" to ".IconMidnight",
        "gold" to ".IconGold",
        "violet" to ".IconViolet",
    )

    private fun component(context: Context, alias: String) = ComponentName(context.packageName, context.packageName + alias)

    private fun enabled(context: Context, alias: String, defaultOn: Boolean): Boolean {
        return when (context.packageManager.getComponentEnabledSetting(component(context, alias))) {
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED -> false
            else -> defaultOn
        }
    }

    /// The icon the launcher shows now.
    fun current(context: Context): String =
        aliases.entries.firstOrNull { (name, alias) -> enabled(context, alias, name == "default") }?.key ?: "default"

    /// The icon waiting to be shown once the app is left, or the current one.
    fun wanted(context: Context): String =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(PENDING, null) ?: current(context)

    /// Records the icon to show; it changes when the app is next left. False for a name this app does not carry.
    fun choose(context: Context, name: String): Boolean {
        if (!aliases.containsKey(name)) return false
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        if (name == current(context)) preferences.edit().remove(PENDING).apply() else preferences.edit().putString(PENDING, name).apply()
        return true
    }

    /// Shows the recorded icon. Called from `onStop`.
    fun applyPending(context: Context) {
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val name = preferences.getString(PENDING, null) ?: return
        preferences.edit().remove(PENDING).apply()
        val target = aliases[name] ?: return
        val manager = context.packageManager
        try {
            manager.setComponentEnabledSetting(component(context, target), PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP)
            for ((other, alias) in aliases) {
                if (other == name) continue
                manager.setComponentEnabledSetting(component(context, alias), PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
            }
        } catch (error: Exception) {
            // Left as it was; the default alias stays enabled unless the new one was.
            android.util.Log.w("TEGNAL", "App icon change failed", error)
        }
    }

    /// When this install was first made (resets on reinstall), in milliseconds since 1970.
    fun installTime(context: Context): Long = try {
        val info = if (Build.VERSION.SDK_INT >= 33) {
            context.packageManager.getPackageInfo(context.packageName, PackageManager.PackageInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            context.packageManager.getPackageInfo(context.packageName, 0)
        }
        info.firstInstallTime
    } catch (error: Exception) {
        0L
    }
}
