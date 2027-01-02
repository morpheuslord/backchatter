package app.backchatter

/**
 * Follows the radio update until it has an end. The board restarts behind its serial chip, so the cable never drops, and
 * the message that it is back can get lost. Every step here has a limit, so the screen can't wait for ever.
 */
class Upgrade(now: Long) {
    enum class Do { SLOW, RESTART }
    /** writing, restarting, waiting (for the radio chip), done, failed */
    var phase = "writing"; private set
    var percent = 0; private set
    var why: String? = null; private set
    private var at = now
    private var slowed = false
    private var pushed = false
    private var uptime = 0L
    val runs get() = phase != "done" && phase != "failed"

    private fun fail(s: String) { phase = "failed"; why = s }

    /** The board's own word on it. */
    fun told(said: String?, pc: Int, now: Long) {
        if (!runs) return
        // Firmware from 1.0.1 on also says so after the restart, if the new one didn't start.
        if (phase != "writing") { if (said == "failed") fail("The radio chip didn’t start with the new firmware. Try again. If it stays like this, it has to be flashed with its own cable."); return }
        at = now
        when (said) { "failed" -> fail("The old firmware is still there. You can try again."); "restarting" -> { phase = "restarting"; percent = 100 }; else -> percent = pc.coerceIn(0, 100) }
    }

    /** Any event, with the board's time since it started. A clock that went back means that it restarted. */
    fun heard(hello: Boolean, t: Long, radio: String?, now: Long) {
        if (!runs) return
        val back = hello || t < uptime - 1000
        uptime = t
        if (back) { if (phase == "writing") return fail("The board restarted before the update was finished. You can try again."); phase = "waiting"; at = now }
        // Only the right firmware can say that it is ready.
        if (phase == "restarting" && radio == "ready") phase = "waiting"
        if (phase != "waiting") return
        when (radio) {
            "ready" -> phase = "done"
            "outdated" -> fail("The board restarted, but the radio chip still runs its old firmware. You can try again.")
            "offline" -> fail("The board restarted, but its radio chip doesn’t answer. Unplug the board, wait a few seconds and plug it in again. If it stays silent, the radio chip has to be flashed with its own cable.")
        }
    }

    /** What the phone should do now. Asked several times a second. */
    fun next(now: Long): Do? {
        val waited = now - at
        when (phase) {
            "writing" -> if (waited > 90_000) fail("The board has said nothing about the update for 90 seconds. Restart it and try again.")
            // It comes back at its first speed.
            "restarting" -> if (!slowed && waited > 1500) { slowed = true; return Do.SLOW } else if (!pushed && waited > 8000) { pushed = true; return Do.RESTART } else if (waited > 30_000) fail("The update was written, but the board didn’t come back. Unplug it, wait a few seconds and plug it in again.")
            "waiting" -> if (waited > 90_000) fail("The board restarted, but it doesn’t say how its radio chip is. Unplug it, wait a few seconds and plug it in again.")
        }
        return null
    }
}
