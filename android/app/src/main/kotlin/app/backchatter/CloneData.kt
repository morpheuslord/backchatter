package app.backchatter

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream

/**
 * The clone's own data as one archive, so a tester can save it and put it back later. This is the "decouple the data,
 * re-attach" ask applied to the data the clone makes as you use it, never the original's private data, which can't be
 * moved without root. Everything coming back from a file is hostile: every bound is enforced and nothing crashes.
 *
 * The clone carries a small content provider (see the provider the lead builds with [AUTHORITY]/[PERMISSION]) that uses
 * [pack] to hand its files out and [unpack] to take them back. Backchatter streams those bytes to and from a file the
 * owner keeps, and reads [list] to browse what's inside without unpacking.
 */
object CloneData {
    /** The authority the clone's provider answers on, derived from the clone's package so two clones never clash. */
    fun authority(clonePkg: String) = "$clonePkg.backchatter.data"
    /** The signature-level permission that guards the provider. Only an app Android sees as a known signer may read or write. */
    const val PERMISSION = "app.backchatter.permission.CLONE_DATA"
    /** The provider path that hands out or takes back the whole archive. */
    const val PATH = "archive"

    private const val MAX_FILES = 20_000
    private const val MAX_FILE = 256L shl 20 // 256 MB for one file
    const val MAX_TOTAL = 2L shl 30 // 2 GB in all, shared with the save that streams a clone's data out
    private const val MAX_NAME = 512

    /** One entry in a saved archive, for browsing before it's put back. */
    class Item(val path: String, val size: Long)

    /**
     * Packs every regular file under [dir] into a zip, each named by its path below [dir]. Symlinks and anything that
     * climbs out are skipped. Stops at the bounds rather than growing without limit.
     */
    fun pack(dir: File, out: OutputStream) {
        val root = dir.canonicalFile
        var files = 0; var total = 0L
        ZipOutputStream(out).use { z ->
            dir.walkTopDown().filter { it.isFile }.forEach { f ->
                if (files >= MAX_FILES || total >= MAX_TOTAL) return@forEach
                // Skip symlinks and anything whose real path isn't inside the folder.
                val real = runCatching { f.canonicalFile }.getOrNull() ?: return@forEach
                if (!under(root, real)) return@forEach
                val name = root.toPath().relativize(real.toPath()).toString().replace(File.separatorChar, '/')
                if (name.isEmpty() || name.length > MAX_NAME || name.startsWith("../")) return@forEach
                if (f.length() > MAX_FILE) return@forEach
                z.putNextEntry(ZipEntry(name))
                val wrote = f.inputStream().use { it.copyTo(z, 1 shl 16) }
                z.closeEntry()
                files++; total += wrote
            }
        }
    }

    fun pack(dir: File): ByteArray = ByteArrayOutputStream().also { pack(dir, it) }.toByteArray()

    /** What's inside a saved archive: each file's path and size. Parse errors give what was read so far, never a crash. */
    fun list(bytes: ByteArray): List<Item> = list(ByteArrayInputStream(bytes))

    fun list(input: InputStream): List<Item> {
        val out = ArrayList<Item>()
        runCatching {
            ZipInputStream(input).use { z ->
                while (out.size < MAX_FILES) {
                    val e = z.nextEntry ?: break
                    if (e.isDirectory) { z.closeEntry(); continue }
                    val name = e.name.take(MAX_NAME)
                    if (!safe(name)) { z.closeEntry(); continue }
                    var n = 0L; val b = ByteArray(1 shl 16)
                    while (n < MAX_FILE) { val k = z.read(b); if (k < 0) break; n += k }
                    out += Item(name, n)
                    z.closeEntry()
                }
            }
        }
        return out
    }

    /**
     * Writes the archive's files back under [dir], each at its stored path. A path that climbs out, is absolute, or is
     * too long is refused. Returns how many files were written. Replaces what's there with the same name.
     */
    fun unpack(bytes: ByteArray, dir: File): Int = unpack(ByteArrayInputStream(bytes), dir)

    fun unpack(input: InputStream, dir: File): Int {
        val root = dir.canonicalFile
        root.mkdirs()
        var files = 0; var total = 0L
        runCatching {
            ZipInputStream(input).use { z ->
                while (files < MAX_FILES && total < MAX_TOTAL) {
                    val e = z.nextEntry ?: break
                    if (e.isDirectory) { z.closeEntry(); continue }
                    val name = e.name.take(MAX_NAME)
                    if (!safe(name)) { z.closeEntry(); continue }
                    val dest = File(root, name).canonicalFile
                    // Written out here, and not in a helper, so that code scanning sees it too.
                    if (!dest.toPath().startsWith(root.toPath())) { z.closeEntry(); continue }
                    dest.parentFile?.mkdirs()
                    var wrote = 0L
                    dest.outputStream().use { o ->
                        val b = ByteArray(1 shl 16)
                        while (wrote < MAX_FILE && total < MAX_TOTAL) { val k = z.read(b); if (k < 0) break; o.write(b, 0, k); wrote += k; total += k }
                    }
                    files++
                    z.closeEntry()
                }
            }
        }
        return files
    }

    /** A stored name Backchatter will accept: relative, no climbing out, no drive letters or leading slash. */
    private fun safe(name: String): Boolean {
        if (name.isEmpty() || name.length > MAX_NAME) return false
        if (name.startsWith('/') || name.startsWith('\\') || name.contains(':')) return false
        return name.split('/').none { it == ".." || it == "." }
    }

    private fun under(root: File, f: File): Boolean {
        var p: File? = f
        while (p != null) { if (p == root) return true; p = p.parentFile }
        return false
    }
}
