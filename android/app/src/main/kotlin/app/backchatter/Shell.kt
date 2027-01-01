package app.backchatter

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Binder
import android.os.IBinder
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.RemoteException
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.io.InputStreamReader
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

/**
 * Runs the commands. Android starts this in a process with a user of its own (android:isolatedProcess), which has none
 * of Backchatter's permissions, files, keys or network. Each command gets a new one, and ending it ends all it started.
 */
class ShellService : Service() {
    override fun onBind(i: Intent?): IBinder = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            when (code) {
                RUN -> {
                    val folder = data.readString()!!; val line = data.readString()!!
                    val (exit, now) = ParcelFileDescriptor.AutoCloseOutputStream(data.readFileDescriptor()).use { out -> sh(folder, line) { b, n -> out.write(b, 0, n) } }
                    reply!!.writeInt(exit); reply.writeString(now)
                }
                END -> Process.killProcess(Process.myPid())
                else -> return super.onTransact(code, data, reply, flags)
            }
            return true
        }
    }

    companion object {
        const val RUN = IBinder.FIRST_CALL_TRANSACTION
        const val END = RUN + 1
        /** Keeps the folder: the shell tells it on a channel of its own, apart from what the command prints. */
        private const val SCRIPT = "exec 3>&2 2>&1; cd -- \"\$1\" || cd /; eval \"\$2\"; r=\$?; pwd >&3; exit \$r"

        fun sh(folder: String, line: String, shell: String = "/system/bin/sh", out: (ByteArray, Int) -> Unit): Pair<Int, String> {
            val p = ProcessBuilder(shell, "-c", SCRIPT, "sh", folder, line).redirectInput(File("/dev/null")).apply { environment()["HOME"] = "/"; environment()["TERM"] = "dumb" }.start()
            var now = ""
            val side = thread(isDaemon = true) { now = runCatching { val b = ByteArray(4096); val n = p.errorStream.read(b); if (n > 0) String(b, 0, n) else "" }.getOrDefault("").trim() }
            val b = ByteArray(8192)
            try { while (true) { val n = p.inputStream.read(b); if (n < 0) break; out(b, n) } } catch (_: java.io.IOException) { p.destroyForcibly() }
            val exit = p.waitFor()
            side.join(500)
            return exit to now.takeIf { it.startsWith("/") && '\n' !in it }.orEmpty()
        }
    }
}

/** Answers every "shell.…" question from the screens. Runs on a background thread. */
object Shell {
    private class Box(val box: IBinder) { @Volatile var why: String? = null }
    private val running = AtomicReference<Box?>()
    private val busy = java.util.concurrent.atomic.AtomicBoolean()
    /** The most one command may print. */
    private const val MOST = 200_000

    fun answer(a: MainActivity, store: Store, call: MethodCall): Any? = when (call.method) {
        "shell.run" -> { a.needLab(); run(a, call.argument<String>("line")!!.take(4000), call.argument<String>("folder") ?: "/") }
        "shell.stop" -> { running.get()?.let { end(it, "stopped") }; null }
        else -> error("Unknown question ${call.method}")
    }

    private fun end(l: Box, why: String) {
        if (l.why == null) l.why = why
        val p = Parcel.obtain()
        try { l.box.transact(ShellService.END, p, null, IBinder.FLAG_ONEWAY) } catch (_: RemoteException) {} finally { p.recycle() }
    }

    private fun run(a: MainActivity, line: String, folder: String): Map<String, Any?> {
        if (!busy.compareAndSet(false, true)) throw Cant("Stop the running command first")
        val got = ArrayBlockingQueue<IBinder>(1)
        val link = object : ServiceConnection {
            override fun onServiceConnected(n: ComponentName, b: IBinder) { got.offer(b) }
            override fun onServiceDisconnected(n: ComponentName) {}
        }
        try {
            if (!a.applicationContext.bindService(Intent(a, ShellService::class.java), link, Context.BIND_AUTO_CREATE)) throw Cant("Android didn’t start the shell")
            val live = Box(got.poll(10, TimeUnit.SECONDS) ?: throw Cant("Android didn’t start the shell"))
            running.set(live)
            return talk(a, live, line, folder)
        } finally {
            running.getAndSet(null)?.let { end(it, "done") }
            runCatching { a.applicationContext.unbindService(link) }
            busy.set(false)
        }
    }

    private fun talk(a: MainActivity, live: Box, line: String, folder: String): Map<String, Any?> {
        val (from, to) = ParcelFileDescriptor.createPipe()
        val start = System.currentTimeMillis()
        val guard = thread(name = "shell guard", isDaemon = true) {
            try { while (true) { Thread.sleep(500); if (a.lab == 0L || a.isDestroyed) { end(live, "lab"); break }; if (System.currentTimeMillis() - start > 10 * 60_000) { end(live, "long"); break } } } catch (_: InterruptedException) {}
        }
        val reader = thread(name = "shell out", isDaemon = true) {
            var left = MOST
            runCatching {
                InputStreamReader(ParcelFileDescriptor.AutoCloseInputStream(from), Charsets.UTF_8).use { r ->
                    val b = CharArray(8192)
                    while (true) {
                        val n = r.read(b); if (n < 0) break
                        Live.tell("shell", mapOf("out" to String(b, 0, minOf(n, left))))
                        left -= n
                        if (left <= 0) { end(live, "much"); break }
                        // The screen can't follow faster than this, and the pipe makes the command wait.
                        Thread.sleep(40)
                    }
                }
            }
        }
        val q = Parcel.obtain(); val r = Parcel.obtain()
        try {
            q.writeString(folder); q.writeString(line); q.writeFileDescriptor(to.fileDescriptor)
            live.box.transact(ShellService.RUN, q, r, 0)
            to.close(); reader.join(5000)
            return mapOf("exit" to r.readInt(), "folder" to r.readString()!!.ifEmpty { folder }, "ms" to System.currentTimeMillis() - start)
        } catch (_: RemoteException) {
            to.close(); reader.join(5000)
            return mapOf("exit" to null, "why" to (live.why ?: "ended"), "folder" to folder, "ms" to System.currentTimeMillis() - start)
        } finally { guard.interrupt(); runCatching { to.close() }; q.recycle(); r.recycle() }
    }
}
