package app.backchatter

import android.content.Context
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import app.backchatter.engine.KeyLog
import app.backchatter.engine.Packet
import app.backchatter.engine.TlsFlow
import app.backchatter.engine.UDP
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * A TLS key log the tester imported (the SSLKEYLOGFILE format), used to decrypt captured packets. The log decrypts
 * real traffic, so it is kept in a file encrypted with a key that can't leave the phone's secure hardware, and it is
 * never written to a log or sent anywhere. The secrets themselves never leave this object: screens only see counts
 * and, per connection, whether it was opened and why not.
 */
object KeyLogs {
    private const val MOST = 8 shl 20                 // most bytes of key-log text kept
    private const val MAX_FLOWS = 500
    private const val MAX_PACKETS = 5000

    /** The one AES-256-GCM key, made on first use, that locks the key-log file. It stays in the Android Keystore. */
    private object Vault {
        private const val ALIAS = "backchatter.keylog"
        private fun store() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        private fun key(): SecretKey = (store().getKey(ALIAS, null) as? SecretKey) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
            generateKey()
        }
        fun seal(plain: ByteArray): ByteArray { val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }; return c.iv + c.doFinal(plain) }
        fun open(b: ByteArray): ByteArray = Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b, 0, 12)); doFinal(b, 12, b.size - 12) }
        fun wipe() = runCatching { store().deleteEntry(ALIAS) }
    }

    private fun file(c: Context) = File(c.filesDir, "keylog.enc")

    /** The stored key-log text, or empty. Kept in memory only as long as a call needs it. */
    private fun text(c: Context): String {
        val f = file(c)
        if (!f.exists()) return ""
        return runCatching { String(Vault.open(f.readBytes()), Charsets.US_ASCII) }.getOrDefault("")
    }

    private fun save(c: Context, s: String) {
        val cut = if (s.length > MOST) s.substring(s.length - MOST) else s
        file(c).writeBytes(Vault.seal(cut.toByteArray(Charsets.US_ASCII)))
    }

    private fun log(c: Context): KeyLog.Log = KeyLog.parse(text(c))

    private fun state(c: Context): Map<String, Any?> {
        val l = log(c)
        return mapOf("have" to file(c).exists(), "total" to l.size, "tls12" to l.tls12, "tls13" to l.tls13, "at" to file(c).takeIf { it.exists() }?.lastModified())
    }

    /** Adds [text] to the stored log and returns the new state. Bounded, and any parse trouble is caught. */
    private fun add(c: Context, incoming: String): Map<String, Any?> {
        val trimmed = incoming.take(MOST)
        if (KeyLog.parse(trimmed).size == 0) throw Cant("That file has no TLS keys Backchatter can read. Import a key log a capture tool wrote (SSLKEYLOGFILE format).")
        val merged = (text(c) + "\n" + trimmed).trim()
        save(c, merged)
        return state(c)
    }

    private fun read(c: Context, uri: String): String {
        val input = runCatching { c.contentResolver.openInputStream(Uri.parse(uri)) }.getOrNull() ?: throw Cant("Backchatter couldn’t open that file")
        return input.use { s ->
            val out = java.io.ByteArrayOutputStream(); val buf = ByteArray(65536)
            while (true) { val n = s.read(buf); if (n < 0) break; out.write(buf, 0, n); if (out.size() > MOST) break }
            String(out.toByteArray(), Charsets.US_ASCII)
        }
    }

    fun answer(activity: MainActivity, store: Store, call: MethodCall): Any? {
        val c = activity.applicationContext
        return when (call.method) {
            "keylog.state" -> state(c)
            "keylog.import" -> {
                val t = call.argument<String>("text")?.takeIf { it.isNotBlank() } ?: read(c, call.argument<String>("uri") ?: throw Cant("No file was chosen"))
                add(c, t)
            }
            "keylog.clear" -> { file(c).delete(); Vault.wipe(); null }
            "keylog.scan" -> scan(store, log(c), call.argument<String>("run"))
            else -> error("Unknown question ${call.method}")
        }
    }

    /** Runs the key log against the captured packets, per connection. [run] limits it to one VPN session, or all. */
    private fun scan(store: Store, keylog: KeyLog.Log, run: String?): Map<String, Any?> {
        if (keylog.size == 0) throw Cant("Import a key log first")
        val flows = if (run == null) store.all("SELECT DISTINCT flow FROM packet WHERE flow != '' LIMIT ?", MAX_FLOWS)
                    else store.all("SELECT DISTINCT flow FROM packet WHERE run = ? AND flow != '' LIMIT ?", run, MAX_FLOWS)
        val out = ArrayList<Map<String, Any?>>()
        var matched = 0
        for (f in flows) {
            val flow = f["flow"] as? String ?: continue
            val rows = store.all("SELECT bytes FROM packet WHERE flow = ? ORDER BY us LIMIT ?", flow, MAX_PACKETS)
            val packets = rows.mapNotNull { it["bytes"] as? ByteArray }
            if (packets.isEmpty()) continue
            val head = runCatching { Packet.parse(packets[0], packets[0].size) }.getOrNull()
            val quic = head?.protocol == UDP && (head.srcPort == 443 || head.dstPort == 443)
            val meta = store.one("SELECT app, host FROM pflow WHERE id = ? LIMIT 1", flow)
            val r = runCatching { TlsFlow.look(packets, keylog, quic) }.getOrElse { TlsFlow.Result(false, null, null, false, "Couldn’t read this connection", 0, 0, null, null) }
            if (r.matched) matched++
            out += r.map() + mapOf("flow" to flow, "app" to meta?.get("app"), "host" to (r.host ?: meta?.get("host")))
        }
        out.sortWith(compareByDescending<Map<String, Any?>> { it["matched"] as Boolean }.thenByDescending { (it["bytes"] as? Int) ?: 0 })
        return mapOf("connections" to out, "matched" to matched, "total" to out.size, "keys" to keylog.size)
    }
}
