package app.backchatter

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/** Takes a text shared from another app, and opens Backchatter with it. Nothing is fetched until the owner asks. */
class ShareActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (intent.action == Intent.ACTION_SEND) text = runCatching { intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.take(4096)?.toString() }.getOrNull()
        if (text != null) { Live.tell("shared"); packageManager.getLaunchIntentForPackage(packageName)?.let(::startActivity) }
        finish()
    }

    companion object {
        @Volatile private var text: String? = null
        fun take() = text.also { text = null }
    }
}
