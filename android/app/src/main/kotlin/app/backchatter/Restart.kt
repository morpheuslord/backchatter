package app.backchatter

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Watching goes on after the phone restarts or the app is updated, if it was on before. */
class Restart : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) {
        if (i.action == Intent.ACTION_BOOT_COMPLETED || i.action == Intent.ACTION_MY_PACKAGE_REPLACED) { CaptureService.restore(c); GuardService.restore(c) }
    }
}
