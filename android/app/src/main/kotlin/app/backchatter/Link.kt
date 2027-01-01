package app.backchatter

import io.flutter.plugin.common.MethodCall

/** Answers every "link.…" question from the screens. Runs on a background thread. */
object Link {
    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? = when (call.method) {
        else -> error("Unknown question ${call.method}")
    }
}
