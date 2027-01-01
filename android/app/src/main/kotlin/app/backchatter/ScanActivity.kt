package app.backchatter

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.Image
import android.media.ImageReader
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.Size
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.WindowInsets
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import kotlin.math.max

/** Reads one QR code with the camera, or from a picture. Nothing is recorded or kept. */
class ScanActivity : Activity() {
    private lateinit var view: TextureView
    private lateinit var hint: TextView
    private val worker = HandlerThread("scan").apply { start() }
    private val handler by lazy { Handler(worker.looper) }
    private var camera: CameraDevice? = null
    private var frames: ImageReader? = null
    private var size = Size(1280, 720)
    private var opening = false
    private var asked = false
    private var away = true
    @Volatile private var done = false

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()
        fun button(text: String, tap: () -> Unit) = TextView(this).apply {
            this.text = text; textSize = 14.5f; setTextColor(Color.WHITE); gravity = Gravity.CENTER; minHeight = dp(48); setPadding(dp(16), dp(10), dp(16), dp(10)); isClickable = true; isFocusable = true
            background = GradientDrawable().apply { cornerRadius = dp(8).toFloat(); setStroke(dp(1), Color.rgb(113, 113, 113)); setColor(Color.BLACK) }
            accessibilityDelegate = object : View.AccessibilityDelegate() { override fun onInitializeAccessibilityNodeInfo(v: View, i: android.view.accessibility.AccessibilityNodeInfo) { super.onInitializeAccessibilityNodeInfo(v, i); i.className = android.widget.Button::class.java.name } }
            setOnClickListener { tap() }
        }
        view = TextureView(this)
        hint = TextView(this).apply { text = "Hold the code on your server’s screen in view"; textSize = 15f; setTextColor(Color.WHITE); gravity = Gravity.CENTER; setPadding(dp(16), dp(16), dp(16), dp(12)) }
        val row = LinearLayout(this).apply {
            addView(button("Choose a picture") { runCatching { @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_GET_CONTENT).setType("image/*").addCategory(Intent.CATEGORY_OPENABLE), 1) } }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8) })
            addView(button("Cancel") { finish() }, LinearLayout.LayoutParams(0, -2, 1f))
        }
        val foot = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setBackgroundColor(Color.BLACK); addView(hint); addView(row, LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(12), 0, dp(12), dp(12)) }) }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setBackgroundColor(Color.BLACK)
            addView(FrameLayout(this@ScanActivity).apply { addView(view) }, LinearLayout.LayoutParams(-1, 0, 1f)); addView(foot)
            setOnApplyWindowInsetsListener { v, i -> i.getInsets(WindowInsets.Type.systemBars()).let { v.setPadding(it.left, it.top, it.right, it.bottom) }; i }
        })
        view.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
            override fun onSurfaceTextureAvailable(t: SurfaceTexture, w: Int, h: Int) = open()
            override fun onSurfaceTextureSizeChanged(t: SurfaceTexture, w: Int, h: Int) = fit()
            override fun onSurfaceTextureDestroyed(t: SurfaceTexture) = true
            override fun onSurfaceTextureUpdated(t: SurfaceTexture) = Unit
        }
    }

    override fun onResume() { super.onResume(); away = false; if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) open() else if (!asked) { asked = true; requestPermissions(arrayOf(Manifest.permission.CAMERA), 1) } }
    override fun onPause() { away = true; shut(); super.onPause() }
    override fun onDestroy() { done = true; if (isFinishing) answer?.complete(null); worker.quitSafely(); super.onDestroy() }

    override fun onRequestPermissionsResult(r: Int, names: Array<out String>, grants: IntArray) {
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) open() else hint.text = "Without the camera, choose a picture of the code, or go back and paste it"
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(r: Int, code: Int, i: Intent?) { i?.data?.let { u -> handler.post { val t = runCatching { picture(u) }.getOrNull(); runOnUiThread { if (t != null) found(t) else hint.text = "No code found in that picture" } } } }

    private fun found(text: String) { if (done) return; done = true; answer?.complete(text); finish() }

    private fun picture(u: Uri): String? {
        val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        contentResolver.openInputStream(u).use { BitmapFactory.decodeStream(it, null, o) }
        o.inSampleSize = Integer.highestOneBit(max(1, max(o.outWidth, o.outHeight) / 1500))
        o.inJustDecodeBounds = false
        val b = contentResolver.openInputStream(u).use { BitmapFactory.decodeStream(it, null, o) } ?: return null
        val px = IntArray(b.width * b.height).also { b.getPixels(it, 0, b.width, 0, 0, b.width, b.height) }
        return read(RGBLuminanceSource(b.width, b.height, px))
    }

    @SuppressLint("MissingPermission")
    private fun open() {
        if (done || away || camera != null || opening || !view.isAvailable || checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return
        val m = getSystemService(CameraManager::class.java)
        try {
            val id = m.cameraIdList.firstOrNull { m.getCameraCharacteristics(it)[CameraCharacteristics.LENS_FACING] == CameraCharacteristics.LENS_FACING_BACK } ?: m.cameraIdList.firstOrNull() ?: run { hint.text = "This phone has no camera"; return }
            val sizes = m.getCameraCharacteristics(id)[CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP]!!.getOutputSizes(ImageFormat.YUV_420_888)
            size = sizes.filter { it.width <= 1920 && it.height <= 1080 }.minByOrNull { kotlin.math.abs(it.width * it.height - 1280 * 720) } ?: sizes.last()
            fit()
            opening = true
            m.openCamera(id, mainExecutor, object : CameraDevice.StateCallback() {
                override fun onOpened(d: CameraDevice) { opening = false; if (done || away || !view.isAvailable) d.close() else { camera = d; runCatching { show(d) }.onFailure { trouble() } } }
                override fun onDisconnected(d: CameraDevice) { opening = false; d.close(); camera = null }
                override fun onError(d: CameraDevice, e: Int) { opening = false; d.close(); camera = null; trouble() }
            })
        } catch (_: Exception) { opening = false; trouble() }
    }

    private fun trouble() { hint.text = "The camera didn’t start. Choose a picture of the code, or go back and paste it." }

    private fun show(d: CameraDevice) {
        val seen = Surface(view.surfaceTexture!!.apply { setDefaultBufferSize(size.width, size.height) })
        val reader = ImageReader.newInstance(size.width, size.height, ImageFormat.YUV_420_888, 2).also { frames = it }
        reader.setOnImageAvailableListener({ r -> runCatching { r.acquireLatestImage() }.getOrNull()?.use { i -> if (!done) scan(i)?.let { t -> runOnUiThread { found(t) } } } }, handler)
        val ask = d.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply { addTarget(seen); addTarget(reader.surface); set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) }
        d.createCaptureSession(SessionConfiguration(SessionConfiguration.SESSION_REGULAR, listOf(OutputConfiguration(seen), OutputConfiguration(reader.surface)), mainExecutor, object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(s: CameraCaptureSession) { runCatching { s.setRepeatingRequest(ask.build(), null, null) } }
            override fun onConfigureFailed(s: CameraCaptureSession) = trouble()
        }))
    }

    private fun shut() { runCatching { camera?.close() }; camera = null; runCatching { frames?.close() }; frames = null }

    /** The camera's picture is wide. This fills the upright view without stretching it. */
    private fun fit() {
        val w = view.width.toFloat(); val h = view.height.toFloat()
        if (w == 0f || h == 0f) return
        val pw = size.height.toFloat(); val ph = size.width.toFloat()
        val k = max(w / pw, h / ph)
        view.setTransform(Matrix().apply { setScale(pw * k / w, ph * k / h, w / 2, h / 2) })
    }

    private fun scan(i: Image): String? = runCatching {
        val p = i.planes[0]
        val b = ByteArray(p.buffer.remaining()).also(p.buffer::get)
        // The last row may be shorter than the others.
        val all = if (b.size < p.rowStride * i.height) b.copyOf(p.rowStride * i.height) else b
        read(PlanarYUVLuminanceSource(all, p.rowStride, i.height, 0, 0, i.width, i.height, false))
    }.getOrNull()

    private fun read(s: LuminanceSource): String? {
        for (x in listOf(s, s.invert())) runCatching { return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(x)), mapOf(DecodeHintType.TRY_HARDER to true, DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE))).text }
        return null
    }

    companion object {
        @Volatile private var answer: CompletableFuture<String?>? = null

        /** Opens the scanner and waits. Null when the owner went back. */
        fun ask(a: Activity): String? {
            val f = CompletableFuture<String?>()
            answer?.complete(null)
            answer = f
            a.runOnUiThread { a.startActivity(Intent(a, ScanActivity::class.java)) }
            return runCatching { f.get(5, TimeUnit.MINUTES) }.getOrNull()
        }
    }
}
