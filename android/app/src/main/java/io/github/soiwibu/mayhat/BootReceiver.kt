package io.github.soiwibu.mayhat

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/** After the phone restarts or the app is updated: put the player notification back. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        val a = intent.action
        if (a != Intent.ACTION_BOOT_COMPLETED && a != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (a == Intent.ACTION_BOOT_COMPLETED && Build.VERSION.SDK_INT >= 35) {
            // Android 15 does not let a music player start right after a restart: show the notification only;
            // its buttons start the player when pressed.
            try { ctx.getSystemService(NotificationManager::class.java).notify(PlayerService.NOTE_ID, PlayerService.build(ctx, null)) }
            catch (e: Throwable) { Log.w(WebHost.TAG, "boot note", e) }
            return
        }
        PlayerService.start(ctx)
    }
}
