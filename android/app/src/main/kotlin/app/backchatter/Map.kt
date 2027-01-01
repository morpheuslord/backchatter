package app.backchatter

import android.app.Activity
import io.flutter.plugin.common.MethodCall

/** What the globe and the street map ask for. */
object Street {
    fun answer(a: Activity, store: Store, call: MethodCall): Any? = when (call.method) {
        // The last place Android knows. It doesn't switch the receiver on.
        "map.here" -> Tools.where(a, fresh = call.arguments == true)?.let { mapOf("lat" to it.latitude, "lon" to it.longitude, "accuracy" to it.accuracy.toDouble(), "at" to it.time) }
        else -> throw Cant("Unknown question")
    }
}
