package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import app.backchatter.engine.ACK
import app.backchatter.engine.FIN
import app.backchatter.engine.Head
import app.backchatter.engine.PSH
import app.backchatter.engine.Packet
import app.backchatter.engine.Pcap
import app.backchatter.engine.SYN
import java.io.File
import java.io.IOException
import java.net.InetAddress

/**
 * Makes a file Wireshark opens from what Backchatter decrypted, not from the real packets. The TLS engine hides the
 * session keys, so the true encrypted packets can't be saved with keys. Instead each stored request and reply is put
 * back on the wire as plain HTTP over a made-up TCP stream. The addresses, ports and sequence numbers are synthetic;
 * the host, path, headers and body are the real decrypted ones, so the file holds secrets in the clear.
 */
object Rebuilt {
    const val BODY_CAP = 256 * 1024          // most of one request or reply body
    const val MOST = 32L shl 20              // most of the whole file
    private const val ROWS = 2000            // most exchanges
    private const val MSS = 1460             // bytes per data segment
    private const val MARK = "Backchatter rebuilt this from decrypted content, not the original packets"
    private val CLIENT = InetAddress.getByName("198.51.100.2")   // documentation ranges, clearly not real
    private val NONE = ByteArray(0)
    private val CRLF = "\r\n".toByteArray(Charsets.ISO_8859_1)

    private val BANNER = (
        "This file was REBUILT by Backchatter from decrypted content. These are NOT the original captured packets. " +
        "The TLS keys are kept inside the phone, so the real encrypted packets can't be saved in a way Wireshark can " +
        "open. Instead each request and reply Backchatter decrypted is put back as plain HTTP over a synthesised TCP " +
        "stream. The addresses, ports, sequence numbers and times between request and reply are made up. The host, " +
        "path, headers and body are the real decrypted ones, so this file holds secrets (passwords, tokens) in the clear."
    ).toByteArray(Charsets.US_ASCII)

    /** One decrypted exchange as stored: head text plus the raw (dechunked, still-compressed) body bytes. */
    class Exchange(
        val at: Long, val ms: Long, val host: String, val port: Int,
        val qh: String, val qb: ByteArray, val status: Int, val rh: String?, val rb: ByteArray,
    )

    /** Writes the decrypted exchanges of an app, or a time span, to Downloads. Returns the file name. */
    fun save(c: Context, store: Store, pkg: String?, from: Long?, to: Long?, name: String): String {
        val w = arrayListOf("method != ''")
        val a = ArrayList<Any?>()
        pkg?.let { w += "pkg = ?"; a += it }
        from?.let { w += "at >= ?"; a += it }
        to?.let { w += "at <= ?"; a += it }
        a += ROWS
        val ids = store.all("SELECT id FROM http WHERE ${w.joinToString(" AND ")} ORDER BY at, id LIMIT ?", *a.toTypedArray()).map { it["id"] as Long }
        if (ids.isEmpty()) throw Cant("Nothing was decrypted here to rebuild")

        val temp = File.createTempFile("rebuilt", ".pcap", c.cacheDir)
        try {
            Pcap(Pcap.IP, MOST).use { p -> p.open(temp); write(p, rows(store, ids)) }
            val title = filename(name)
            val v = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, title)
                put(MediaStore.Downloads.MIME_TYPE, "application/vnd.tcpdump.pcap")
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            }
            val uri = c.contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v) ?: throw Cant("Android didn’t allow the file")
            try { c.contentResolver.openOutputStream(uri)!!.buffered().use { o -> temp.inputStream().buffered().use { it.copyTo(o) } } }
            catch (_: IOException) { c.contentResolver.delete(uri, null, null); throw Cant("The file didn’t fit in Downloads") }
            return title
        } finally { temp.delete() }
    }

    /** Writes the note packet, then each exchange as its own synthesised TCP stream. Stops when the file is full. */
    fun write(out: Pcap, rows: Iterator<Exchange>) {
        val note = Packet.udp(InetAddress.getByName("198.51.100.1"), 9, InetAddress.getByName("203.0.113.1"), 9, BANNER)
        out.packet(note, note.size, 0)
        var i = 0
        for (e in rows) {
            if (out.full) break
            runCatching { stream(out, i++, e) }
        }
    }

    private fun serverIp(host: String): InetAddress {
        val last = 1 + ((host.hashCode() % 254) + 254) % 254       // 1..254, clearly in a documentation range
        return InetAddress.getByAddress(byteArrayOf(203.toByte(), 0, 113, last.toByte()))
    }

    /** A SYN/SYN-ACK/ACK open, the request client to server, the reply server to client, then a FIN from each side. */
    private fun stream(out: Pcap, i: Int, e: Exchange) {
        val server = serverIp(e.host)
        val cport = 40000 + (i % 20000)
        val sport = e.port.coerceIn(1, 65535)
        val t0 = e.at * 1000
        var cseq = 1000
        var sseq = 5000
        fun one(from: InetAddress, fp: Int, to: InetAddress, tp: Int, seq: Int, ack: Int, flags: Int, t: Long, b: ByteArray = NONE, off: Int = 0, len: Int = b.size) {
            val pk = Packet.tcp(from, fp, to, tp, seq, ack, flags, 65535, b, off, len)
            out.packet(pk, pk.size, t)
        }
        fun data(from: InetAddress, fp: Int, to: InetAddress, tp: Int, seqStart: Int, ack: Int, bytes: ByteArray, t: Long): Int {
            var off = 0
            var seq = seqStart
            while (off < bytes.size && !out.full) {
                val n = minOf(MSS, bytes.size - off)
                val last = off + n >= bytes.size
                one(from, fp, to, tp, seq, ack, (if (last) PSH else 0) or ACK, t + off / MSS, bytes, off, n)
                seq += n; off += n
            }
            return seq
        }

        one(CLIENT, cport, server, sport, cseq, 0, SYN, t0)
        if (out.full) return
        one(server, sport, CLIENT, cport, sseq, cseq + 1, SYN or ACK, t0 + 20)
        one(CLIENT, cport, server, sport, cseq + 1, sseq + 1, ACK, t0 + 40)
        cseq += 1; sseq += 1

        cseq = data(CLIENT, cport, server, sport, cseq, sseq, message(e.qh, e.qb), t0 + 60)
        val tr = t0 + maxOf(e.ms, 0) * 1000 + 80
        if (e.rh != null && e.status != 0) sseq = data(server, sport, CLIENT, cport, sseq, cseq, message(e.rh, e.rb), tr)

        one(CLIENT, cport, server, sport, cseq, sseq, FIN or ACK, tr + 20)
        one(server, sport, CLIENT, cport, sseq, cseq + 1, FIN or ACK, tr + 40)
    }

    /** Head text plus body as one HTTP/1.1 message: dechunked body, a fresh Content-Length, and a rebuilt marker. */
    fun message(headText: String, rawBody: ByteArray): ByteArray {
        val body = if (rawBody.size > BODY_CAP) rawBody.copyOf(BODY_CAP) else rawBody
        val h = Head.parse(headText)
            .without("Transfer-Encoding", "Content-Length")
            .with("Content-Length", body.size.toString())
            .with("X-Backchatter-Rebuilt", MARK)
        return h.toString().toByteArray(Charsets.ISO_8859_1) + CRLF + body
    }

    private fun rows(store: Store, ids: List<Long>): Iterator<Exchange> = iterator {
        for (id in ids) {
            val r = store.one("SELECT at, ms, host, port, secure, status, qh, qb, rh, rb FROM http WHERE id = ?", id) ?: continue
            val e = runCatching {
                Exchange(
                    at = r["at"] as? Long ?: 0,
                    ms = r["ms"] as? Long ?: 0,
                    host = (r["host"] as? String)?.takeIf { it.isNotBlank() } ?: "rebuilt.invalid",
                    port = (r["port"] as? Long ?: 443).toInt(),
                    qh = r["qh"] as? String ?: "",
                    qb = r["qb"] as? ByteArray ?: NONE,
                    status = (r["status"] as? Long ?: 0).toInt(),
                    rh = r["rh"] as? String,
                    rb = r["rb"] as? ByteArray ?: NONE,
                )
            }.getOrNull() ?: continue
            if (e.qh.isNotBlank()) yield(e)
        }
    }

    private fun filename(name: String): String {
        val base = name.replace(Regex("[^\\p{L}\\p{N} ._-]"), "").trim().take(50).ifEmpty { "Decrypted" }
        return "$base rebuilt.pcap"
    }
}
