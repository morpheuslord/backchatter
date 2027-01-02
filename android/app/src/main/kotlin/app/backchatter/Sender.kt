package app.backchatter

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.net.Network
import android.os.BatteryManager
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.util.concurrent.Executors
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.thread

/** Sends what waits in the queue, in batches or as a live copy. Works with no screen open and survives restarts. */
object Sender {
    private class Sent(val at: Long, val n: Int, val bytes: Int, val kinds: Map<String, Int>)

    private val lock = ReentrantLock()
    private val pool = Executors.newSingleThreadExecutor()
    private val log = ArrayDeque<Sent>()
    @Volatile private var busy = false
    /** off, trying, on. */
    @Volatile private var line = "off"
    @Volatile private var idle: String? = null
    @Volatile private var run = 0
    @Volatile private var recording = false
    /** Whether the network sending right now is mobile data, so its use can be counted apart. */
    @Volatile private var onMobile = false
    private var liver: Thread? = null
    private var packeter: Thread? = null
    private var beat = 0
    private var told = 0L

    /** A recording runs and its entries go over the live copy. After watching was turned off no tick says so any more. */
    private fun liveNow(c: Context) = recording && CaptureService.on && Link.option(c, "live")

    private fun active(c: Context) = Link.stage(c) == Link.ON && Link.prefs(c).getBoolean("started", false)

    /** Once a second while Backchatter watches. */
    fun tick(c: Context, capture: Boolean) {
        recording = capture
        if (beat % 3 == 0) { if (capture || Scans.active()) startLive(c); startPackets(c) }
        if (beat++ % 60 == 30) wake(c)
    }

    private fun startLive(c: Context) {
        val a = c.applicationContext
        if (!active(a) || !Link.option(a, "live")) return
        synchronized(this) { if (liver?.isAlive != true) liver = thread(name = "link-live", isDaemon = true) { live(a, Store.of(a)) } }
    }

    /** A scan that can be watched live starts the live copy, even when no capture is running. */
    fun liveScan(c: Context) { startLive(c) }

    private fun startPackets(c: Context) {
        val a = c.applicationContext
        if (!active(a) || !Link.takes(a, "packets") || !Link.streaming(a)) return
        val pk = Link.packets(Store.of(a))
        if (pk.runs().isEmpty()) return
        synchronized(this) { if (packeter?.isAlive != true) packeter = thread(name = "link-packets", isDaemon = true) { pushPackets(a, pk) } }
    }

    /** Packets that wait, also when nothing is being watched. Returns the thread that sends them, if there is one. */
    fun packets(c: Context): Thread? { startPackets(c); return synchronized(this) { packeter?.takeIf { it.isAlive } } }

    fun wake(c: Context) { val a = c.applicationContext; pool.execute { runCatching { pass(a, Store.of(a)) } } }
    fun now(c: Context, store: Store) { Link.prefs(c).edit().putLong("next", 0).remove("away").apply(); busy = true; pool.execute { runCatching { pass(c, store) } } }
    fun after(work: () -> Unit) { pool.execute(work) }
    fun stop() { run++; synchronized(log) { log.clear() }; idle = null }

    private fun around(c: Context): Around {
        val trackers = runCatching { File(c.filesDir, "trackers").readLines().toSet() }.getOrDefault(emptySet())
        val browsers by lazy { Readable.browsers(c.packageManager) }
        val apps = Apps(c, Store.of(c))
        return Around(
            { p -> apps.permissions(p).filter { it["granted"] == true }.map { (it["name"] as String).removePrefix("android.permission.") } },
            { h -> var x = h.lowercase(); while (x.isNotEmpty() && x !in trackers) x = x.substringAfter('.', ""); x.ifEmpty { null } },
            { it in browsers },
        )
    }

    private fun maker(c: Context, q: Queue, a: Around) = Link.prefs(c).run { q.Maker(getString("device", "")!!, getString("salt", "")!!, getString("contents", null)?.let(Envelope::unb64), a, Link.option(c, "round"), Link.option(c, "mask")) }

    /** Sends until nothing waits. One at a time, and never while the live copy is open. */
    private fun pass(c: Context, store: Store) {
        if (!lock.tryLock()) { busy = false; return }
        val mine = run
        try {
            val p = Link.prefs(c)
            val t = System.currentTimeMillis()
            if (t < p.getLong("next", 0)) return
            if (Link.stage(c) == Link.WAITING) Link.check(c)
            if (!active(c)) return
            idle = null
            if (t - p.getLong("caps", 0) > 3_600_000 && Link.capabilities(c, store)) p.edit().putLong("caps", t).apply()
            val q = Link.queue(store)
            lost(c, prune(c, q))
            if (Link.option(c, "charging") && !c.getSystemService(BatteryManager::class.java).isCharging) { idle = "charging"; return }
            val network = Net.pick(c, !Link.option(c, "wifi")) ?: run { idle = if (Link.option(c, "wifi")) "wifi" else "offline"; return }
            onMobile = Net.mobile(c, network)
            lost(c, q.trim())
            if (q.count() == 0) return
            busy = true; tell(true)
            val peer = Link.peer(c, network) ?: return
            val a = around(c)
            var most = 1000
            fun records() { while (mine == run && !liveNow(c)) {
                val all = maker(c, q, a).next(most, 3 shl 20, false)
                if (all.isEmpty()) break
                val refs = ready(c, q, all)
                if (refs.isEmpty()) continue
                val lines = refs.flatMap { it.lines }
                try {
                    val (text, size) = peer.batch(lines.map { it.second })
                    if (mine != run) return
                    val answer = receipts(text)
                    if (lines.none { it.first in answer }) throw IOException("The server’s answer can’t be read")
                    q.settle(refs, answer)
                    stored(c, refs, size)
                    most = minOf(most * 2, 1000)
                } catch (e: Turned) {
                    // One bad row must not hold up the rest, so the batch gets smaller until only that row is left.
                    if (e.status != 400 && e.status != 413) throw e
                    if (refs.size == 1) q.settle(refs, lines.associate { it.first to (if (e.status == 413) "It is too large" else "The server couldn’t read it") }) else most = maxOf(1, minOf(most, refs.size) / 4)
                }
            } }
            records()
            if (mine == run) files(c, q, peer, a, network, mine, ::records)
            if (mine != run) return
            p.edit().putInt("fails", 0).putLong("next", 0).remove("trouble").apply()
        } catch (e: Exception) { if (mine == run) failed(c, e) } finally { busy = false; lock.unlock(); tell(true) }
    }

    private fun there(c: Context, x: Clip) = x.capture?.let { Tape.kept(c, it) } ?: x.file?.let { File(Board.folder(c), it).isFile } ?: false

    /** Lets go of recordings that were deleted here. */
    fun prune(c: Context, q: Queue): Int = q.clips().filterNot { there(c, it) }.onEach(q::drop).size

    /** Recordings go after the records, and new records go in between their parts. */
    private fun files(c: Context, q: Queue, peer: Peer, a: Around, network: Network, mine: Int, records: () -> Unit) {
        val p = Link.prefs(c); val here = network.networkHandle
        val dir = File(c.cacheDir, "link")
        for (x in q.clips()) {
            // After a refusal on this network the server is asked again every 5 minutes, before a whole part is spent on it.
            if (p.getLong("away", 0) == here) {
                if (System.currentTimeMillis() - p.getLong("awayAt", 0) in 0..300_000) { idle = "lab"; return }
                if (!Files.taken(peer)) { p.edit().putLong("awayAt", System.currentTimeMillis()).apply(); idle = "lab"; return }
                p.edit().remove("away").apply()
            }
            val go = { mine == run && !liveNow(c) && Net.pick(c, !Link.option(c, "wifi")) == network }
            if (!go()) return
            try {
                dir.deleteRecursively(); dir.mkdirs()
                val f = if (x.capture == null) File(Board.folder(c), x.file ?: throw Gone()) else File(dir, "packets").also { to ->
                    try { Tape.join(c, x.capture, to) } catch (_: IOException) { if (!there(c, x)) throw Gone(); throw Cant("There isn’t enough free space to prepare a packet file") }
                    if (to.length() <= 24) throw Gone()
                }
                val sha = Files.send(peer, f, go, { there(c, x) && q.holds(x) }) { n -> if (mine == run) { stored(c, emptyList(), n); records() } } ?: return
                val ref = maker(c, q, a).clip(x, sha) ?: throw Gone()
                val (text, size) = peer.batch(ref.lines.map { it.second })
                if (mine != run) return
                q.settle(listOf(ref), receipts(text))
                if (q.holds(x)) throw IOException("The server’s answer can’t be read")
                stored(c, listOf(ref), size)
            } catch (_: Gone) {
                if (mine != run) return
                if (q.holds(x)) { q.drop(x); lost(c, 1) }
            } catch (e: Turned) {
                if (mine != run) return
                if (e.status == 403) { p.edit().putLong("away", here).putLong("awayAt", System.currentTimeMillis()).apply(); idle = "lab"; return }
                val why = when { e.status == 413 -> "It is too large"; e.status == 422 -> "It arrived damaged twice"; e.status == 400 -> "The server couldn’t read it"; e.status == 409 && "size" in e.why -> "The server has part of another file under its name"; else -> throw e }
                q.settle(listOf(Ref(x.id, x.group, x.token, listOf(x.id to ""))), mapOf(x.id to why))
            } finally { dir.deleteRecursively() }
        }
    }

    private fun ready(c: Context, q: Queue, all: List<Ref>): List<Ref> {
        val (gone, refs) = all.partition { it.lines.isEmpty() }
        if (gone.isNotEmpty()) { q.gone(gone); lost(c, gone.size) }
        return refs
    }

    private fun lost(c: Context, n: Int) { if (n > 0) Link.prefs(c).run { edit().putInt("dropped", getInt("dropped", 0) + n).apply() } }

    private fun receipts(text: String): Map<String, String?> {
        val l = JSONObject(text).getJSONArray("records")
        return (0 until l.length()).associate { i -> l.getJSONObject(i).let { o -> o.getString("id") to when (o.getString("is")) { "stored", "duplicate" -> null; else -> o.optString("why", "Refused").ifEmpty { "Refused" } } } }
    }

    private fun failed(c: Context, e: Exception) {
        if (e is Turned && e.status == 401 && "clock" !in e.why) { Link.stage(c, Link.REMOVED); return }
        if (e is Turned && e.status == 409) Link.stage(c, Link.WAITING)
        if (e !is IOException && e !is Cant && e !is JSONException) android.util.Log.e("Backchatter", "Sending failed", e)
        val p = Link.prefs(c)
        val n = p.getInt("fails", 0)
        // 30 seconds, then double each time, up to an hour. A little chance keeps it from knocking in step with others.
        val wait = (minOf(30_000L shl minOf(n, 7), 3_600_000L) * (.8 + Math.random() * .4)).toLong()
        p.edit().putInt("fails", n + 1).putLong("next", System.currentTimeMillis() + wait).putString("trouble", if (e is JSONException) "The server’s answer can’t be read" else Net.why(e)).apply()
    }

    private fun stored(c: Context, refs: List<Ref>, size: Int) {
        val t = System.currentTimeMillis(); val n = refs.sumOf { it.lines.size }
        synchronized(log) { log.addFirst(Sent(t, n, size, refs.groupingBy { it.group }.eachCount())); while (log.size > 200) log.removeLast() }
        val p = Link.prefs(c); val today = LocalDate.now(); val key = "day:$today"
        val e = p.edit().putLong("last", t).remove("trouble").putLong(key, p.getLong(key, 0) + size)
        if (onMobile) e.putLong("mday:$today", p.getLong("mday:$today", 0) + size)
        p.all.keys.filter { (it.startsWith("day:") || it.startsWith("mday:")) && it.substringAfter(':') < "${today.minusDays(13)}" }.forEach(e::remove)
        e.apply()
        tell(false)
    }

    private fun tell(always: Boolean) { val t = System.currentTimeMillis(); if (always || t - told > 900) { told = t; Live.tell("link") } }

    /** Bytes sent on each of the last 14 days, oldest first. */
    fun days(c: Context): List<Long> = Link.prefs(c).let { p -> (13 downTo 0).map { p.getLong("day:${LocalDate.now().minusDays(it.toLong())}", 0) } }

    /** Of those bytes, the ones sent over mobile data. Live sending roughly doubles the amount. */
    fun mobile(c: Context): List<Long> = Link.prefs(c).let { p -> (13 downTo 0).map { p.getLong("mday:${LocalDate.now().minusDays(it.toLong())}", 0) } }

    /** A running total of whole-packet bytes that reached the server, and how much of it went over mobile data. */
    private fun sentPackets(c: Context, bytes: Long, mobile: Boolean) {
        if (bytes <= 0) return
        val p = Link.prefs(c)
        val e = p.edit().putLong("psent", p.getLong("psent", 0) + bytes)
        if (mobile) e.putLong("psentMobile", p.getLong("psentMobile", 0) + bytes)
        e.apply()
        tell(false)
    }

    fun state(): Map<String, Any?> = synchronized(log) {
        val t = System.currentTimeMillis()
        val minute = LongArray(60)
        log.forEach { val s = ((t - it.at) / 1000).toInt(); if (s in 0..59) minute[59 - s] += it.bytes.toLong() }
        mapOf("busy" to busy, "line" to line, "idle" to idle, "minute" to minute, "log" to log.filter { it.n > 0 }.take(5).map { mapOf("at" to it.at, "n" to it.n, "bytes" to it.bytes, "kinds" to it.kinds) })
    }

    // ---- the live copy ----

    private fun live(c: Context, store: Store) {
        val mine = run
        val wants = { mine == run && active(c) && (liveNow(c) || Link.option(c, "live") && Scans.active()) }
        var pause = 2_000L
        while (wants()) {
            line = "trying"; tell(true)
            lock.lock()
            try {
                val network = Net.pick(c, !Link.option(c, "wifi")) ?: throw IOException("offline")
                onMobile = Net.mobile(c, network)
                val q = Link.queue(store)
                val a = around(c)
                Link.peer(c, network)!!.live().use { ws ->
                    line = "on"; pause = 2_000; tell(true)
                    Link.prefs(c).edit().remove("trouble").putInt("fails", 0).putLong("next", 0).apply()
                    var spoke = System.currentTimeMillis()
                    var most = 400
                    while (wants()) {
                        // A running scan's current view goes first, newest only, and is never kept in the queue.
                        val scan = Scans.lines({ g -> Link.sends(c, g) }, Link.option(c, "round"))
                        // The newest records first, so the copy stays live while an older backlog follows.
                        val refs = ready(c, q, maker(c, q, a).next(most, 1 shl 20, true))
                        if (refs.isEmpty() && scan.isEmpty()) { if (System.currentTimeMillis() - spoke > 55_000) { ws.send(emptyList()); spoke = System.currentTimeMillis() }; Thread.sleep(1000); continue }
                        val recs = refs.flatMap { it.lines }
                        val (text, size) = try { ws.send(scan + recs.map { it.second }) } catch (e: Turned) { if (e.status != 413) throw e; "{\"error\":\"Too large\"}" to 0 }
                        spoke = System.currentTimeMillis()
                        val o = JSONObject(text)
                        if (o.has("error")) {
                            if (o.optString("error") != "Too large") throw IOException("The server closed the live copy")
                            // Scan lines are small and capped, so a too-large message is the records.
                            if (refs.size == 1) q.settle(refs, recs.associate { it.first to "It is too large" }) else most = maxOf(1, refs.size / 4)
                            continue
                        }
                        // Scan lines have no id; any refusal of them (from an older server) falls away here.
                        val refused = o.getJSONArray("refused").let { l -> (0 until l.length()).associate { i -> l.getJSONObject(i).let { x -> x.optString("id") to x.optString("why", "Refused").ifEmpty { "Refused" } } } }
                        q.settle(refs, recs.associate { it.first to refused[it.first] })
                        stored(c, refs, size)
                        Thread.sleep(1000)
                    }
                }
            } catch (e: Exception) {
                if (wants()) { if (e.message != "offline") Link.prefs(c).edit().putString("trouble", Net.why(e)).apply(); line = "trying"; tell(true) }
            } finally { lock.unlock() }
            val until = System.currentTimeMillis() + pause
            while (wants() && System.currentTimeMillis() < until) Thread.sleep(250)
            pause = minOf(pause * 2, 60_000)
        }
        line = "off"
        tell(true)
        wake(c)
    }

    // ---- the packets channel ----

    /** Sends the captured packets that wait, over their own socket, and keeps the offline store under its size limit. */
    private fun pushPackets(c: Context, pk: Packets) {
        val mine = run
        var pause = 2_000L; var fails = 0
        pk.trim(Link.packetLimit(c))
        while (mine == run && active(c) && Link.takes(c, "packets") && Link.streaming(c) && pk.runs().isNotEmpty()) {
            try {
                val network = Net.pick(c, !Link.option(c, "wifi")) ?: throw IOException("offline")
                val mobile = Net.mobile(c, network)
                val peer = Link.peer(c, network) ?: return
                peer.openPackets().use { wire ->
                    for (r in pk.runs()) { if (mine != run) return; pk.pump(r, wire, { mine == run && active(c) && Link.streaming(c) && Net.pick(c, !Link.option(c, "wifi")) == network }) { sent -> sentPackets(c, sent, mobile) } }
                }
                pause = 2_000; fails = 0
            } catch (_: Exception) {
                pk.trim(Link.packetLimit(c))
                // With nothing being watched the next job tries again in 15 minutes, so the phone needn't stay awake.
                if (++fails >= 3 && !CaptureService.on) break
            }
            if (mine != run || !Link.streaming(c) || pk.runs().isEmpty()) break
            val until = System.currentTimeMillis() + pause
            while (mine == run && System.currentTimeMillis() < until) Thread.sleep(250)
            pause = minOf(pause * 2, 60_000)
        }
    }
}

/** Android calls this about every 15 minutes, also when Backchatter isn't watching and after a restart. */
class SendJob : JobService() {
    override fun onStartJob(p: JobParameters): Boolean {
        Sender.wake(this)
        val packets = Sender.packets(this)
        // The queue runs one task at a time, so this one comes after the sending. Android gives a job ten minutes.
        Sender.after { thread(isDaemon = true) { packets?.join(8 * 60_000L); jobFinished(p, false) } }
        return true
    }
    override fun onStopJob(p: JobParameters) = true

    companion object {
        private const val ID = 41
        fun plan(c: Context) {
            val j = JobInfo.Builder(ID, ComponentName(c, SendJob::class.java)).setPeriodic(15 * 60_000L).setPersisted(true)
                .setRequiresCharging(Link.option(c, "charging")).setRequiredNetworkType(if (Link.option(c, "wifi")) JobInfo.NETWORK_TYPE_UNMETERED else JobInfo.NETWORK_TYPE_ANY)
            runCatching { c.getSystemService(JobScheduler::class.java).schedule(j.build()) }
        }
        fun stop(c: Context) = c.getSystemService(JobScheduler::class.java).cancel(ID)
    }
}
