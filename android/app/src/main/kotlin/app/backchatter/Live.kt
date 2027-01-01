package app.backchatter

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** Once a second: bytes per second while the app's screen is open. */
object Live : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var up = -1L
    private var down = -1L
    private val recent = ArrayDeque<List<Long>>()

    fun publish(totalUp: Long, totalDown: Long) = main.post {
        val rate = if (up < 0 || totalUp < up) listOf(0L, 0L) else listOf(totalUp - up, (totalDown - down).coerceAtLeast(0))
        up = totalUp
        down = totalDown
        recent += rate
        while (recent.size > 60) recent.removeFirst()
        sink?.success(mapOf("up" to rate[0], "down" to rate[1]))
    }

    /** Something other than traffic changed, such as a capture that ended. */
    fun changed() = main.post { if (!CaptureService.on) { up = -1; recent.clear() }; sink?.success(mapOf("changed" to true)) }
    /** A list on some screen has something new. */
    fun tell(what: String, more: Map<String, Any?> = emptyMap()) = main.post { sink?.success(mapOf("new" to what) + more) }
    fun minute(): List<List<Long>> = recent.toList()

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }
}
