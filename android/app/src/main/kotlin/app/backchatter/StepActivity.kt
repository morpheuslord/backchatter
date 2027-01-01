package app.backchatter

import android.app.Activity
import android.os.Bundle

/** Opens the app of the next step. Android lets a notification open another app only through an activity. */
class StepActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        CaptureService.send(this, CaptureService.NEXT)
        intent.getStringExtra("pkg")?.let(packageManager::getLaunchIntentForPackage)?.let(::startActivity)
        finish()
    }
}
