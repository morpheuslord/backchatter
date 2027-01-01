package app.probe

import android.app.Activity
import android.os.Bundle
import android.util.Log
import android.widget.TextView
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/** `am start -n app.probe/.ProbeActivity --es url URL --ei n TIMES --ei every MS --es host NAME --es body TEXT` */
class ProbeActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        setContentView(TextView(this).apply { text = "Probe"; textSize = 30f; setPadding(40, 200, 40, 40) })
        go()
    }

    override fun onNewIntent(i: android.content.Intent) { super.onNewIntent(i); intent = i; go() }

    private fun go() {
        val url = intent.getStringExtra("url") ?: return
        val n = intent.getIntExtra("n", 1)
        val every = intent.getIntExtra("every", 1000).toLong()
        val name = intent.getStringExtra("host")
        val body = intent.getStringExtra("body")
        thread {
            repeat(n) { i ->
                val said = runCatching {
                    val c = URL(url).openConnection() as HttpURLConnection
                    c.connectTimeout = 15000
                    c.readTimeout = 15000
                    c.setRequestProperty("Connection", "close")
                    if (name != null) c.setRequestProperty("X-Probe", name)
                    if (body != null) { c.requestMethod = "POST"; c.doOutput = true; c.setRequestProperty("Content-Type", "application/json"); c.outputStream.use { it.write(body.toByteArray()) } }
                    "${c.responseCode} ${c.inputStream.use { it.readBytes().size }} bytes"
                }.getOrElse { it.toString() }
                Log.w("Probe", "$i $url $said")
                Thread.sleep(every)
            }
        }
    }
}
