package app.backchatter

import app.backchatter.engine.Ca
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec
import java.util.zip.CRC32
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/** Builds small real APKs with Android's own tools, makes test copies of them, and lets the same tools judge. */
class RemakeTest {
    private val sdk = File(System.getenv("ANDROID_HOME") ?: "/none")
    private val tools = File(sdk, "build-tools").listFiles()?.maxByOrNull { it.name } ?: File("/none")
    private val dir = File.createTempFile("remake", "").apply { delete(); mkdirs() }
    private val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
    private val cert = Ca.create(pair, 3650)

    @Before fun tools() = assumeTrue("Android's build tools aren’t here", File(tools, "aapt2").exists())

    @After fun tidy() { dir.deleteRecursively() }

    private fun run(tool: String, vararg of: String): String {
        val p = ProcessBuilder(listOf(File(tools, tool).path) + of).redirectErrorStream(true).start()
        val s = p.inputStream.bufferedReader().readText(); assertEquals("$tool ${of.joinToString(" ")}\n$s", 0, p.waitFor()); return s
    }

    private fun write(name: String, s: String) = File(dir, name).apply { parentFile!!.mkdirs(); writeText(s) }

    /** An app with a library and a split for one screen density. */
    private fun build(config: Boolean): List<File> {
        write("m.xml", """<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="app.tiny" android:versionCode="7" android:versionName="1.2"><uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
            <application android:label="@string/name" android:hasCode="false" android:extractNativeLibs="false" ${if (config) "android:networkSecurityConfig=\"@xml/net\"" else ""} android:supportsRtl="true"><activity android:name=".A" android:exported="true" android:label="Tiny"><intent-filter><action android:name="android.intent.action.MAIN"/></intent-filter></activity><meta-data android:name="a" android:value="text"/></application></manifest>""")
        write("res/values/s.xml", "<resources><string name=\"name\">Tiny &lt;b>app&lt;/b></string><string name=\"fat\">A <b>bold</b> one</string></resources>"); write("res/values-xxhdpi/s.xml", "<resources><string name=\"fat\">Dense</string></resources>")
        write("res/xml/net.xml", "<network-security-config><domain-config><domain>a.example</domain><pin-set><pin digest=\"SHA-256\">${"A".repeat(43)}=</pin></pin-set></domain-config></network-security-config>")
        write("res/raw/ca.pem", X509.pem(cert))
        run("aapt2", "compile", "--dir", "$dir/res", "-o", "$dir/res.zip")
        val jar = File(sdk, "platforms").listFiles()!!.maxByOrNull { it.name }!!
        run("aapt2", "link", "-I", "$jar/android.jar", "--manifest", "$dir/m.xml", "-o", "$dir/base.apk", "--split", "$dir/split.apk:xxhdpi", "$dir/res.zip")
        val full = File(dir, "full.apk")
        ZipOutputStream(full.outputStream()).use { o ->
            ZipFile(File(dir, "base.apk")).use { z -> z.entries().asSequence().forEach { e -> val b = z.getInputStream(e).readBytes(); stored(o, e.name, b, e.method == ZipEntry.STORED) } }
            stored(o, "lib/x86_64/libtiny.so", ByteArray(5000) { it.toByte() }, true); stored(o, "META-INF/OLD.SF", ByteArray(3), false); stored(o, "META-INF/services/x", ByteArray(3), false)
        }
        return listOf(full, File(dir, "split.apk"))
    }
    private fun stored(o: ZipOutputStream, name: String, b: ByteArray, raw: Boolean) { o.putNextEntry(ZipEntry(name).apply { if (raw) { method = ZipEntry.STORED; size = b.size.toLong(); compressedSize = size; crc = CRC32().apply { update(b) }.value } }); o.write(b); o.closeEntry() }

    private fun make(l: List<File>, own: List<Int> = emptyList(), to: File = dir): List<File> = l.mapIndexed { i, f ->
        val raw = File(dir, "raw"); val out = File(to, "copy-$i.apk")
        if (i == 0) Remake.base(f, l.drop(1), raw, false, own, File(dir, "table")) else Remake.split(f, raw)
        Remake.sign(raw, out, pair.private, cert); raw.delete(); out
    }

    private fun judge(from: List<File>, to: List<File>) {
        to.forEach { f ->
            val s = run("apksigner", "verify", "--verbose", "--print-certs", "--min-sdk-version", "31", f.path)
            // The older scheme is only looked at for older Androids.
            assertTrue("v2 scheme (APK Signature Scheme v2): true" in run("apksigner", "verify", "--verbose", "--min-sdk-version", "24", "--max-sdk-version", "27", f.path))
            assertTrue(s, "v3 scheme (APK Signature Scheme v3): true" in s && "Number of signers: 1" in s && "Backchatter" in s)
            run("zipalign", "-c", "-P", "16", "4", f.path)
        }
        val config = ZipFile(to[0]).use { z -> assertEquals(ZipEntry.STORED, z.getEntry("resources.arsc").method); assertTrue(z.entries().asSequence().none { it.name.endsWith(".SF") }); z.entries().asSequence().single { it.name.endsWith("backchatter_test_copy.xml") }.name }
        val x = run("aapt2", "dump", "xmltree", "--file", config, to[0].path)
        assertTrue(x, Regex("src=\"user\".*\\s+A: overridePins=true").containsMatchIn(x) && "src=\"system\"" in x && "pin-set" !in x)
        // The manifest differs in one setting only, and that points at the new file.
        val (was, now) = listOf(from[0], to[0]).map { run("aapt2", "dump", "xmltree", "--file", "AndroidManifest.xml", it.path).lines().map { l -> l.replace(Regex(" \\(line=\\d+\\)"), "") } }
        val set = now.single { "networkSecurityConfig" in it }; val id = Regex("@0x([0-9a-f]{8})").find(set)!!.groupValues[1]
        assertEquals(was.filter { "networkSecurityConfig" !in it }, now - set)
        val res = run("aapt2", "dump", "resources", to[0].path)
        assertTrue(res, Regex("resource 0x$id xml/backchatter_test_copy\\s+\\(\\) \\(file\\) $config").containsMatchIn(res))
        // Every resource the app had is still there with the same number.
        val old = run("aapt2", "dump", "resources", from[0].path).lines().filter { "resource 0x" in it || "(file)" in it || "\"" in it }
        assertEquals(emptyList<String>(), old - res.lines().toSet())
        listOf("minSdkVersion", "targetSdkVersion", "package: name").forEach { k -> val (a, b) = listOf(from[0], to[0]).map { f -> run("aapt2", "dump", "badging", f.path).lines().firstOrNull { it.startsWith(k) } }; assertEquals(a, b) }
        // All other files are byte for byte the same.
        from.zip(to).forEach { (a, b) -> ZipFile(a).use { x1 -> ZipFile(b).use { y -> x1.entries().asSequence().filter { it.name !in setOf("AndroidManifest.xml", "resources.arsc") && !Regex("META-INF/[^/]+\\.(SF|RSA|MF|DSA|EC)").matches(it.name) && it.name != "stamp-cert-sha256" }.forEach { e -> assertEquals(e.name, e.crc, y.getEntry(e.name).crc); assertEquals(e.method, y.getEntry(e.name).method) } } } }
    }

    @Test fun withoutSettings() { val l = build(false); judge(l, make(l)) }
    @Test fun withSettings() { val l = build(true); val c = make(l, listOf(0x7f010000)); judge(l, c); assertTrue("@0x7f010000" in run("aapt2", "dump", "xmltree", "--file", "res/xml/backchatter_test_copy.xml", c[0].path)) }

    /** A copy of a copy finds its own package number taken and picks another. */
    @Test fun twice() { val c = make(build(true)); val again = File(dir, "again").apply { mkdirs() }; Remake.base(c[0], emptyList(), File(again, "raw"), true, emptyList(), File(again, "t")); val s = run("aapt2", "dump", "resources", File(again, "raw").path); assertTrue(s, "0x7e010000" in s && "0x7d010000" in s) }

    @Test fun damaged() {
        val f = File(dir, "bad.apk")
        for (b in listOf(ByteArray(0), ByteArray(50), build(false)[0].readBytes().let { it.copyOf(it.size / 2) })) { f.writeBytes(b); assertTrue(runCatching { Remake.split(f, File(dir, "x")) }.exceptionOrNull() is Cant) }
        val m = ZipFile(build(false)[0]).use { z -> z.getInputStream(z.getEntry("AndroidManifest.xml")).readBytes() }
        // Any damage gives a reason or a manifest, never a crash.
        val r = java.util.Random(1); repeat(3000) { val c = m.copyOf(); repeat(4) { c[r.nextInt(c.size)] = r.nextInt().toByte() }; runCatching { Remake.manifest(c, 0x7e010000) }.exceptionOrNull()?.let { assertTrue("$it", it is Cant) } }
        assertFalse(Remake.manifest(m, 0x7e010000).contentEquals(m))
    }

    /** TESTCOPY_FROM holds APKs, each in its own folder when split. Their copies land in TESTCOPY_TO. */
    @Test fun given() {
        val from = System.getenv("TESTCOPY_FROM"); assumeTrue(from != null)
        File(from!!).listFiles()!!.filter { it.isDirectory }.forEach { d ->
            val l = d.listFiles()!!.filter { it.extension == "apk" }.sortedBy { it.name }; val to = File(System.getenv("TESTCOPY_TO"), d.name).apply { mkdirs() }
            judge(l, make(l, to = to))
        }
    }
}
