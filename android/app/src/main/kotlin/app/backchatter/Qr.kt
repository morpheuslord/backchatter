package app.backchatter

import android.content.Context
import android.graphics.BitmapFactory
import android.net.Uri
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer

/** Finds a QR code in a picture. It only reads the text, and opens nothing. */
object Qr {
    fun read(c: Context, uri: String): String {
        val from = Uri.parse(uri)
        if (from.scheme != "content") throw Cant("The picture can’t be opened")
        fun open() = try { c.contentResolver.openInputStream(from) } catch (_: java.io.IOException) { null } ?: throw Cant("The picture can’t be opened")
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open().use { BitmapFactory.decodeStream(it, null, o) }
        if (o.outWidth <= 0 || o.outHeight <= 0) throw Cant("That isn’t a picture")
        // At most about 4 million dots in memory. A second, smaller look helps with blurry photos.
        var s = 1
        while (o.outWidth.toLong() / s * (o.outHeight / s) > 4_000_000) s *= 2
        for (k in listOf(s, s * 2)) {
            val b = open().use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = k }) } ?: throw Cant("That isn’t a picture")
            val w = b.width; val h = b.height
            if (w.toLong() * h > 8_000_000) { b.recycle(); throw Cant("The picture is too large") }
            val p = IntArray(w * h).also { b.getPixels(it, 0, w, 0, 0, w, h) }
            b.recycle()
            text(p, w, h)?.let { return it }
        }
        throw Cant("No QR code found in that picture")
    }

    internal fun text(p: IntArray, w: Int, h: Int): String? {
        val a = RGBLuminanceSource(w, h, p)
        for (src in listOf(a, a.invert())) try {
            return MultiFormatReader().decode(BinaryBitmap(HybridBinarizer(src)), mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE), DecodeHintType.TRY_HARDER to true)).text.take(4096)
        } catch (_: ReaderException) {}
        return null
    }
}
