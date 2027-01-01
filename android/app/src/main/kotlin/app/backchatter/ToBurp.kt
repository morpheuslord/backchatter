package app.backchatter

import android.content.Context
import app.backchatter.engine.Upstream
import io.flutter.plugin.common.MethodCall
import java.net.InetAddress
import java.net.InetSocketAddress

/**
 * Sends one chosen app's traffic to Burp (or another HTTP proxy) for a short session, in place of reading it here.
 * Only that app's connections go to the proxy; everything else is left alone. If the proxy can't be reached a
 * connection is refused rather than let out to the real server, so nothing goes around it.
 */
object ToBurp {
    const val MINUTES = 15
    class Session(val pkg: String, val uid: Int, val until: Long, val host: String, val port: Int, val up: Upstream) { val run = System.currentTimeMillis() }

    @Volatile var session: Session? = null
        private set
    private lateinit var store: Store

    /** Whether the host and port the owner typed could be a proxy. Null means they're fine, else the reason. Pure. */
    fun check(host: String, port: Int): String? = when {
        host.isBlank() -> "Type the address Burp listens on"
        !host.trim().matches(HOST) -> "That address isn’t a name or IP"
        port !in 1..65535 -> "The port is a number from 1 to 65535"
        else -> null
    }

    fun reachable(host: String, port: Int): Boolean = Upstream.reachable(host.trim(), port)

    @Synchronized fun start(c: Context, pkg: String, host: String, port: Int) {
        val h = host.trim()
        check(h, port)?.let { throw Cant(it) }
        val can = Readable.of(c, pkg)
        kotlin.check(can.first != "never") { can.second }
        Decrypt.stop(c, "sending to Burp instead")
        stop(c, "replaced")
        store = Store.of(c)
        val uid = c.packageManager.getPackageUid(pkg, 0)
        val addr = try { InetSocketAddress(InetAddress.getByName(h), port) } catch (_: Exception) { throw Cant("That address couldn’t be looked up") }
        val up = Upstream(addr, { it == uid && Readable.may(c, uid) }, { server, why -> refused(uid, pkg, server, why) })
        val s = Session(pkg, uid, System.currentTimeMillis() + MINUTES * 60_000L, h, port, up)
        session = s
        Steps.trim(store, "burp", pkg)
        Steps.log(store, "burp", pkg, s.run, "ok", "Sending to Burp", "Traffic from this app now goes to Burp at $h:$port. Open and use it. Other apps are untouched.")
        Live.changed()
    }

    @Synchronized fun stop(c: Context, why: String) {
        val s = session ?: return
        session = null
        s.up.close()
        runCatching { Steps.log(store, "burp", s.pkg, s.run, "off", "Stopped", "Sending to Burp ended ($why).") }
        Live.changed()
    }

    private fun refused(uid: Int, pkg: String, host: String, why: String) {
        session?.takeIf { it.uid == uid }?.let { s ->
            runCatching { Steps.log(store, "burp", pkg, s.run, "stop", "Refused", "$host — $why. The connection was dropped, not sent to the real server.") }
        }
        Live.tell("burp")
    }

    fun status(): Map<String, Any?>? = session?.let { mapOf("pkg" to it.pkg, "until" to it.until, "host" to it.host, "port" to it.port) }

    fun answer(a: MainActivity, call: MethodCall): Any? = when (call.method) {
        "burp.check" -> check(call.argument("host") ?: "", call.argument<Number>("port")?.toInt() ?: 0)
        "burp.reachable" -> reachable(call.argument("host") ?: "", call.argument<Number>("port")?.toInt() ?: 0)
        "burp.start" -> { start(a, call.argument("pkg")!!, call.argument("host")!!, call.argument<Number>("port")!!.toInt()); null }
        "burp.stop" -> { stop(a, "you stopped it"); null }
        else -> error("Unknown question ${call.method}")
    }

    // A name label (letters, digits, dots, hyphens) or an IPv4/IPv6 literal.
    private val HOST = Regex("[A-Za-z0-9.:_-]{1,253}")
}
