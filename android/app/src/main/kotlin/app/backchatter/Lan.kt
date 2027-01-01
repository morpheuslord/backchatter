package app.backchatter

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import app.backchatter.engine.Head
import app.backchatter.engine.Http
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.IDN
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.HttpsURLConnection

/** What is on the owner's own Wi-Fi, and which doors it has open. It only knocks; it never tries a password. */
object Lan {
    private val PORTS = linkedMapOf(
        80 to "Web page", 443 to "Web page", 8080 to "Web page", 8443 to "Web page", 53 to "Names", 22 to "SSH", 23 to "Telnet", 21 to "FTP", 139 to "Windows files", 445 to "Windows files", 548 to "Mac files",
        554 to "Live video", 8554 to "Live video", 631 to "Printer", 9100 to "Printer", 1883 to "Smart home", 8123 to "Home Assistant", 5555 to "Android debugging", 8008 to "Cast", 8009 to "Cast", 7000 to "AirPlay", 62078 to "iPhone", 3389 to "Remote desktop", 5900 to "Screen sharing", 32400 to "Plex", 5000 to "Web page", 8000 to "Web page",
    )
    private val TYPES = listOf("_http._tcp", "_ipp._tcp", "_googlecast._tcp", "_airplay._tcp", "_raop._tcp", "_smb._tcp", "_ssh._tcp", "_hap._tcp", "_matter._tcp", "_printer._tcp", "_spotify-connect._tcp", "_rtsp._tcp", "_workstation._tcp", "_companion-link._tcp", "_androidtvremote2._tcp")

    fun wifi(c: Context): Pair<Network, Inet4Address>? {
        val cm = c.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION") val n = cm.allNetworks.firstOrNull { x -> cm.getNetworkCapabilities(x)?.let { (it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || it.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) && !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) } == true } ?: return null
        val a = cm.getLinkProperties(n)?.linkAddresses?.map { it.address }?.filterIsInstance<Inet4Address>()?.firstOrNull() ?: return null
        return n to a
    }

    private fun kind(ip: String, gate: String?, ports: Collection<Int>, kinds: Collection<String>) = when {
        ip == gate -> "Router"
        554 in ports || 8554 in ports || "_rtsp._tcp" in kinds -> "Camera"
        62078 in ports || "_companion-link._tcp" in kinds -> "Apple device"
        8009 in ports || "_googlecast._tcp" in kinds -> "TV or speaker"
        631 in ports || 9100 in ports || "_ipp._tcp" in kinds -> "Printer"
        445 in ports || 3389 in ports || 22 in ports -> "Computer"
        1883 in ports || "_hap._tcp" in kinds || "_matter._tcp" in kinds -> "Smart home device"
        else -> "Device"
    }

    /**
     * Asks every address once, and shows a device as soon as it answers. Its doors and name fill in while the rest is asked.
     * After that it asks again quietly every minute, until stopped, to notice who comes and goes.
     */
    fun scan(c: Context, store: Store, job: Job): Outcome {
        val (net, me) = wifi(c) ?: throw Cant("Join your home Wi-Fi first")
        val cm = c.getSystemService(ConnectivityManager::class.java)
        val gate = cm.getLinkProperties(net)?.routes?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
        val home = "${gate ?: me.hostAddress}"; val self = me.hostAddress!!
        // Names stand under the home, and so do addresses. What was there before this run decides what counts as new.
        val was = store.all("SELECT key, data FROM seen WHERE kind = 'lan' AND key LIKE ?", "$home/%").associate { r -> (r["key"] as String).substringAfter('/') to runCatching { org.json.JSONObject(r["data"] as String).let { if (it.isNull("name")) "" else it.optString("name") } }.getOrDefault("") }
        val names: MutableMap<String, String> = ConcurrentHashMap(); val offers: MutableMap<String, MutableSet<String>> = ConcurrentHashMap()
        val open = ConcurrentHashMap<String, MutableSet<Int>>()
        /** When each device last answered. */
        val up: MutableMap<String, Long> = ConcurrentHashMap()
        val missed: MutableMap<String, Int> = ConcurrentHashMap()
        /** Those that answered a knock themselves. The others only announced something. */
        val talked = ConcurrentHashMap.newKeySet<String>()
        val events = java.util.Collections.synchronizedList(ArrayList<Map<String, Any?>>())
        val quick = listOf(80, 443, 22, 445, 62078, 8009)
        val pool = Executors.newFixedThreadPool(96); val calm = Executors.newFixedThreadPool(24)
        val asked = AtomicInteger(); val waiting = AtomicInteger(); val knocks = AtomicInteger()
        var first = true
        fun go(on: java.util.concurrent.ExecutorService, count: AtomicInteger, work: () -> Unit) { count.incrementAndGet(); try { on.execute { try { if (job.on) work() } finally { count.decrementAndGet() } } } catch (_: java.util.concurrent.RejectedExecutionException) { count.decrementAndGet() } }
        /** True when something is there, whether or not it opens. */
        fun knock(ip: String, port: Int, ms: Int): Boolean = try {
            Socket().use { s -> net.bindSocket(s); s.connect(InetSocketAddress(ip, port), ms) }
            open.getOrPut(ip) { ConcurrentHashMap.newKeySet() } += port; true
        } catch (e: java.net.ConnectException) { e.message?.contains("ECONNREFUSED") == true } catch (_: Exception) { false }
        fun name(ip: String) = names[ip] ?: was[ip]?.ifEmpty { null }
        fun called(ip: String) = name(ip) ?: kind(ip, gate, open[ip].orEmpty(), offers[ip].orEmpty()).let { if (it == "Router") it else "$it at .${ip.substringAfterLast('.')}" }
        fun event(text: String) { if (events.size < 500) events += mapOf("at" to System.currentTimeMillis(), "text" to text) }
        fun here(ip: String) {
            val before = up.put(ip, System.currentTimeMillis()); val out = missed.put(ip, 0) ?: 0
            if (before == null) {
                if (!first) event("${called(ip)} joined")
                for (p in PORTS.keys) if (p !in quick) go(pool, knocks) { knock(ip, p, 700) }
            } else if (out >= 2) event("${called(ip)} is back")
        }
        fun ask(ip: String): Boolean {
            val known = open[ip].orEmpty().toList()
            val there = if (first) quick.map { knock(ip, it, 500) }.any { it } else (known + quick).distinct().any { job.on && knock(ip, it, 400) }
            return (there || runCatching { InetAddress.getByName(ip).isReachable(400) }.getOrDefault(false)).also { if (it) talked += ip }
        }
        fun fresh(ip: String): Boolean {
            if (was.isEmpty()) return false
            // Without hardware addresses, which Android keeps to itself, a device is known by its name or its address. Names come and go between scans.
            val name = names[ip]; val had = was[ip]
            return !(name != null && name in was) && (had == null || name != null && had.isNotEmpty() && had != name)
        }
        fun devices() = up.keys.sortedBy { it.substringAfterLast('.').toInt() }.map { ip ->
            val ports = open[ip].orEmpty().sorted(); val kinds = offers[ip].orEmpty()
            mapOf("ip" to ip, "name" to names[ip], "kind" to kind(ip, gate, ports, kinds), "ports" to ports.map { mapOf("port" to it, "name" to PORTS[it]) }, "offers" to kinds.toList(), "new" to fresh(ip), "seen" to up[ip], "gone" to ((missed[ip] ?: 0) >= 2))
        } + mapOf("ip" to self, "name" to "This phone", "kind" to "This phone", "ports" to emptyList<Any>(), "offers" to emptyList<Any>(), "new" to false)
        fun worries(l: List<Map<String, Any?>>) { for (d in l) {
            val ip = d["ip"] as String; val ports = open[ip].orEmpty(); val called = d["name"] ?: d["kind"]
            if (23 in ports) job.find(store, Finding("home:$ip:23", "stop", "$called accepts Telnet", "$ip sends passwords in the open. Worms look for exactly this.", "Turn Telnet off in its settings, or unplug it."))
            if (5555 in ports) job.find(store, Finding("home:$ip:5555", "stop", "$called can be controlled over Wi-Fi", "Android debugging is open at $ip.", "Turn off network debugging in its developer options."))
            if (!first && d["new"] == true && d["kind"] == "Camera") job.find(store, Finding("home:$ip:cam", "stop", "New camera on your Wi-Fi", "${d["name"] ?: ip} offers live video.", "Unplug it if it isn’t yours."))
        } }
        val hosts = self.substringBeforeLast('.').let { p -> (1..254).map { "$p.$it" } } - self
        val nsd = c.getSystemService(NsdManager::class.java)
        val listening = TYPES.mapNotNull { t -> discover(nsd, t, names, offers) }
        // Null when the router doesn't answer that question.
        var maps: List<Map<String, Any?>>? = null; var mapped = false
        for (h in hosts) go(pool, waiting) { if (ask(h)) here(h); asked.incrementAndGet() }
        var round = 0L; val answered = ConcurrentHashMap.newKeySet<String>()
        try {
            while (job.rest(250)) {
                if (cm.getNetworkCapabilities(net) == null) { job.end("It ended because you left this Wi-Fi"); break }
                // Anyone on the network can announce any address. Only ones on this network count.
                offers.keys.filter { it !in up && it != self && it.substringBeforeLast('.') == self.substringBeforeLast('.') }.forEach(::here)
                if (first && waiting.get() == 0 && knocks.get() == 0) {
                    if (!mapped) { mapped = true; go(calm, knocks) { maps = runCatching { Upnp.mappings(net) }.getOrNull() }; continue }
                    first = false; round = System.nanoTime()
                }
                if (!first && waiting.get() == 0) {
                    if (answered.isNotEmpty() || round == 0L) {
                        // Phones sleep through a question now and then, so one miss says nothing. When nobody answers, it's this phone's own link.
                        if (answered.size > 1) for (ip in up.keys) if (ip !in answered && ip in talked) { val n = (missed[ip] ?: 0) + 1; missed[ip] = n; if (n == 2) event("${called(ip)} stopped answering") }
                        answered.clear(); round = System.nanoTime()
                    }
                    if (System.nanoTime() - round > 60_000_000_000) { round = 0; answered += self; for (h in hosts) go(calm, waiting) { if (ask(h)) { answered += h; here(h) } } }
                }
                val l = devices()
                worries(l)
                val now = when { first && waiting.get() > 0 -> "Asked ${asked.get()} of ${hosts.size} addresses"; first -> "Looking for open doors and names"; waiting.get() > 0 -> "Asking everyone again"; else -> "Watching who comes and goes" }
                job.say(mapOf("devices" to l, "gate" to gate, "n" to l.count { it["gone"] != true }, "now" to now, "events" to synchronized(events) { events.takeLast(50) }, "maps" to maps, "partial" to first, "part" to if (first) minOf(.98, asked.get() / 260.0 * .7 + if (waiting.get() == 0) .2 else 0.0) else null))
            }
        } finally { pool.shutdownNow(); calm.shutdownNow(); listening.forEach { runCatching { nsd.stopServiceDiscovery(it) } } }
        val now = System.currentTimeMillis()
        val devices = devices(); worries(devices)
        // A first look that was cut short can't tell later what is new, so it isn't remembered.
        if (!first || was.isNotEmpty()) store.transact { for (d in devices) {
            val ip = d["ip"] as String; if (ip == self) continue
            val name = names[ip]
            if (name != null) Tools.saw(store, "lan", "$home/$name", now, null, null, mapOf("ip" to ip, "kind" to d["kind"], "name" to name))
            Tools.saw(store, "lan", "$home/$ip", now, null, null, mapOf("ip" to ip, "kind" to d["kind"], "name" to name(ip)))
        } }
        maps?.takeIf { it.isNotEmpty() }?.let { m -> job.find(store, Finding("home:upnp", "wait", "Your router lets the internet in at ${m.size} place${if (m.size == 1) "" else "s"}", m.joinToString(", ") { "port ${it["out"]} to ${it["to"]}" }, "Open your router’s page and turn off UPnP if you don’t know these.")) }
        val found = job.findings.values.toList()
        val new = devices.count { it["new"] == true }
        val stop = found.firstOrNull { it.state == "stop" }
        return Outcome(if (stop != null) "stop" else if (found.isNotEmpty() || new > 0) "wait" else "ok", stop?.title ?: if (new > 0) "${devices.size} devices, $new new" else if (devices.size == 1) "Only this phone" else "${devices.size} devices", mapOf("devices" to devices, "maps" to maps, "gate" to gate, "events" to events.toList(), "partial" to first), found)
    }

    private val LATER by lazy { android.os.Handler(android.os.Looper.getMainLooper()) }

    private fun discover(nsd: NsdManager, type: String, names: MutableMap<String, String>, offers: MutableMap<String, MutableSet<String>>): NsdManager.DiscoveryListener? {
        val l = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(t: String, e: Int) = Unit
            override fun onStopDiscoveryFailed(t: String, e: Int) = Unit
            override fun onDiscoveryStarted(t: String) = Unit
            override fun onDiscoveryStopped(t: String) = Unit
            override fun onServiceLost(i: NsdServiceInfo) = Unit
            @Suppress("DEPRECATION")
            override fun onServiceFound(i: NsdServiceInfo) {
                resolve(i, 10)
            }
            /** Android looks up one name at a time and turns the others away, so they ask again. */
            @Suppress("DEPRECATION")
            fun resolve(i: NsdServiceInfo, tries: Int) {
                runCatching {
                    nsd.resolveService(i, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(s: NsdServiceInfo, e: Int) { if (e == NsdManager.FAILURE_ALREADY_ACTIVE && tries > 0) LATER.postDelayed({ resolve(i, tries - 1) }, 200L + (0..600).random()) }
                        override fun onServiceResolved(s: NsdServiceInfo) {
                            val ip = (s.host as? Inet4Address)?.hostAddress ?: return
                            names.putIfAbsent(ip, (s.attributes["fn"]?.let { String(it) } ?: s.serviceName.substringAfter('@')).filter { x -> !x.isISOControl() }.take(60).ifBlank { ip })
                            offers.getOrPut(ip) { ConcurrentHashMap.newKeySet() } += type
                        }
                    })
                }
            }
        }
        return runCatching { nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, l); l }.getOrNull()
    }
}

/** Asks the router which doors other devices made it open to the internet. */
private object Upnp {
    fun mappings(net: Network): List<Map<String, Any?>>? {
        val ask = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n".toByteArray()
        var at: String? = null; var who: String? = null
        DatagramSocket().use { s ->
            net.bindSocket(s); s.soTimeout = 3000
            s.send(DatagramPacket(ask, ask.size, InetAddress.getByName("239.255.255.250"), 1900))
            val p = DatagramPacket(ByteArray(2048), 2048)
            runCatching { s.receive(p); who = p.address.hostAddress; at = Regex("(?im)^location:\\s*(\\S+)").find(String(p.data, 0, p.length))?.groupValues?.get(1) }
        }
        val page = URL(at ?: return null)
        // A device may only speak for itself.
        if (page.protocol != "http" || page.host != who) return null
        fun talk(u: URL, method: String, heads: Map<String, String>, body: ByteArray?, most: Int) = Plain.ask(u, method, heads, body, most) { Socket().apply { net.bindSocket(this); connect(InetSocketAddress(who, if (u.port > 0) u.port else 80), 3000); soTimeout = 3000 } }
        val xml = String(talk(page, "GET", emptyMap(), null, 200_000).second)
        val type = Regex("urn:schemas-upnp-org:service:WAN(?:IP|PPP)Connection:\\d").find(xml) ?: return null
        val path = Regex("<controlURL>([^<]+)</controlURL>").find(xml, type.range.first)?.groupValues?.get(1) ?: return null
        val control = URL(page, path)
        if (control.protocol != "http" || control.host != who) return null
        return buildList {
            for (i in 0 until 40) {
                val body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:GetGenericPortMappingEntry xmlns:u=\"${type.value}\"><NewPortMappingIndex>$i</NewPortMappingIndex></u:GetGenericPortMappingEntry></s:Body></s:Envelope>"
                val (h, b) = runCatching { talk(control, "POST", mapOf("Content-Type" to "text/xml", "SOAPAction" to "\"${type.value}#GetGenericPortMappingEntry\""), body.toByteArray(), 20_000) }.getOrNull() ?: return@buildList
                if (h.status != 200) return@buildList
                val r = String(b)
                fun t(k: String) = Regex("<$k[^>]*>([^<]*)<").find(r)?.groupValues?.get(1).orEmpty().take(80)
                add(mapOf("out" to t("NewExternalPort"), "to" to t("NewInternalClient") + ":" + t("NewInternalPort"), "what" to t("NewPortMappingDescription"), "proto" to t("NewProtocol")))
            }
        }
    }
}

fun java.io.InputStream.readNBytesMax(most: Int): ByteArray { val o = java.io.ByteArrayOutputStream(); val b = ByteArray(8192); while (o.size() < most) { val n = read(b, 0, minOf(b.size, most - o.size())); if (n < 0) break; o.write(b, 0, n) }; return o.toByteArray() }

/** One request without encryption. The rest of the app may not send any, so this is done by hand. */
internal object Plain {
    private class Enough : java.io.IOException()
    fun ask(u: URL, method: String, heads: Map<String, String>, body: ByteArray?, most: Int, open: () -> Socket): Pair<Head, ByteArray> = open().use { s ->
        within(15_000, s::close) {
            val path = (u.path.ifEmpty { "/" } + (u.query?.let { "?$it" } ?: "")).replace(Regex("[\\s]"), "%20")
            val lines = mapOf("Host" to u.host + if (u.port > 0 && u.port != 80) ":${u.port}" else "", "Connection" to "close", "Accept" to "*/*") + heads + if (body == null) emptyMap() else mapOf("Content-Length" to "${body.size}")
            s.getOutputStream().apply { write("$method $path HTTP/1.1\r\n${lines.entries.joinToString("") { (k, v) -> "$k: $v\r\n" }}\r\n".toByteArray()); body?.let(::write); flush() }
            val i = s.getInputStream().buffered()
            val h = Http.head(i) ?: throw java.io.IOException("No answer")
            val o = java.io.ByteArrayOutputStream()
            try { Http.copy(Http.responseBody(h, method), h, i, null) { b, n -> o.write(b, 0, minOf(n, most - o.size())); if (o.size() >= most) throw Enough() } } catch (_: Enough) {} catch (_: java.io.EOFException) {} catch (_: NumberFormatException) {}
            h to o.toByteArray()
        }
    }

    /** Ends work that a slow server would drag out. */
    fun <T> within(ms: Long, end: () -> Unit, work: () -> T): T {
        val t = java.util.Timer(true).apply { schedule(object : java.util.TimerTask() { override fun run() { runCatching(end) } }, ms) }
        try { return work() } finally { t.cancel() }
    }
}

/** Where a link ends up. The pages are fetched without cookies and nothing in them is run. */
object Links {
    private val KNOWN = listOf("google.com", "youtube.com", "facebook.com", "instagram.com", "whatsapp.com", "amazon.com", "amazon.in", "apple.com", "microsoft.com", "netflix.com", "paypal.com", "linkedin.com", "twitter.com", "telegram.org", "github.com", "flipkart.com", "paytm.com", "phonepe.com", "sbi.co.in", "onlinesbi.sbi", "sbi.bank.in", "hdfcbank.com", "hdfc.bank.in", "icicibank.com", "icici.bank.in", "axisbank.com", "axis.bank.in", "kotak.com", "kotak.bank.in", "irctc.co.in", "incometax.gov.in", "uidai.gov.in", "dhl.com", "fedex.com", "indiapost.gov.in", "steamcommunity.com", "binance.com", "coinbase.com")
    /** Other addresses that belong to the same companies. */
    private val THEIRS = setOf("googleapis.com", "googleusercontent.com", "googleblog.com", "googlesource.com", "withgoogle.com", "google.dev", "github.io", "github.dev", "github.blog", "githubusercontent.com", "githubassets.com", "amazonaws.com", "microsoftonline.com", "paypalobjects.com", "paypal.me", "youtube-nocookie.com", "youtubekids.com", "facebookmail.com", "instagram.net", "apple.news", "about.google", "amazon.jobs", "amazon.science")
    private val TWO = setOf("co", "com", "gov", "org", "net", "ac", "edu", "bank", "fin", "nic", "res")
    /** Country endings that anyone can take cheaply, so they don't speak for a name. */
    private val CHEAP = setOf("tk", "ml", "ga", "cf", "gq", "cc", "ws", "pw", "su", "to")
    fun site(h: String): String { val p = h.split('.'); return if (p.size > 2 && p[p.size - 2] in TWO && p.last().length == 2) p.takeLast(3).joinToString(".") else p.takeLast(2).joinToString(".") }
    private fun name(site: String) = site.substringBefore('.')

    /** The same letters to a hurried reader. */
    fun shape(s: String) = s.lowercase().replace("rn", "m").replace("vv", "w").replace("cl", "d").replace('0', 'o').replace('1', 'l').replace('i', 'l').replace('5', 's').replace('3', 'e').replace("-", "").map { LOOK[it] ?: it }.joinToString("")
    private val LOOK = mapOf('а' to 'a', 'е' to 'e', 'о' to 'o', 'р' to 'p', 'с' to 'c', 'у' to 'y', 'х' to 'x', 'і' to 'l', 'ӏ' to 'l', 'ԁ' to 'd', 'ѕ' to 's', 'ο' to 'o', 'α' to 'a', 'ν' to 'v', 'á' to 'a', 'à' to 'a', 'ä' to 'a', 'é' to 'e', 'è' to 'e', 'í' to 'l', 'ì' to 'l', 'ı' to 'l', 'ó' to 'o', 'ò' to 'o', 'ö' to 'o', 'ú' to 'u', 'ü' to 'u', 'ñ' to 'n', 'ł' to 'l')

    /** Letters of two alphabets in one part of a name. */
    private fun mixed(h: String) = h.split('.').any { p -> p.filter { it.isLetter() }.map { Character.UnicodeScript.of(it.code) }.toSet().let { Character.UnicodeScript.LATIN in it && (Character.UnicodeScript.CYRILLIC in it || Character.UnicodeScript.GREEK in it || Character.UnicodeScript.ARMENIAN in it || Character.UnicodeScript.CHEROKEE in it) } }

    /** The name a site borrows from a well-known one, and how bad that is. Null when it's fine. */
    private fun borrowed(h: String, shown: String): Pair<String, String>? {
        val own = site(h); val seen = site(shown)
        if (own in KNOWN || own in THEIRS) return null
        KNOWN.firstOrNull { k -> ".$k." in "." + h.removeSuffix(own) }?.let { return "stop" to "It starts like $it, but belongs to $own" }
        for (k in KNOWN) {
            val n = name(k)
            if (name(seen) == n) { if (n.length < 5 || seen.substringAfterLast('.').let { it.length == 2 && it !in CHEAP }) return null; return "wait" to "It uses the name $n with the ending .${seen.substringAfter('.')}" }
        }
        KNOWN.firstOrNull { k -> shape(seen) == shape(k) || name(k).length > 4 && shape(name(seen)) == shape(name(k)) }?.let { return "stop" to "It looks like $it, but isn’t" }
        val words = name(seen).split('-').map(::shape)
        KNOWN.firstOrNull { k -> name(k).length > 4 && words.size > 1 && shape(name(k)) in words }?.let { return "stop" to "It uses the name ${name(it)}, but belongs to $own" }
        KNOWN.firstOrNull { k -> name(k).length > 5 && name(k) in name(seen) || name(k).length > 4 && name(k) in h.removeSuffix(own).split('.', '-') }?.let { return "wait" to "It uses the name ${name(it)}, but belongs to $own" }
        return null
    }

    fun signs(u: URI): List<Pair<String, String>> = buildList {
        val h = u.host?.lowercase()?.trimEnd('.') ?: run { add("stop" to "This isn’t a web address"); return@buildList }
        val shown = runCatching { IDN.toUnicode(h, IDN.ALLOW_UNASSIGNED) }.getOrDefault(h)
        if (u.rawUserInfo != null) add("stop" to "The name before the @ is a trick. It really goes to $shown")
        val number = Regex("[0-9.]+|0x[0-9a-f.x]+").matches(h) || h.startsWith("[")
        if (number) add("stop" to "It goes to a number instead of a name")
        if (mixed(shown)) add("stop" to "It mixes alphabets to look like another name")
        if (!number) borrowed(h, shown)?.let(::add)
        if (u.scheme == "http") add("wait" to "It isn’t encrypted")
        if (h.count { it == '.' } >= 4 && !number) add("wait" to "It has a very long name")
        if (u.port != -1 && u.port != 443 && u.port != 80) add("wait" to "It uses an unusual port")
        if (u.path.orEmpty().lowercase().let { it.endsWith(".apk") || it.endsWith(".exe") || it.endsWith(".zip") || it.endsWith(".scr") }) add("wait" to "It downloads a file")
    }

    private fun inside(a: InetAddress) = a.isSiteLocalAddress || a.isLoopbackAddress || a.isLinkLocalAddress || a.isAnyLocalAddress || a.isMulticastAddress || a.address.let { it.size == 16 && it[0].toInt() and 0xfe == 0xfc || it.size == 4 && it[0].toInt() == 100 && it[1].toInt() and 0xc0 == 64 }

    private class Page(val code: Int, val type: String, val to: String?, val text: String)
    private const val AGENT = "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36"

    private fun open(u: URI, at: InetAddress): Page {
        if (u.scheme == "http") {
            val (h, b) = Plain.ask(u.toURL(), "GET", mapOf("User-Agent" to AGENT), null, 300_000) { Socket().apply { connect(InetSocketAddress(at, if (u.port > 0) u.port else 80), 8000); soTimeout = 8000 } }
            return Page(h.status, h["Content-Type"].orEmpty(), h["Location"], String(b))
        }
        val k = u.toURL().openConnection() as HttpsURLConnection
        return Plain.within(20_000, k::disconnect) {
            try {
                k.instanceFollowRedirects = false; k.connectTimeout = 8000; k.readTimeout = 8000; k.setRequestProperty("User-Agent", AGENT)
                val code = k.responseCode; val type = k.contentType.orEmpty()
                Page(code, type, k.getHeaderField("Location"), if (code == 200 && "html" in type) k.inputStream.use { String(it.readNBytesMax(300_000)) } else "")
            } finally { k.disconnect() }
        }
    }

    fun check(job: Job): Outcome {
        val raw = (job.args["url"] as? String).orEmpty().trim().take(4096)
        val text = Regex("(?i)https?://[^\\s\"'<>]+").find(raw)?.value ?: raw.takeIf { Regex("^[\\w.-]+\\.[\\p{L}]{2,}(/\\S*)?$").matches(it) }?.let { "https://$it" }
            ?: return Outcome("none", "Not a web link", mapOf("url" to raw, "hops" to emptyList<Any>(), "signs" to emptyList<Any>()))
        val hops = ArrayList<Map<String, Any?>>(); val signs = LinkedHashSet<Pair<String, String>>()
        var at: URI? = runCatching { parse(text) }.getOrNull() ?: throw Cant("That link is broken")
        val first = at!!
        while (at != null && !job.stopped) {
            val u = at; at = null
            if (hops.size == 10) { signs += "wait" to "It keeps passing you on. This stopped after 10 steps"; break }
            signs += signs(u)
            fun hop(code: Int, note: String?, type: String? = null) { hops += mapOf("url" to u.toString(), "code" to code, "note" to note, "type" to type) }
            val ips = runCatching { InetAddress.getAllByName(u.host) }.getOrNull()
            if (ips.isNullOrEmpty()) { hop(0, "No such server"); break }
            if (ips.any(::inside)) { signs += "stop" to "It reaches into your own network"; hop(0, "Not opened"); break }
            job.say(mapOf("now" to "Opening ${u.host}", "n" to null, "hops" to hops.toList()))
            try {
                val p = open(u, ips[0])
                hop(p.code, null, p.type.take(80))
                if ("android.package-archive" in p.type) signs += "wait" to "It downloads an app"
                if (Regex("(?i)<input[^>]{0,500}type=[\"']?password").containsMatchIn(p.text)) signs += "wait" to "The page asks for a password"
                val to = if (p.code in 300..399) p.to else Regex("(?i)<meta[^>]{1,200}http-equiv=[\"']?refresh[^>]{1,200}url=[\"']?([^\"'>]+)").find(p.text)?.groupValues?.get(1)?.trim()
                if (to != null) at = next(u, to).also { if (it == null) signs += "wait" to if (Regex("(?i)^(?!https?:)[a-z][a-z0-9+.-]*:.*").matches(to)) "It wants to open an app on your phone" else "It passes you on to a broken address" }
            } catch (_: javax.net.ssl.SSLException) { signs += "stop" to "Its certificate isn’t valid"; hop(0, "Certificate isn’t valid") }
            catch (_: java.io.IOException) { hop(0, "No answer") }
        }
        if (hops.isEmpty() || job.stopped) throw Cant("Stopped before it finished")
        val end = URI(hops.last()["url"] as String)
        if (site(end.host) != site(first.host)) signs += "none" to "It ends at ${end.host}, not at ${first.host}"
        val stop = signs.any { it.first == "stop" }; val wait = signs.any { it.first == "wait" }; val reached = hops.last()["code"] != 0
        return Outcome(if (stop) "stop" else if (wait) "wait" else if (reached) "ok" else "none", if (stop) "Don’t open it" else if (wait) "Be careful" else if (reached) "Nothing odd" else hops.last()["note"] as String, mapOf("url" to first.toString(), "end" to end.toString(), "host" to end.host, "hops" to hops, "signs" to signs.map { mapOf("state" to it.first, "text" to it.second) }))
    }

    private fun next(from: URI, to: String) = runCatching { parse(URL(from.toURL(), to.take(4096)).toString()) }.getOrNull()

    /** Reads a link the way a browser does: a backslash counts as a slash, and odd characters are written out. Null when it isn't a web link. */
    internal fun parse(s: String): URI? {
        val cut = s.indexOfFirst { it == '?' || it == '#' }.let { if (it < 0) s.length else it }
        val u = URL(s.take(cut).replace('\\', '/') + s.drop(cut))
        if (u.protocol != "http" && u.protocol != "https") return null
        fun clean(x: String) = buildString { for (b in x.toByteArray()) { val c = (b.toInt() and 255).toChar(); if (c.code in 33..126 && c !in "\"<>\\^`{|}[]") append(c) else append("%%%02X".format(c.code)) } }.replace(Regex("%(?![0-9a-fA-F]{2})"), "%25")
        val host = IDN.toASCII(u.host, IDN.ALLOW_UNASSIGNED).lowercase().trimEnd('.')
        if (host.isEmpty()) return null
        return URI("${u.protocol}://${u.userInfo?.let { clean(it).replace("/", "%2F") + "@" } ?: ""}$host${if (u.port > 0) ":${u.port}" else ""}${clean(u.path).ifEmpty { "/" }}${u.query?.let { "?" + clean(it) } ?: ""}").takeIf { it.host != null }
    }
}
