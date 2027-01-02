package app.backchatter

import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.hardware.usb.UsbRequest
import java.io.IOException
import java.nio.ByteBuffer
import java.util.concurrent.TimeoutException

/**
 * The board's serial chip. It follows the USB standard for serial ports (CDC-ACM), and Linux drives it with its
 * general driver for those (cdc-acm.c, 1a86:55d3), so this sends the same two settings: speed, and "I'm here".
 */
class Ch343(manager: UsbManager, device: UsbDevice) : Wire {
    private val usb: UsbDeviceConnection = manager.openDevice(device) ?: throw IOException("Android didn’t open the cable")
    private val control: UsbInterface?
    private val data: UsbInterface
    private val into: UsbEndpoint
    private val out: UsbEndpoint
    private val requests = ArrayList<UsbRequest>()
    /** Bytes that came but didn't fit the caller's buffer. */
    private var rest: ByteBuffer? = null
    private var resting: UsbRequest? = null
    @Volatile private var open = true

    init {
        val all = List(device.interfaceCount, device::getInterface)
        fun end(i: UsbInterface, way: Int) = (0 until i.endpointCount).map(i::getEndpoint).firstOrNull { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK && it.direction == way }
        val d = all.firstOrNull { end(it, UsbConstants.USB_DIR_IN) != null && end(it, UsbConstants.USB_DIR_OUT) != null }
        if (d == null) { usb.close(); throw IOException("This device has no serial port") }
        data = d; into = end(d, UsbConstants.USB_DIR_IN)!!; out = end(d, UsbConstants.USB_DIR_OUT)!!
        control = all.firstOrNull { it.interfaceClass == UsbConstants.USB_CLASS_COMM }
        try {
            // Android's own serial driver may hold them already, so take them over.
            if (control != null && control.id != data.id && !usb.claimInterface(control, true) || !usb.claimInterface(data, true)) throw IOException("Another app is using the board")
            speed(Talk.SLOW)
            // Both lines in one request: on ESP boards, raising one without the other restarts the chip.
            lines(3)
            // Reads stay queued. A plain read that times out can drop what had already arrived.
            repeat(4) { UsbRequest().let { r -> if (!r.initialize(usb, into)) throw IOException("The board’s port didn’t open"); requests += r; queue(r, ByteBuffer.allocate(4096)) } }
        } catch (e: IOException) { close(); throw e }
    }

    private fun queue(r: UsbRequest, b: ByteBuffer) { b.clear(); r.clientData = b; if (!r.queue(b)) throw IOException("The cable is gone") }
    private fun lines(v: Int) = usb.controlTransfer(0x21, 0x22, v, control?.id ?: data.id, null, 0, 1000)

    /** 8 data bits, no parity, 1 stop bit. */
    override fun speed(baud: Int) {
        val b = ByteArray(7) { if (it < 4) (baud shr (8 * it)).toByte() else if (it == 6) 8 else 0 }
        if (usb.controlTransfer(0x21, 0x20, 0, control?.id ?: data.id, b, b.size, 1000) < 0) throw IOException("The board’s port didn’t take the speed")
    }

    /** The same order as Espressif's own tool: the second line holds the chip's reset, the first would pick its loader. */
    override fun restart() { lines(2); Thread.sleep(100); lines(0); Thread.sleep(50); if (lines(3) < 0) throw IOException("The cable is gone") }

    /** Holds the lock while it waits, so that the port is never closed under a read. */
    override fun read(into: ByteArray, ms: Int): Int = synchronized(requests) {
        if (!open) return -1
        val b = rest ?: run {
            val r = try { usb.requestWait(ms.toLong()) } catch (_: TimeoutException) { return 0 } ?: return -1
            resting = r
            (r.clientData as ByteBuffer).apply { flip() }
        }
        val n = minOf(b.remaining(), into.size)
        b.get(into, 0, n)
        if (b.hasRemaining()) rest = b else { rest = null; queue(resting!!, b) }
        return n
    }

    override fun write(b: ByteArray) {
        var at = 0
        while (at < b.size) {
            val n = usb.bulkTransfer(out, b, at, b.size - at, 1000)
            if (n <= 0) throw IOException("The board didn’t take the message")
            at += n
        }
    }

    override fun close() {
        if (!open) return
        open = false
        synchronized(requests) { shut() }
    }
    private fun shut() {
        runCatching { lines(0) }
        requests.forEach { runCatching { it.cancel(); it.close() } }
        listOfNotNull(data, control).forEach { runCatching { usb.releaseInterface(it) } }
        runCatching { usb.close() }
    }

    companion object {
        fun fits(d: UsbDevice) = d.vendorId == 0x1a86 && d.productId == 0x55d3
    }
}
