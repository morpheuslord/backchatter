package app.backchatter

import app.backchatter.engine.Head
import app.backchatter.engine.Http
import app.backchatter.engine.Secrets
import org.json.JSONArray
import org.json.JSONObject
import java.util.Base64

/** The few things the queue needs from the database, so that it can be tried without a phone. */
interface Db {
    fun all(sql: String, vararg args: Any?): List<Map<String, Any?>>
    fun run(sql: String, vararg args: Any?)
    fun transact(work: () -> Unit)
}

/** What only the phone knows about an app. */
class Around(
    val permissions: (String) -> List<String> = { emptyList() }, val tracker: (String) -> String? = { null },
    val browser: (String) -> Boolean = { false },
)

/** One waiting row and the records it turns into. */
class Ref(val id: String, val group: String, val token: Long, val lines: List<Pair<String, String>>)

/** A recording that waits: a file of the aux board, or the packets of a capture. */
class Clip(val id: String, val group: String, val token: Long, val at: Long, val file: String?, val capture: Long?)

/**
 * What still has to go to the server. The outbox table holds only pointers to rows that are kept anyway. Database
 * triggers add one for each new row, for the kinds the owner switched on, whoever writes it.
 */
class Queue(private val db: Db) {
    class Source(val group: String, val table: String, val on: String, val id: String, val at: String, val json: String = "NULL", val where: String = "1", val tail: String = "")

    /** [on] is when it starts to count: as soon as it's written, or when it's finished. */
    fun enable(group: String, history: Boolean = true) = db.transact {
        SOURCES.forEachIndexed { i, s ->
            if (s.group != group) return@forEachIndexed
            val n = { x: String -> x.replace("$", "new.") }
            db.run("CREATE TRIGGER IF NOT EXISTS link_${group}_$i AFTER ${s.on} ON ${s.table} WHEN ${n(s.where)} BEGIN INSERT OR REPLACE INTO outbox(id, kind, at, json, state) VALUES(${n(s.id)}, '$group', ${n(s.at)}, ${n(s.json)}, abs(random() / 2)); END")
            // Updates are the later half of something the first source already covers.
            if (history && s.on.startsWith("INSERT")) {
                val o = { x: String -> x.replace("$", "") }
                db.run("INSERT OR IGNORE INTO outbox(id, kind, at, json, state) SELECT ${o(s.id)} AS i, '$group', ${o(s.at)}, ${o(s.json)}, abs(random() / 2) FROM ${s.table} WHERE ${o(s.where)} ${s.tail} ORDER BY 3 DESC LIMIT $MOST")
            }
        }
        if (group == "apps" && history) db.run("INSERT OR IGNORE INTO outbox(id, kind, at, json, state) SELECT 'app:' || pkg, 'apps', COALESCE(seen, 0), NULL, abs(random() / 2) FROM app")
    }

    fun disable(group: String) = db.transact {
        SOURCES.indices.forEach { db.run("DROP TRIGGER IF EXISTS link_${group}_$it") }
        db.run("DELETE FROM outbox WHERE kind IN (?, ?)", group, "refused:$group")
    }

    fun clear() = db.transact { GROUPS.forEach(::disable); db.run("DELETE FROM outbox") }

    fun index() = db.run("CREATE INDEX IF NOT EXISTS outbox_at ON outbox(at)")

    /**
     * Puts a ready-made record line straight in the outbox under [group], so it is sent like everything else: live if
     * the server can be reached, else stored and sent when it can, and removed once the server confirms. [id] is the
     * record's own id; sending the same id again replaces the one still waiting, so a higher rev wins. See [Emit].
     */
    fun hold(group: String, id: String, at: Long, line: String) =
        db.run("INSERT OR REPLACE INTO outbox(id, kind, at, json, state) VALUES(?, ?, ?, ?, abs(random() / 2))", "line:$id", group, at, line)

    /** Everything about one capture, whatever the switches say. Contents only when [contents] is allowed. */
    fun capture(id: Long, contents: Boolean, ask: String?): Int {
        val c = db.all("SELECT * FROM capture WHERE id = ?", id).firstOrNull() ?: return 0
        val until = (c["ended"] as Long).takeIf { it > 0 } ?: Long.MAX_VALUE
        val pkgs = c["pkgs"]?.let { "AND pkg IN (SELECT value FROM json_each(?))" }
        val args = listOfNotNull(c["start"], until, c["pkgs"]).toTypedArray()
        val before = count()
        db.transact {
            db.run("INSERT OR REPLACE INTO outbox(id, kind, at, json, state) VALUES(?, 'caps', ?, ?, abs(random() / 2))", "cap:$id", c["start"], JSONObject().put("ask", ask?.trim()?.take(500) ?: "").toString())
            if (c["packets"] == 1L) db.run("INSERT OR REPLACE INTO outbox(id, kind, at, json, state) VALUES(?, 'packets', ?, NULL, abs(random() / 2))", "tape:$id", c["start"])
            db.run("INSERT OR IGNORE INTO outbox(id, kind, at, json, state) SELECT 'flow:' || id, 'net', at, NULL, abs(random() / 2) FROM flow WHERE ended > 0 AND at >= ? AND at <= ? ${pkgs ?: ""}", *args)
            if (contents) db.run("INSERT OR IGNORE INTO outbox(id, kind, at, json, state) SELECT 'http:' || id, 'raw', at, NULL, abs(random() / 2) FROM http WHERE method != '' AND at >= ? AND at <= ? ${pkgs ?: ""}", *args)
        }
        return count() - before
    }

    private fun n(sql: String, vararg a: Any?) = (db.all(sql, *a).first()["n"] as Number).toInt()
    fun count() = n("SELECT COUNT(*) AS n FROM outbox WHERE kind NOT LIKE 'refused:%'")
    fun counts(): Map<String, Int> = db.all("SELECT kind, COUNT(*) AS n FROM outbox GROUP BY kind").associate { it["kind"] as String to (it["n"] as Number).toInt() }
    fun refused(): List<Map<String, Any?>> = db.all("SELECT id, kind, at, json FROM outbox WHERE kind LIKE 'refused:%' ORDER BY at DESC LIMIT 100").map { mapOf("id" to it["id"], "group" to (it["kind"] as String).drop(8), "at" to it["at"], "why" to (it["json"] as String).substringBefore('\n')) }
    fun again() = db.run("UPDATE OR IGNORE outbox SET kind = SUBSTR(kind, 9), json = NULLIF(SUBSTR(json, INSTR(json, CHAR(10)) + 1), ''), state = abs(random() / 2) WHERE kind LIKE 'refused:%'")

    /** Keeps the queue bounded. Returns how many of the oldest had to go. */
    fun trim(): Int {
        val over = count() - MOST
        if (over > 0) db.run("DELETE FROM outbox WHERE id IN (SELECT id FROM outbox WHERE kind NOT LIKE 'refused:%' ORDER BY at LIMIT ?)", over)
        db.run("DELETE FROM outbox WHERE kind LIKE 'refused:%' AND id NOT IN (SELECT id FROM outbox WHERE kind LIKE 'refused:%' ORDER BY at DESC LIMIT 500)")
        return over.coerceAtLeast(0)
    }

    /** Removes what was stored, and sets aside what was refused. Anything the answer doesn't mention stays. */
    fun settle(sent: List<Ref>, answer: Map<String, String?>) = db.transact {
        for (r in sent) {
            if (r.lines.any { it.first !in answer }) continue
            val why = r.lines.firstNotNullOfOrNull { answer[it.first] }
            // The token changes when the row was queued again meanwhile.
            if (why == null) db.run("DELETE FROM outbox WHERE id = ? AND state = ?", r.id, r.token)
            else db.run("UPDATE outbox SET kind = 'refused:' || kind, json = ? || CHAR(10) || COALESCE(json, '') WHERE id = ? AND state = ?", why.replace('\n', ' ').take(200), r.id, r.token)
        }
    }

    fun gone(l: List<Ref>) = settle(l, emptyMap())

    /** The finished recordings that wait, oldest first. One whose run or capture was deleted has neither name. */
    fun clips(): List<Clip> = db.all("SELECT id, kind, at, state FROM outbox WHERE $CLIP AND kind NOT LIKE 'refused:%' ORDER BY at").mapNotNull { r ->
        val id = r["id"] as String; val n = id.substringAfter(':').toLongOrNull()
        val run = if (id.startsWith("file:")) db.all("SELECT data FROM run WHERE id = ?", n).firstOrNull() else null
        val cap = if (id.startsWith("tape:")) db.all("SELECT id, ended FROM capture WHERE id = ?", n).firstOrNull() else null
        if (cap != null && cap["ended"] == 0L) return@mapNotNull null
        val name = run?.let { runCatching { JSONObject(it["data"] as String).getString("file") }.getOrNull() }?.takeIf { java.io.File(it).name == it && it != ".." }
        Clip(id, r["kind"] as String, r["state"] as Long, r["at"] as Long, name, cap?.get("id") as Long?)
    }

    /** False once its switch was turned off, or the server was disconnected. */
    fun holds(c: Clip) = n("SELECT COUNT(*) AS n FROM outbox WHERE id = ? AND state = ?", c.id, c.token) > 0
    fun drop(c: Clip) = db.run("DELETE FROM outbox WHERE id = ? AND state = ?", c.id, c.token)

    /** Turns waiting rows into records. */
    inner class Maker(
        private val device: String, private val salt: String, private val contents: ByteArray?, private val around: Around,
        private val round: Boolean, private val mask: Boolean, private val now: Long = System.currentTimeMillis(),
    ) {
        private val captures = db.all("SELECT id, start, ended, pkgs FROM capture").map { Triple(it["id"] as Long, (it["start"] as Long)..((it["ended"] as Long).takeIf { e -> e > 0 } ?: Long.MAX_VALUE), list(it["pkgs"])) }
        private val versions = HashMap<String, List<Pair<Long, String?>>>()

        fun next(limit: Int, bytes: Int, newest: Boolean): List<Ref> {
            val out = ArrayList<Ref>()
            var n = 0; var size = 0
            for (r in db.all("SELECT id, kind, at, json, state FROM outbox WHERE kind NOT LIKE 'refused:%' AND NOT $CLIP ORDER BY at ${if (newest) "DESC" else ""} LIMIT ?", limit)) {
                val lines = runCatching { make(r["id"] as String, r["at"] as Long, r["json"] as String?) }.getOrDefault(emptyList())
                if (out.isNotEmpty() && n > 0 && (n + lines.size > LINES || size > bytes)) break
                out += Ref(r["id"] as String, r["kind"] as String, r["state"] as Long, lines)
                n += lines.size; size += lines.sumOf { it.second.length }
            }
            return out
        }

        /** The record that goes with a recording the server has as [sha]. Null if it was deleted meanwhile. */
        fun clip(c: Clip, sha: String): Ref? {
            val files = listOf("sha256:$sha")
            val line = if (c.capture != null) one("SELECT * FROM capture WHERE id = ?", c.capture)?.let {
                val start = it["start"] as Long
                rec("capture", c.id, start, mapOf("name" to ((it["name"] as String?)?.ifEmpty { null } ?: "Capture"), "source" to "Phone", "format" to "pcap", "start" to start, "ms" to ((it["ended"] as Long) - start).coerceAtLeast(0)), mapOf("session" to of(c.capture), "labels" to listOf("contents"), "files" to files))
            } else one("SELECT * FROM run WHERE id = ?", c.id.substringAfter(':').toLong())?.let {
                val d = JSONObject(it["data"] as String); val args = d.optJSONObject("args"); val ms = d.optLong("ms").coerceAtLeast(0); val start = it["at"] as Long - ms
                val radio = if (d.optString("op").startsWith("wifi")) "Wi-Fi" else "Zigbee"
                val channel = args?.optInt("channel")?.takeIf { n -> n > 0 }
                rec("capture", "${c.id}:${it["at"]}", start, mapOf("name" to d.optString("name").ifEmpty { if (channel == null) radio else "$radio, channel $channel" }, "source" to "Aux board", "format" to "pcap", "channel" to channel, "start" to start, "ms" to ms, "frames" to d.optLong("frames")), mapOf("files" to files))
            }
            return line?.let { Ref(c.id, c.group, c.token, listOf(it)) }
        }

        private fun one(sql: String, vararg a: Any?) = db.all(sql, *a).firstOrNull()
        private fun list(j: Any?) = (j as? String)?.let { JSONArray(it) }?.let { a -> List(a.length()) { a.getString(it) } }

        private fun rec(kind: String, name: String, at: Long, body: Map<String, Any?>, more: Map<String, Any?> = emptyMap()): Pair<String, String> {
            val id = more["id"] as String? ?: Envelope.uuid(at, salt, name)
            val o = JSONObject().put("id", id).put("kind", kind).put("v", 1).put("at", at)
            more.forEach { (k, v) -> if (v != null && k != "id") o.put(k, json(v)) }
            return id to o.put("body", json(body.filterValues { it != null })).toString()
        }

        private fun place(lat: Any?, lon: Any?): Map<String, Any?>? {
            val a = (lat as? Number)?.toDouble() ?: return null; val b = (lon as? Number)?.toDouble() ?: return null
            return if (round) mapOf("lat" to Math.round(a * 100) / 100.0, "lon" to Math.round(b * 100) / 100.0, "rounded_m" to 1000) else mapOf("lat" to a, "lon" to b)
        }

        private fun session(at: Long, pkg: String): String? = captures.lastOrNull { at in it.second && (it.third == null || pkg in it.third!!) }?.let { of(it.first) }
        private fun of(capture: Long): String = Queue.session(capture, salt)

        private fun version(pkg: String, at: Long): String? = versions.getOrPut(pkg) {
            db.all("SELECT at, was FROM change WHERE pkg = ? AND kind = 'version' ORDER BY at", pkg).map { it["at"] as Long to it["was"] as String? } + (Long.MAX_VALUE to one("SELECT version FROM app WHERE pkg = ?", pkg)?.get("version") as String?)
        }.first { at < it.first }.second

        private fun make(id: String, at: Long, json: String?): List<Pair<String, String>> {
            val key = id.substringAfter(':'); val n = key.toLongOrNull() ?: 0
            return when (id.substringBefore(':')) {
                "app" -> app(key)
                "change" -> one("SELECT * FROM change WHERE rowid = ?", n)?.let { listOf(rec("app.change", "change:${it["pkg"]}:${it["at"]}:${it["kind"]}", at, mapOf("pkg" to it["pkg"], "what" to it["kind"], "from" to it["was"], "to" to it["now"], "version" to version(it["pkg"] as String, at)))) }.orEmpty()
                "server" -> one("SELECT * FROM server WHERE rowid = ?", n)?.let { listOf(rec("server", "server:${it["pkg"]}:${it["host"]}", it["first"] as Long, mapOf("host" to it["host"], "app" to it["pkg"]))) }.orEmpty()
                "flow" -> one("SELECT * FROM flow WHERE id = ? AND ended > 0", n)?.let { listOf(flow(it)) }.orEmpty()
                "http" -> one("SELECT * FROM http WHERE id = ?", n)?.let(::http).orEmpty()
                "cap" -> one("SELECT * FROM capture WHERE id = ?", n)?.let { capture(it, json?.let { j -> JSONObject(j).optString("ask") }.orEmpty()) }.orEmpty()
                "cell", "wifi" -> one("SELECT place.*, seen.data FROM place LEFT JOIN seen ON seen.kind = place.kind AND seen.key = place.key WHERE place.rowid = ?", json!!.toLong())?.takeIf { it["data"] != null }?.let { listOf(radio(id, it)) }.orEmpty()
                "sat" -> one("SELECT * FROM run WHERE id = ?", n)?.let(::sky).orEmpty()
                "run" -> one("SELECT * FROM run WHERE id = ?", n)?.let { listOf(run(it)) }.orEmpty()
                "finding" -> one("SELECT * FROM finding WHERE key = ?", key)?.let(::finding).orEmpty()
                "tag" -> one("SELECT * FROM tag WHERE id = ?", key)?.let { listOf(tag(it)) }.orEmpty()
                "own" -> json?.let { listOf(rec(key.substringBefore(':'), id, at, body(it))) }.orEmpty()
                // A whole record line built elsewhere (see Emit), sent as it is under its own id.
                "line" -> json?.let { listOf(key to it) }.orEmpty()
                else -> emptyList()
            }
        }

        private fun body(j: String): Map<String, Any?> = JSONObject(j).let { o -> o.keys().asSequence().associateWith { o.get(it) } }

        private fun app(pkg: String): List<Pair<String, String>> {
            val a = one("SELECT * FROM app WHERE pkg = ?", pkg) ?: return emptyList()
            val seen = a["seen"] as Long? ?: now
            val trackers = db.all("SELECT host FROM server WHERE pkg = ?", pkg).mapNotNull { around.tracker(it["host"] as String) }.distinct()
            return listOf(rec("app", "app:$pkg", seen, mapOf("pkg" to pkg, "name" to a["label"], "version" to a["version"], "signer" to a["signer"], "installer" to a["installer"], "permissions" to around.permissions(pkg), "trackers" to trackers, "system" to (a["system"] == 1L), "removed" to (a["removed"] as Long?)?.takeIf { it > 0 }), mapOf("rev" to now / 1000)))
        }

        private fun flow(f: Map<String, Any?>): Pair<String, String> {
            val pkg = f["pkg"] as String? ?: ""; val at = f["at"] as Long; val host = f["host"] as String?
            return rec("flow", "flow:${f["id"]}", at, mapOf(
                "app" to pkg.ifEmpty { "unknown" }, "version" to version(pkg, at), "host" to host, "ip" to f["ip"], "port" to f["port"], "proto" to if (f["proto"] == 17L) "udp" else "tcp",
                "out" to f["up"], "in" to f["down"], "ms" to ((f["ended"] as Long) - at).coerceAtLeast(0), "tracker" to host?.let(around.tracker), "browser" to around.browser(pkg),
                "blocked" to true.takeIf { f["blocked"] == 1L }, "failed" to true.takeIf { f["failed"] == 1L }, "link" to f["link"],
            ), mapOf("session" to session(at, pkg)))
        }

        private fun http(r: Map<String, Any?>): List<Pair<String, String>> {
            val pkg = r["pkg"] as String? ?: ""; val at = r["at"] as Long; val host = r["host"] as String
            if (pkg.isEmpty()) return emptyList()
            val name = "http:${r["id"]}"
            val kinds = db.all("SELECT DISTINCT kind FROM personal WHERE http = ?", r["id"]).map { it["kind"] as String }
            val id = Envelope.uuid(at, salt, name)
            val sealed = contents?.let {
                val c = JSONObject().put("req", part(r["qh"] as String?, r["qb"])).put("res", part(r["rh"] as String?, r["rb"]))
                Base64.getEncoder().encodeToString(Envelope.seal(Envelope.gzip(c.toString().toByteArray()), it, Envelope.info("contents", device, id, at)))
            }
            return listOf(rec("http", name, at, mapOf(
                "app" to pkg, "host" to host, "method" to r["method"], "version" to version(pkg, at), "path" to clean(r["path"] as String? ?: "").take(4000), "status" to r["status"], "type" to r["type"], "out" to r["up"], "in" to r["down"], "ms" to r["ms"],
                "browser" to around.browser(pkg), "tracker" to around.tracker(host),
            ), mapOf("session" to session(at, pkg), "sealed" to sealed, "labels" to listOfNotNull("contents", "personal".takeIf { kinds.isNotEmpty() }, "location".takeIf { "Location" in kinds }))))
        }

        private fun part(head: String?, body: Any?): JSONObject {
            val h = Head.parse(clean(head.orEmpty()))
            val b = Http.plain(body as? ByteArray ?: ByteArray(0), h["Content-Encoding"], TEXT)
            val o = JSONObject().put("headers", JSONObject().apply { h.headers.groupBy { it.first }.forEach { (k, v) -> put(k, v.joinToString(", ") { it.second }) } })
            if (Http.texty(h["Content-Type"], b)) o.put("body", clean(String(b, Charsets.UTF_8))) else o.put("size", b.size)
            return o
        }

        /** Passwords and session tokens never leave the phone. Addresses and numbers become a label when the owner wants that. */
        private fun clean(s: String): String {
            val t = Secrets.hide(s).first
            if (!mask) return t
            fun label(kind: String, v: String) = "$kind-" + Envelope.hex(Envelope.sha256("$salt\n${v.lowercase().replace("%40", "@").replace("%2B", "+")}".toByteArray())).take(8)
            return Secrets.PHONE.replace(Secrets.MAIL.replace(t) { label("email", it.value) }) { m -> m.value.replace(m.groupValues[1], label("phone", m.groupValues[1])) }
        }

        private fun capture(c: Map<String, Any?>, ask: String): List<Pair<String, String>> {
            val id = c["id"] as Long; val start = c["start"] as Long; val end = (c["ended"] as Long).takeIf { it > 0 }
            val uses = db.all("SELECT at, pkg, what FROM usage WHERE capture = ? ORDER BY at LIMIT 4000", id)
            val marks = db.all("SELECT at, label FROM mark WHERE capture = ? ORDER BY at LIMIT 300", id).toMutableList()
            val steps = ArrayList<Map<String, Any?>>()
            val plan = JSONArray(c["steps"] as String? ?: "[]")
            var at = start
            for (i in 0 until minOf(plan.length(), 300)) {
                val s = plan.getJSONObject(i)
                when (s.optString("k")) {
                    "open" -> steps += mapOf("type" to "open", "app" to s.optString("a"))
                    "wait" -> steps += mapOf("type" to "wait", "s" to s.optLong("n"))
                    // The server draws a lock at its time, so without one it isn't listed.
                    "lock" -> uses.firstOrNull { it["what"] == "off" && it["at"] as Long >= at }?.let { u -> at = u["at"] as Long; steps += mapOf("type" to "lock", "min" to s.optLong("n") / 60, "at" to at) }
                    "mark" -> marks.firstOrNull { it["label"] == s.optString("a") }?.let { m -> marks -= m; at = m["at"] as Long; steps += mapOf("type" to "mark", "label" to m["label"], "at" to at) }
                }
            }
            steps += marks.map { mapOf("type" to "mark", "label" to it["label"], "at" to it["at"]) }
            if (end != null) steps += mapOf("type" to "stop", "at" to end)
            val gaps = db.all("SELECT at, until, why FROM gap WHERE capture = ? ORDER BY at LIMIT 300", id).map { mapOf("from" to it["at"], "to" to it["until"], "reason" to if (it["why"] == "No network") "no_network" else "android") }
            val body = mapOf(
                "name" to ((c["name"] as String?)?.ifEmpty { null } ?: "Capture"), "intent" to ask.ifEmpty { null }, "analyse" to (end != null && ask.isNotEmpty()), "apps" to list(c["pkgs"]).orEmpty().map { mapOf("pkg" to it, "version" to version(it, start)) },
                "steps" to steps, "start" to start, "end" to end, "ended" to end?.let { when (c["how"]) { "stopped" -> "owner"; "time" -> "Time was up"; "Another VPN took over" -> "vpn_revoked"; else -> "android" } }, "quality" to mapOf("gaps" to gaps),
            )
            val sid = of(id)
            return listOf(rec("session", "", start, body, mapOf("id" to sid, "rev" to if (end == null) 0 else now / 1000))) + if (end == null) emptyList() else uses.mapNotNull { u ->
                val what = ACTIONS[u["what"]] ?: return@mapNotNull null
                rec("app.use", "use:$id:${u["at"]}:${u["pkg"]}:$what", u["at"] as Long, mapOf("action" to what, "app" to (u["pkg"] as String).ifEmpty { null }), mapOf("session" to sid))
            }
        }

        private fun radio(id: String, p: Map<String, Any?>): Pair<String, String> {
            val d = JSONObject(p["data"] as String); val at = p["at"] as Long
            fun x(k: String) = d.opt(k).takeIf { it != JSONObject.NULL }
            val more = mapOf("place" to place(p["lat"], p["lon"]), "labels" to listOf("location"))
            // band tells 6 GHz from 5 GHz, whose distances are worked out differently; without it they come out wrong.
            if (!id.startsWith("cell")) return rec("wifi.seen", id, at, mapOf("ssid" to x("ssid"), "bssid" to p["key"], "channel" to x("channel"), "band" to x("band"), "dbm" to p["level"], "security" to x("security")), more)
            // The server draws the tower's distance ring from the timing advance and, where the app already looked it up,
            // BeaconDB's position (kept beside the tower; no network call here). All optional: without them, no ring.
            val body = HashMap<String, Any?>()
            body += mapOf("radio" to (NETS[x("gen")] ?: x("gen")), "mcc" to x("mcc"), "mnc" to x("mnc"), "tac" to x("area"), "cid" to x("cell"), "dbm" to p["level"], "operator" to x("operator"), "band" to x("band"), "channel" to x("channel"), "pci" to x("code"), "ta" to x("ta"))
            (p["key"] as String?)?.let { k -> one("SELECT lat, lon, data FROM seen WHERE kind = 'mast' AND key = ?", k)?.takeIf { it["lat"] != null } }?.let { m ->
                body += mapOf("cell_lat" to m["lat"], "cell_lon" to m["lon"], "cell_m" to runCatching { JSONObject(m["data"] as String).optDouble("radius") }.getOrNull()?.takeIf { it > 0 }, "cell_from" to "BeaconDB")
            }
            return rec("tower.seen", id, at, body, more)
        }

        private fun sky(r: Map<String, Any?>): List<Pair<String, String>> {
            val d = JSONObject(r["data"] as String? ?: "{}"); val at = r["at"] as Long; val id = r["id"]
            val l = d.optJSONArray("sats") ?: return emptyList()
            val sats = (0 until minOf(l.length(), 200)).mapNotNull { l.optJSONObject(it) }.filter { it.optString("sys") in SKY && it.optDouble("db", 0.0) > 0 }
                .map { mapOf("system" to it.optString("sys"), "svid" to it.optInt("id"), "cn0" to it.optDouble("db"), "az" to it.optDouble("az"), "el" to it.optDouble("el"), "used" to it.optBoolean("used")) }
            val p = place(d.opt("lat"), d.opt("lon"))
            val more = mapOf("place" to p, "labels" to if (p == null) null else listOf("location"))
            return listOfNotNull(
                rec("sat.seen", "sat.seen:$id:$at", at, mapOf("sats" to sats), more).takeIf { sats.isNotEmpty() },
                rec("sat.fix", "sat.fix:$id:$at", at, mapOf("accuracy_m" to (d.opt("accuracy") as? Number), "satellites" to sats.count { it["used"] == true }), more).takeIf { p != null },
            )
        }

        private fun run(r: Map<String, Any?>): Pair<String, String> {
            val data = (r["data"] as String?)?.takeIf { it.length < 150_000 }?.let { runCatching { JSONObject(it) }.getOrNull() }
            return rec(if (r["tool"] in BOARD) "board.job" else "tool.run", "run:${r["id"]}:${r["at"]}", r["at"] as Long, mapOf("tool" to r["tool"], "name" to r["tool"], "title" to r["result"], "state" to r["state"], "data" to if (round && data != null) blur(data) else data))
        }

        private fun finding(f: Map<String, Any?>): List<Pair<String, String>> {
            val first = f["first"] as Long; val tool = f["tool"] as String?
            val app = (f["key"] as String).split(':').firstOrNull { k -> k.count { it == '.' } >= 1 && one("SELECT pkg FROM app WHERE pkg = ?", k) != null }
            val state = when (f["settled"]) { "ok" -> "accepted"; "fixed" -> "fixed"; else -> "open" }
            val own = rec("finding", "finding:${f["key"]}", first, mapOf("title" to f["title"], "detail" to f["detail"], "severity" to (f["state"] as String?)?.takeIf { it in setOf("stop", "leak", "wait", "ok") }, "area" to tool, "app" to app, "state" to state, "by" to "check", "tool" to tool, "next" to f["advice"], "last" to f["last"]), mapOf("rev" to now / 1000))
            val alert = mapOf("cell" to "tower.alert", "sat" to "sat.alert", "wifi" to "wifi.alert")[tool]?.takeIf { f["state"] == "stop" }
            return listOfNotNull(own, alert?.let { rec(it, "alert:${f["key"]}:$first", first, mapOf("title" to f["title"], "detail" to f["detail"])) })
        }

        private fun tag(t: Map<String, Any?>): Pair<String, String> {
            val made = (t["changed"] ?: t["made"]) as Long? ?: now; val id = t["id"] as String
            return rec("nfc.tag", "tag:$id", made, mapOf("name" to ((t["name"] as String?)?.ifEmpty { null } ?: "Tag"), "ndef" to Base64.getEncoder().encodeToString(t["ndef"] as? ByteArray ?: ByteArray(0)), "type" to t["type"], "lock" to (t["lock"] == 1L), "written" to (t["written"] ?: 0)),
                mapOf("id" to runCatching { java.util.UUID.fromString(id).toString() }.getOrNull(), "rev" to (t["rev"] ?: 1)))
        }
    }

    companion object {
        /** At most this many things wait. */
        const val MOST = 200_000
        const val LINES = 4500
        private const val TEXT = 1_000_000
        val GROUPS = listOf("apps", "net", "raw", "caps", "cell", "sat", "wifi", "nfc", "ble", "board", "radio", "packets", "runs", "alerts")
        /** These rows are files, which don't fit in a batch. */
        private const val CLIP = "(id GLOB 'file:*' OR id GLOB 'tape:*')"
        private val ACTIONS = mapOf("open" to "opened", "close" to "closed", "off" to "screen_off", "on" to "screen_on")
        private val NETS = mapOf("2G" to "GSM", "3G" to "WCDMA", "4G" to "LTE", "5G" to "NR")
        private val SKY = setOf("GPS", "GLONASS", "Galileo", "BeiDou", "QZSS", "SBAS")
        private val BOARD = setOf("aux", "board")

        /** The id a capture has on the server. */
        fun session(capture: Long, salt: String): String = Envelope.uuid(capture, salt, "capture:$capture")

        /** Which switch a record of the protocol belongs to. Bluetooth belongs to none, so it can't be sent. */
        fun group(kind: String): String? = when {
            kind == "app" || kind == "app.change" || kind == "cert" || kind == "server" -> "apps"
            kind == "flow" -> "net"
            kind == "http" -> "raw"
            kind == "session" || kind == "app.use" || kind == "event" -> "caps"
            kind.startsWith("tower.") -> "cell"
            kind.startsWith("sat.") -> "sat"
            kind.startsWith("wifi.") -> "wifi"
            kind.startsWith("nfc.") -> "nfc"
            kind == "board.job" -> "board"
            kind == "capture" -> "radio"
            kind == "tool.run" -> "runs"
            kind == "finding" || kind == "alert" -> "alerts"
            else -> null
        }

        /** In the expressions, $ stands for the row. A tower or network counts once in ten minutes. */
        private val SOURCES = listOf(
            Source("apps", "change", "INSERT", "'change:' || $ROW", "\$at"),
            Source("apps", "change", "INSERT", "'app:' || \$pkg", "\$at"),
            Source("apps", "server", "INSERT", "'server:' || $ROW", "\$first"),
            Source("net", "flow", "INSERT", "'flow:' || \$id", "\$at", where = "\$ended > 0"),
            Source("net", "flow", "UPDATE OF ended", "'flow:' || \$id", "\$at", where = "\$ended > 0"),
            Source("raw", "http", "INSERT", "'http:' || \$id", "\$at", where = "\$method != ''"),
            Source("caps", "capture", "INSERT", "'cap:' || \$id", "\$start"),
            Source("caps", "capture", "UPDATE OF ended", "'cap:' || \$id", "\$start", where = "\$ended > 0"),
            Source("cell", "place", "INSERT", "'cell:' || \$key || ':' || (\$at / 600000)", "\$at", ROW, "\$kind = 'cell'", "GROUP BY i"),
            Source("wifi", "place", "INSERT", "'wifi:' || \$key || ':' || (\$at / 600000)", "\$at", ROW, "\$kind = 'wifi'", "GROUP BY i"),
            Source("sat", "run", "INSERT", "'sat:' || \$id", "\$at", where = "\$tool = 'sat'"),
            Source("nfc", "tag", "INSERT", "'tag:' || \$id", "COALESCE(\$changed, \$made, 0)"),
            Source("nfc", "tag", "UPDATE", "'tag:' || \$id", "COALESCE(\$changed, \$made, 0)"),
            Source("nfc", "run", "INSERT", "'run:' || \$id", "\$at", where = "\$tool = 'nfc'"),
            Source("board", "run", "INSERT", "'run:' || \$id", "\$at", where = "\$tool IN ('aux', 'board')"),
            Source("radio", "run", "INSERT", "'file:' || \$id", "\$at", where = "\$tool IN ('aux', 'board') AND \$data LIKE '%\"file\":\"%'"),
            Source("packets", "capture", "INSERT", "'tape:' || \$id", "\$start", where = "\$ended > 0 AND \$packets = 1"),
            Source("packets", "capture", "UPDATE OF ended", "'tape:' || \$id", "\$start", where = "\$ended > 0 AND \$packets = 1"),
            Source("runs", "run", "INSERT", "'run:' || \$id", "\$at", where = "\$tool NOT IN ('ble', 'nfc', 'aux', 'board')"),
            Source("alerts", "finding", "INSERT", "'finding:' || \$key", "\$last", where = "\$tool != 'ble'"),
            Source("alerts", "finding", "UPDATE OF settled", "'finding:' || \$key", "\$last", where = "\$tool != 'ble'"),
        )

        /** A copy in which every place, however deep, is rounded to about a kilometre, and no longer claims to be exact. */
        fun blur(v: Any?): Any? = when (v) {
            is JSONObject -> JSONObject().also { o ->
                fun near(k: String) = k == "lat" || k == "lon" || k == "latitude" || k == "longitude"
                val at = v.keys().asSequence().any { near(it) && v.opt(it) is Number }
                for (k in v.keys()) { val x = v.opt(k); if (near(k) && x is Number) o.put(k, Math.round(x.toDouble() * 100) / 100.0) else if (!(at && k == "accuracy")) o.put(k, blur(x)) }
                if (at) o.put("rounded_m", 1000)
            }
            is JSONArray -> JSONArray().also { l -> for (i in 0 until v.length()) l.put(blur(v.opt(i))) }
            else -> v
        }

        fun json(v: Any?): Any = when (v) { is JSONObject, is JSONArray -> v; is Map<*, *> -> JSONObject().apply { v.forEach { (k, x) -> if (x != null) put(k.toString(), json(x)) } }; is Iterable<*> -> JSONArray().apply { v.forEach { put(json(it)) } }; else -> Tools.json(v) }
    }
}
private const val ROW = "\$rowid"
