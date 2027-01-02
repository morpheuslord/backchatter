package app.backchatter

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.MethodCall
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Two keys: one signs and can't leave the secure hardware. The other opens answers and is stored locked with a hardware key. */
private object LinkKeys {
    private const val SIGN = "backchatter.link"
    private const val LOCK = "backchatter.link.lock"
    private fun store() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    /** Returns the public signing key. */
    fun make(): ByteArray {
        wipe()
        return KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").run {
            initialize(KeyGenParameterSpec.Builder(SIGN, KeyProperties.PURPOSE_SIGN).setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1")).setDigests(KeyProperties.DIGEST_SHA256).build())
            generateKeyPair()
        }.public.encoded
    }

    fun sign(b: ByteArray): ByteArray {
        val key = store().getKey(SIGN, null) as? java.security.PrivateKey ?: throw Cant("The key for your server is gone. Disconnect and pair again.")
        return Signature.getInstance("SHA256withECDSA").run { initSign(key); update(b); sign() }
    }

    fun lock(b: ByteArray): String {
        val key = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(LOCK, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
            generateKey()
        }
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
        return Base64.encodeToString(c.iv + c.doFinal(b), Base64.NO_WRAP)
    }

    fun unlock(s: String): ByteArray {
        val b = Base64.decode(s, Base64.NO_WRAP)
        val key = store().getKey(LOCK, null) as? SecretKey ?: throw Cant("The key for your server is gone. Disconnect and pair again.")
        return Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, b, 0, 12)); doFinal(b, 12, b.size - 12) }
    }

    fun wipe() { val s = store(); for (a in listOf(SIGN, LOCK)) runCatching { s.deleteEntry(a) } }
}

/** The one server this phone is paired with, and every "link.…" question from the screens. Runs on a background thread. */
object Link {
    const val NONE = 0; const val COMPARE = 1; const val WAITING = 2; const val ON = 3; const val REMOVED = 4

    fun prefs(c: Context) = c.getSharedPreferences("link", Context.MODE_PRIVATE)!!
    fun stage(c: Context) = prefs(c).getInt("stage", NONE)
    fun stage(c: Context, to: Int) { if (stage(c) != to) { prefs(c).edit().putInt("stage", to).commit(); Live.tell("link") } }
    fun sends(c: Context, group: String) = prefs(c).getBoolean("kind:$group", group != "raw" && group != "packets")
    // "wifi" now defaults off, so sending (packets included) uses mobile data too by default. "stream" is the owner's
    // stop switch for whole-packet streaming and starts on; "mask" stays on by default.
    fun optionDefault(key: String) = key in setOf("mask", "stream")
    fun option(c: Context, key: String) = prefs(c).getBoolean(key, optionDefault(key))

    /** Whole packets stream only when the stop switch is on and the owner gave the first-time go-ahead. Pure, for tests. */
    fun mayStream(stopSwitch: Boolean, confirmed: Boolean) = stopSwitch && confirmed
    fun streaming(c: Context) = mayStream(option(c, "stream"), prefs(c).getBoolean("streamOk", false))

    /**
     * Whether the question about whole packets still waits for an answer. Only a yes or a no counts. In 1.0.0 closing
     * the question counted as a no, so a phone without a recorded answer is asked again. Pure, for tests.
     */
    fun mustAsk(takes: Boolean, confirmed: Boolean, answered: Boolean) = takes && !confirmed && !answered
    fun asks(c: Context) = stage(c) == ON && prefs(c).run { getBoolean("started", false) && mustAsk(takes(c, "packets"), getBoolean("streamOk", false), getBoolean("streamAnswered", false)) }

    fun dbOf(store: Store) = object : Db {
        override fun all(sql: String, vararg args: Any?) = store.all(sql, *args)
        override fun run(sql: String, vararg args: Any?) = store.run(sql, *args)
        override fun transact(work: () -> Unit) = store.transact(work)
    }

    fun queue(store: Store) = Queue(dbOf(store))

    // One instance process-wide: the capturer's dropped() count and the sender's batching share its in-memory state,
    // so an overload gap is carried to the server and not lost between two separate objects.
    @Volatile private var onePackets: Packets? = null
    fun packets(store: Store): Packets = onePackets ?: synchronized(this) { onePackets ?: Packets(dbOf(store)).also { onePackets = it } }

    /**
     * What the server says it takes, fetched from GET /ingest/v1/server. The packets channel (and, for other code,
     * ble) only run when the server advertises them. A server too old to answer takes neither, so both stay off. The
     * home address the server gives is kept readable for the LAN task that will come later, but not used yet.
     */
    fun takes(c: Context, kind: String) = kind in prefs(c).getStringSet("takes", emptySet())!!
    fun lan(c: Context): String? = prefs(c).getString("lan", null)

    /** Reads GET /ingest/v1/server and remembers it. Returns false on any trouble, leaving the last answer in place. */
    fun capabilities(c: Context, store: Store): Boolean = runCatching {
        val o = JSONObject(ask(c, "server") { it })
        val l = o.optJSONArray("takes"); val takes = (0 until (l?.length() ?: 0)).mapNotNull { l!!.optString(it).takeIf(String::isNotEmpty) }.toSet()
        val asked = asks(c)
        prefs(c).edit().putStringSet("takes", takes).putString("lan", o.optString("lan").ifEmpty { null }).apply()
        if (asks(c) != asked) Live.tell("link")
    }.isSuccess

    /** The offline packet store's size limit in bytes, which the owner can change. */
    fun packetLimit(c: Context) = prefs(c).getLong("packetLimit", 256L shl 20)

    /** Null while nothing is paired. On the local network the home address, when known, is tried before the domain. */
    fun peer(c: Context, network: android.net.Network?): Peer? {
        val p = prefs(c)
        val at = p.getString("url", null)?.let { Address.of(it) } ?: return null
        val home = if (Net.local(c, network)) lan(c)?.let { Address.of(it, plain = true) } else null
        return Peer(at, p.getString("device", "")!!, Envelope.unb64(p.getString("server", "")!!), LinkKeys.unlock(p.getString("seal", "")!!), LinkKeys::sign, { a, ms -> Net.dial(c, network, a, connectMs = ms) }, lan = home)
    }

    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? {
        val c = a.applicationContext
        return when (call.method) {
            "link.state" -> state(c, store)
            "link.scan" -> ScanActivity.ask(a)
            "link.pair" -> { pair(c, call.arguments as? String ?: ""); state(c, store) }
            "link.same" -> { if (stage(c) == COMPARE) stage(c, WAITING); check(c); state(c, store) }
            "link.check" -> { check(c); state(c, store) }
            "link.start" -> { start(c, store); state(c, store) }
            "link.off" -> { off(c, store); null }
            "link.kind" -> { kind(c, store, call.argument<String>("kind")!!, call.argument<Boolean>("on") == true); state(c, store) }
            "link.option" -> { option(c, call.argument<String>("key")!!, call.argument<Boolean>("on") == true); state(c, store) }
            "link.streamOk" -> { prefs(c).edit().putBoolean("streamOk", true).putBoolean("streamAnswered", true).putBoolean("stream", true).commit(); if (prefs(c).getBoolean("started", false)) Sender.wake(c); state(c, store) }
            "link.asks" -> asks(c)
            "link.packetLimit" -> { prefs(c).edit().putLong("packetLimit", (call.arguments as Number).toLong().coerceIn(16L shl 20, 16L shl 30)).apply(); state(c, store) }
            "link.now" -> { need(c); Sender.now(c, store); state(c, store) }
            "link.refused" -> queue(store).refused()
            "link.again" -> { queue(store).again(); Sender.wake(c); null }
            "link.capture" -> (call.arguments as? Number ?: call.argument<Number>("id")!!).toLong().let { id -> capture(c, store, id, (call.arguments as? Map<*, *>)?.get("ask") as? String) }
            "link.captures" -> captures(c, store)
            "link.tags" -> tags(c, store)
            "link.approvals" -> approvals(c)
            "link.approve" -> approve(c, call.argument<String>("id")!!, call.argument<Number>("number")?.toInt())
            else -> error("Unknown question ${call.method}")
        }
    }

    private fun need(c: Context) { when (stage(c)) { ON -> Unit; REMOVED -> throw Cant("Your server removed this phone. Disconnect, then pair again."); NONE -> throw Cant("Set up your server first"); else -> throw Cant("Finish pairing with your server first") } }

    private fun state(c: Context, store: Store): Map<String, Any?> {
        val p = prefs(c); val q = queue(store); val counts = q.counts()
        return mapOf(
            "stage" to p.getInt("stage", NONE), "started" to p.getBoolean("started", false), "host" to p.getString("url", null)?.substringAfter("://"), "digits" to p.getString("digits", null), "lab" to p.getBoolean("own", false), "home" to (lan(c) != null),
            "kinds" to Queue.GROUPS.associateWith { sends(c, it) }, "options" to listOf("wifi", "charging", "mask", "round", "live", "stream").associateWith { option(c, it) },
            "streamOk" to p.getBoolean("streamOk", false), "streamAsk" to asks(c), "packetSent" to p.getLong("psent", 0), "packetSentMobile" to p.getLong("psentMobile", 0),
            "waiting" to counts.filterKeys { !it.startsWith("refused:") }, "refused" to counts.filterKeys { it.startsWith("refused:") }.values.sum(), "dropped" to p.getInt("dropped", 0),
            "last" to p.getLong("last", 0), "trouble" to p.getString("trouble", null), "next" to p.getLong("next", 0), "days" to Sender.days(c), "mobile" to Sender.mobile(c), "recording" to (store.running() != null && CaptureService.on),
            "takes" to p.getStringSet("takes", emptySet())!!.toList(), "packetLimit" to packetLimit(c), "packetBytes" to packets(store).let { pk -> pk.runs().sumOf { pk.bytes(it) } }, "packetOldest" to packets(store).oldest(),
        ) + Sender.state()
    }

    private fun pair(c: Context, text: String) {
        if (stage(c) !in setOf(NONE, COMPARE)) throw Cant("This phone is already paired. Disconnect that server first.")
        val o = pairing(text) ?: throw Cant("That isn’t a Backchatter pairing code")
        if (o.optInt("backchatter") != 1) throw Cant(if (o.has("backchatter")) "Your server speaks a newer version than this app. Update the app." else "That isn’t a Backchatter pairing code")
        val at = Address.of(o.optString("url")) ?: throw Cant("The server’s address has to start with https://")
        val code = o.optString("code")
        val server = runCatching { Envelope.unb64(o.optString("key")) }.getOrNull()
        if (server?.size != 32 || code.length !in 8..200) throw Cant("The pairing code is damaged. Make a new one on the server.")
        val network = Net.pick(c, mobile = true) ?: throw Cant("This phone is offline")
        val sign = LinkKeys.make()
        val secret = ByteArray(32).also(SecureRandom()::nextBytes)
        val seal = Envelope.public(secret)
        try {
            val ask = JSONObject().put("code", code).put("sign_key", Envelope.b64(sign)).put("seal_key", Envelope.b64(seal)).put("name", Build.MODEL.take(60)).put("kind", "phone").put("model", Build.MODEL.take(60)).put("approves", true)
            val own = booleanArrayOf(false)
            val got = JSONObject(String(Peer.call(at, { a, ms -> Net.dial(c, network, a, own, ms) }, "POST", "/ingest/v1/pair", listOf("Content-Type" to "application/json"), ask.toString().toByteArray(), 20_000)))
            val device = got.getString("device")
            if (!Regex("[a-z]{2}_[0-9A-Za-z]{6,60}").matches(device)) throw IOException("odd device id")
            if (got.getString("server_key") != Envelope.b64(server)) throw Cant("The server that answered isn’t the one that made this code. Nothing was sent.")
            val contents = runCatching { Envelope.unb64(got.getString("contents_key")) }.getOrNull()?.takeIf { it.size == 32 }
            prefs(c).edit().clear().putString("url", at.url).putString("device", device).putString("server", Envelope.b64(server)).putString("contents", contents?.let(Envelope::b64))
                .putString("seal", LinkKeys.lock(secret)).putString("salt", UUID.randomUUID().toString()).putBoolean("own", own[0]).putString("digits", Envelope.digits(server, code, sign, seal)).putInt("stage", COMPARE).commit()
        } catch (e: Exception) {
            LinkKeys.wipe(); prefs(c).edit().clear().commit()
            throw if (e is Cant) e else if (e is Turned && e.status == 403) Cant("This code was used already, or is older than 5 minutes. Make a new one on the server.") else if (e is JSONException) Cant("The server’s answer can’t be read") else Cant(Net.why(e))
        } finally { secret.fill(0) }
    }

    /** Has the owner confirmed on the server too? */
    fun check(c: Context) {
        if (stage(c) != WAITING) return
        try { peer(c, Net.pick(c, mobile = true) ?: throw Cant("This phone is offline"))!!.ask("sessions"); stage(c, ON) }
        catch (e: Turned) { if (e.status == 401 && "clock" !in e.why) stage(c, REMOVED) else if (e.status != 409) throw Cant(Net.why(e)) }
        catch (e: IOException) { throw Cant(Net.why(e)) }
    }

    /** From here on the chosen kinds are queued, first of all what is on the phone already. */
    private fun start(c: Context, store: Store) {
        need(c)
        capabilities(c, store)
        runCatching { Apps(c, store).refresh() }
        val q = queue(store)
        q.index()
        Queue.GROUPS.filter { sends(c, it) }.forEach { q.enable(it) }
        q.trim(); Sender.prune(c, q)
        prefs(c).edit().putBoolean("started", true).commit()
        SendJob.plan(c)
        Sender.wake(c)
    }

    private fun kind(c: Context, store: Store, group: String, on: Boolean) {
        require(group in Queue.GROUPS)
        prefs(c).edit().putBoolean("kind:$group", on).commit()
        if (!prefs(c).getBoolean("started", false)) return
        if (on) queue(store).run { enable(group); trim(); Sender.prune(c, this) } else queue(store).disable(group)
        Sender.wake(c)
    }

    private fun option(c: Context, key: String, on: Boolean) {
        require(key in setOf("wifi", "charging", "mask", "round", "live", "stream"))
        prefs(c).edit().putBoolean(key, on).apply { if (key == "stream") putBoolean("streamAnswered", true) }.commit()
        if (prefs(c).getBoolean("started", false)) { SendJob.plan(c); Sender.wake(c) }
    }

    /** Forgets the server: keys, queue and settings. What it already has stays there. */
    private fun off(c: Context, store: Store) {
        prefs(c).edit().clear().commit()
        LinkKeys.wipe()
        SendJob.stop(c)
        Sender.stop()
        queue(store).clear()
        Live.tell("link")
    }

    private fun capture(c: Context, store: Store, id: Long, ask: String?): Map<String, Any?> {
        need(c)
        if (!prefs(c).getBoolean("started", false)) throw Cant("Finish setting up your server first")
        val n = queue(store).capture(id, sends(c, "raw"), ask)
        Sender.now(c, store)
        return mapOf("queued" to n)
    }

    private fun <T> ask(c: Context, what: String, read: (String) -> T): T {
        need(c)
        return try { read(peer(c, Net.pick(c, mobile = true) ?: throw Cant("This phone is offline"))!!.ask(what)) }
        catch (e: Turned) { if (e.status == 401 && "clock" !in e.why) stage(c, REMOVED); throw Cant(Net.why(e)) }
        catch (e: IOException) { throw Cant(Net.why(e)) } catch (_: JSONException) { throw Cant("The server’s answer can’t be read") }
    }

    private fun rows(s: String, most: Int) = JSONArray(s).let { a -> (0 until minOf(a.length(), most)).mapNotNull(a::optJSONObject) }

    /** What became of the captures this phone sent: received, waiting_for_you, analysing, finished, failed or stopped. */
    private fun captures(c: Context, store: Store): List<Map<String, Any?>> {
        val salt = prefs(c).getString("salt", "")!!
        val mine = store.all("SELECT id, name, start FROM capture").associateBy { Queue.session(it["id"] as Long, salt) }
        return ask(c, "sessions") { s -> rows(s, 200).mapNotNull { o -> mine[o.optString("session")]?.let { it + mapOf("state" to o.optString("state"), "findings" to o.optInt("findings")) } } }
    }

    /** Copies tags made on the server into the library here. The newer version of a tag wins. Returns how many changed. */
    private fun tags(c: Context, store: Store): Int = ask(c, "tags") { s ->
        var n = 0
        for (o in rows(s, 500)) {
            val id = runCatching { UUID.fromString(o.getString("id")).toString() }.getOrNull() ?: continue
            val ndef = runCatching { java.util.Base64.getDecoder().decode(o.getString("ndef")) }.getOrNull()?.takeIf { it.size <= 65536 } ?: continue
            val was = store.one("SELECT rev, uid, made FROM tag WHERE id = ?", id)
            if (was != null && (was["rev"] as Long? ?: 0) >= o.optLong("rev")) continue
            store.put("tag", "id" to id, "name" to o.optString("name").take(60), "type" to o.optString("type").take(20), "ndef" to ndef, "uid" to was?.get("uid"), "made" to (was?.get("made") ?: o.optLong("changed")), "changed" to o.optLong("changed"), "rev" to o.optLong("rev"), "lock" to o.optBoolean("lock"), "written" to o.optLong("written"))
            n++
        }
        if (n > 0) Live.tell("tag")
        n
    }

    private fun approvals(c: Context) = ask(c, "approvals") { s ->
        rows(s, 20).map { o ->
            val l = o.optJSONArray("numbers") ?: JSONArray()
            mapOf("id" to o.getString("id"), "browser" to o.optString("browser").take(80), "address" to o.optString("address").take(64), "route" to o.optString("route"), "at" to o.optLong("at"), "numbers" to List(minOf(l.length(), 6)) { l.getInt(it) })
        }
    }

    private fun approve(c: Context, id: String, number: Int?): String {
        need(c)
        return try { JSONObject(peer(c, Net.pick(c, mobile = true) ?: throw Cant("This phone is offline"))!!.approve(id, number)).getString("state") }
        catch (e: Turned) { throw Cant(when (e.status) { 404 -> "That sign-in is no longer waiting"; 403 -> "This phone may not approve sign-ins"; else -> Net.why(e) }) }
        catch (e: IOException) { throw Cant(Net.why(e)) } catch (_: JSONException) { throw Cant("The server’s answer can’t be read") }
    }
}
