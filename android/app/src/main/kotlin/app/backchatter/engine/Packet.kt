package app.backchatter.engine

import java.net.InetAddress

const val TCP = 6
const val UDP = 17

const val FIN = 1
const val SYN = 2
const val RST = 4
const val PSH = 8
const val ACK = 16

/** One IP packet read from the tunnel. Offsets point into [data], nothing is copied. */
class Packet private constructor(
    val data: ByteArray,
    val length: Int,
    val version: Int,
    val protocol: Int,
    val src: InetAddress,
    val dst: InetAddress,
    private val l4: Int,
) {
    val srcPort get() = u16(l4)
    val dstPort get() = u16(l4 + 2)
    val seq get() = u32(l4 + 4)
    val ack get() = u32(l4 + 8)
    val flags get() = data[l4 + 13].toInt() and 0x3f
    val window get() = u16(l4 + 14)
    val payload get() = if (protocol == TCP) l4 + ((data[l4 + 12].toInt() and 0xf0) ushr 2) else l4 + 8
    val payloadLength get() = length - payload

    fun has(flag: Int) = flags and flag != 0

    /** Value of a TCP option, or null. Kind 2 is the segment size, kind 3 the window scale. */
    fun option(kind: Int): Int? {
        var i = l4 + 20
        val end = payload
        while (i < end) {
            val k = data[i].toInt() and 0xff
            if (k == 0) return null
            if (k == 1) { i++; continue }
            if (i + 1 >= end) return null
            val len = data[i + 1].toInt() and 0xff
            if (len < 2 || i + len > end) return null
            if (k == kind) {
                var v = 0
                for (j in i + 2 until i + len) v = (v shl 8) or (data[j].toInt() and 0xff)
                return v
            }
            i += len
        }
        return null
    }

    private fun u16(o: Int) = ((data[o].toInt() and 0xff) shl 8) or (data[o + 1].toInt() and 0xff)
    private fun u32(o: Int) = (u16(o) shl 16) or u16(o + 2)

    companion object {
        /** Returns null for anything that isn't a whole, unfragmented TCP or UDP packet. */
        fun parse(d: ByteArray, n: Int): Packet? {
            if (n < 20) return null
            val u16 = { o: Int -> ((d[o].toInt() and 0xff) shl 8) or (d[o + 1].toInt() and 0xff) }
            val version = (d[0].toInt() and 0xf0) ushr 4
            val total: Int
            val proto: Int
            val l4: Int
            val a: InetAddress
            val b: InetAddress
            when (version) {
                4 -> {
                    l4 = (d[0].toInt() and 0xf) * 4
                    total = u16(2)
                    if (l4 < 20 || u16(6) and 0x3fff != 0) return null
                    proto = d[9].toInt() and 0xff
                    a = InetAddress.getByAddress(d.copyOfRange(12, 16))
                    b = InetAddress.getByAddress(d.copyOfRange(16, 20))
                }
                6 -> {
                    if (n < 40) return null
                    l4 = 40
                    total = 40 + u16(4)
                    proto = d[6].toInt() and 0xff
                    a = InetAddress.getByAddress(d.copyOfRange(8, 24))
                    b = InetAddress.getByAddress(d.copyOfRange(24, 40))
                }
                else -> return null
            }
            if (total > n) return null
            when (proto) {
                TCP -> {
                    if (total < l4 + 20) return null
                    val header = (d[l4 + 12].toInt() and 0xf0) ushr 2
                    if (header < 20 || l4 + header > total) return null
                }
                UDP -> if (total < l4 + 8) return null
                else -> return null
            }
            return Packet(d, total, version, proto, a, b, l4)
        }

        fun tcp(
            src: InetAddress, srcPort: Int, dst: InetAddress, dstPort: Int,
            seq: Int, ack: Int, flags: Int, window: Int,
            body: ByteArray = NONE, off: Int = 0, len: Int = body.size - off, options: ByteArray = NONE,
        ): ByteArray {
            val header = 20 + options.size
            val ip = if (src.address.size == 4) 20 else 40
            val p = ByteArray(ip + header + len)
            ip(p, src, dst, TCP)
            put16(p, ip, srcPort); put16(p, ip + 2, dstPort)
            put32(p, ip + 4, seq); put32(p, ip + 8, ack)
            p[ip + 12] = ((header / 4) shl 4).toByte()
            p[ip + 13] = flags.toByte()
            put16(p, ip + 14, window)
            options.copyInto(p, ip + 20)
            body.copyInto(p, ip + header, off, off + len)
            put16(p, ip + 16, l4sum(p, ip, TCP))
            return p
        }

        fun udp(src: InetAddress, srcPort: Int, dst: InetAddress, dstPort: Int, body: ByteArray, len: Int = body.size): ByteArray {
            val ip = if (src.address.size == 4) 20 else 40
            val p = ByteArray(ip + 8 + len)
            ip(p, src, dst, UDP)
            put16(p, ip, srcPort); put16(p, ip + 2, dstPort); put16(p, ip + 4, 8 + len)
            body.copyInto(p, ip + 8, 0, len)
            val s = l4sum(p, ip, UDP)
            put16(p, ip + 6, if (s == 0) 0xffff else s)
            return p
        }

        private val NONE = ByteArray(0)

        private fun ip(p: ByteArray, src: InetAddress, dst: InetAddress, proto: Int) {
            if (src.address.size == 4) {
                p[0] = 0x45
                put16(p, 2, p.size)
                put16(p, 6, 0x4000)
                p[8] = 64
                p[9] = proto.toByte()
                src.address.copyInto(p, 12); dst.address.copyInto(p, 16)
                put16(p, 10, fold(sum(p, 0, 20, 0)))
            } else {
                p[0] = 0x60
                put16(p, 4, p.size - 40)
                p[6] = proto.toByte()
                p[7] = 64
                src.address.copyInto(p, 8); dst.address.copyInto(p, 24)
            }
        }

        private fun put16(p: ByteArray, o: Int, v: Int) { p[o] = (v ushr 8).toByte(); p[o + 1] = v.toByte() }
        private fun put32(p: ByteArray, o: Int, v: Int) { put16(p, o, v ushr 16); put16(p, o + 2, v and 0xffff) }

        private fun sum(p: ByteArray, from: Int, to: Int, start: Long): Long {
            var s = start
            var i = from
            while (i + 1 < to) { s += ((p[i].toInt() and 0xff) shl 8) or (p[i + 1].toInt() and 0xff); i += 2 }
            if (i < to) s += (p[i].toInt() and 0xff) shl 8
            return s
        }

        private fun fold(v: Long): Int {
            var s = v
            while (s ushr 16 != 0L) s = (s and 0xffff) + (s ushr 16)
            return s.toInt().inv() and 0xffff
        }

        /** Checksum over the addresses, the protocol and everything after the IP header. Zero when a received one is right. */
        fun l4sum(p: ByteArray, ip: Int, proto: Int, end: Int = p.size): Int =
            fold(sum(p, ip, end, sum(p, if (ip == 20) 12 else 8, ip, (proto + end - ip).toLong())))
    }
}
