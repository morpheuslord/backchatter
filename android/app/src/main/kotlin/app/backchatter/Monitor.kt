package app.backchatter

import app.backchatter.engine.Flow
import app.backchatter.engine.FlowSink
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue

/** Collects connections from the forwarder and writes them to the store once a second. */
class Monitor(private val store: Store, private val ownerOf: (Int) -> String, started: Long) : FlowSink {
    private val base = started * 1000
    private val live = ConcurrentHashMap<Long, Flow>()
    private val done = ConcurrentLinkedQueue<Flow>()
    private val owners = ConcurrentHashMap<Int, String>()
    /** The link a connection ran over, caught when it opened. Reading it once, not at each save, keeps it from flipping
     *  to "mobile" when a connection ends by losing Wi-Fi. Null (nothing caught) means no link goes out for the flow. */
    private val links = ConcurrentHashMap<Long, String>()
    private val saved = HashMap<Long, Long>()
    private var closedUp = 0L
    private var closedDown = 0L

    /** DNS questions aren't an app's contact with a server, they only give names. */
    private fun counts(f: Flow) = f.port != 53 && f.port != 853

    override fun opened(flow: Flow) { if (counts(flow)) { live[flow.id] = flow; WifiLink.current()?.let { links[flow.id] = it } } }
    override fun named(flow: Flow) = Unit
    override fun closed(flow: Flow) { if (live.remove(flow.id) != null) done += flow }

    private fun owner(uid: Int) = owners.getOrPut(uid) { ownerOf(uid) }
    fun forgetOwners() = owners.clear()

    /** Writes what changed. Returns total bytes sent and received since the start. */
    fun flush(): Pair<Long, Long> {
        val finished = generateSequence { done.poll() }.toList()
        val open = live.values.toList()
        if (finished.isNotEmpty() || open.isNotEmpty()) store.transact {
            for (f in finished) { save(f); count(f); saved.remove(f.id); links.remove(f.id); closedUp += f.up; closedDown += f.down }
            for (f in open) { val size = f.up + f.down + (if (f.host != null) 1 else 0); if (saved.put(f.id, size) != size) save(f) }
        }
        return closedUp + open.sumOf { it.up } to closedDown + open.sumOf { it.down }
    }

    private fun save(f: Flow) {
        store.put(
            "flow", "id" to base + f.id, "at" to f.start, "ended" to f.end, "pkg" to owner(f.uid), "proto" to f.protocol,
            "ip" to f.remote.hostAddress, "port" to f.port, "host" to f.host, "up" to f.up, "down" to f.down, "failed" to f.failed, "blocked" to f.blocked, "state" to f.state,
            "link" to links[f.id],
        )
    }

    private fun count(f: Flow) = store.run(
        "INSERT INTO server VALUES(?,?,?,?,1,?,?) ON CONFLICT(pkg, host) DO UPDATE SET last = excluded.last, n = n + 1, up = up + excluded.up, down = down + excluded.down",
        owner(f.uid), f.host ?: f.remote.hostAddress, f.start, f.start, f.up, f.down,
    )
}
