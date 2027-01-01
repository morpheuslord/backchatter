package app.backchatter

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.IDN
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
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

    fun scan(c: Context, store: Store, job: Job): Outcome {
        val (net, me) = wifi(c) ?: throw Cant("Join your home Wi-Fi first")
        val cm = c.getSystemService(ConnectivityManager::class.java)
        val gate = cm.getLinkProperties(net)?.routes?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
        val names = ConcurrentHashMap<String, String>(); val offers = ConcurrentHashMap<String, MutableSet<String>>()
        val nsd = c.getSystemService(NsdManager::class.java)
        val listening = TYPES.mapNotNull { t -> discover(nsd, t, names, offers) }
        val b = me.address
        val open = ConcurrentHashMap<String, MutableSet<Int>>(); val up = ConcurrentHashMap.newKeySet<String>()
        val pool = Executors.newFixedThreadPool(96)
        val n = AtomicInteger()
        val quick = listOf(80, 443, 22, 445, 62078, 8009)
        fun knock(ip: String, port: Int, ms: Int) {
            if (job.stopped) return
            try {
                Socket().use { s -> net.bindSocket(s); s.connect(InetSocketAddress(ip, port), ms) }
                open.getOrPut(ip) { ConcurrentHashMap.newKeySet() } += port; up += ip
            } catch (e: java.net.ConnectException) { if (e.message?.contains("ECONNREFUSED") == true) up += ip } catch (_: Exception) {}
        }
        val hosts = (1..254).map { "${b[0].toInt() and 255}.${b[1].toInt() and 255}.${b[2].toInt() and 255}.$it" }.filter { it != me.hostAddress }
        for (h in hosts) pool.execute {
            quick.forEach { knock(h, it, 500) }
            if (h !in up && runCatching { InetAddress.getByName(h).isReachable(400) }.getOrDefault(false)) up += h
            job.say(mapOf("part" to n.incrementAndGet() / 254.0 * .7, "n" to up.size))
        }
        pool.shutdown(); pool.awaitTermination(60, TimeUnit.SECONDS)
        up += offers.keys
        val deep = Executors.newFixedThreadPool(96); val m = AtomicInteger(); val all = (up.size * PORTS.size).coerceAtLeast(1)
        for (h in up) for (p in PORTS.keys) deep.execute { if (p !in quick) knock(h, p, 700); m.incrementAndGet().let { if (it % 20 == 0) job.say(mapOf("part" to .7 + it * .28 / all, "n" to up.size)) } }
        deep.shutdown(); deep.awaitTermination(40, TimeUnit.SECONDS)
        listening.forEach { runCatching { nsd.stopServiceDiscovery(it) } }
        val maps = if (job.stopped) emptyList() else runCatching { Upnp.mappings(net) }.getOrDefault(emptyList())
        val now = System.currentTimeMillis()
        val home = "${gate ?: me.hostAddress}"
        val known = store.one("SELECT COUNT(*) AS n FROM seen WHERE kind = 'lan' AND key LIKE ?", "$home/%")?.get("n") as Long
        val found = ArrayList<Finding>()
        val devices = up.sortedBy { it.substringAfterLast('.').toInt() }.map { ip ->
            val ports = open[ip].orEmpty().sorted(); val kinds = offers[ip].orEmpty()
            val kind = when {
                ip == gate -> "Router"
                554 in ports || 8554 in ports || "_rtsp._tcp" in kinds -> "Camera"
                62078 in ports || "_companion-link._tcp" in kinds -> "Apple device"
                8009 in ports || "_googlecast._tcp" in kinds -> "TV or speaker"
                631 in ports || 9100 in ports || "_ipp._tcp" in kinds -> "Printer"
                445 in ports || 3389 in ports || 22 in ports -> "Computer"
                1883 in ports || "_hap._tcp" in kinds || "_matter._tcp" in kinds -> "Smart home device"
                else -> "Device"
            }
            val name = names[ip]
            // Without hardware addresses, which Android keeps to itself, a device is known by its name or its address.
            val first = Tools.saw(store, "lan", "$home/${name ?: ip}", now, null, null, mapOf("ip" to ip, "kind" to kind, "name" to name))
            val fresh = first && known > 0
            if (23 in ports) found += Finding("home:$ip:23", "stop", "${name ?: kind} accepts Telnet", "$ip sends passwords in the open. Worms look for exactly this.", "Turn Telnet off in its settings, or unplug it.")
            if (5555 in ports) found += Finding("home:$ip:5555", "stop", "${name ?: kind} can be controlled over Wi-Fi", "Android debugging is open at $ip.", "Turn off network debugging in its developer options.")
            if (fresh && kind == "Camera") found += Finding("home:$ip:cam", "stop", "New camera on your Wi-Fi", "${name ?: ip} offers live video.", "Unplug it if it isn’t yours.")
            mapOf("ip" to ip, "name" to name, "kind" to kind, "ports" to ports.map { mapOf("port" to it, "name" to PORTS[it]) }, "offers" to kinds.toList(), "new" to fresh)
        } + mapOf("ip" to me.hostAddress, "name" to "This phone", "kind" to "This phone", "ports" to emptyList<Any>(), "offers" to emptyList<Any>(), "new" to false)
        if (maps.isNotEmpty()) found += Finding("home:upnp", "wait", "Your router lets the internet in at ${maps.size} place${if (maps.size == 1) "" else "s"}", maps.joinToString(", ") { "port ${it["out"]} to ${it["to"]}" }, "Open your router’s page and turn off UPnP if you don’t know these.")
        val fresh = devices.count { it["new"] == true }
        val stop = found.any { it.state == "stop" }
        return Outcome(if (stop) "stop" else if (found.isNotEmpty() || fresh > 0) "wait" else "ok", if (stop) found.first { it.state == "stop" }.title else if (fresh > 0) "${devices.size} devices, $fresh new" else "${devices.size} devices", mapOf("devices" to devices, "maps" to maps, "gate" to gate), found)
    }

    private fun discover(nsd: NsdManager, type: String, names: MutableMap<String, String>, offers: MutableMap<String, MutableSet<String>>): NsdManager.DiscoveryListener? {
        val l = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(t: String, e: Int) = Unit
            override fun onStopDiscoveryFailed(t: String, e: Int) = Unit
            override fun onDiscoveryStarted(t: String) = Unit
            override fun onDiscoveryStopped(t: String) = Unit
            override fun onServiceLost(i: NsdServiceInfo) = Unit
            @Suppress("DEPRECATION")
            override fun onServiceFound(i: NsdServiceInfo) {
                runCatching {
                    nsd.resolveService(i, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(s: NsdServiceInfo, e: Int) = Unit
                        override fun onServiceResolved(s: NsdServiceInfo) {
                            val ip = (s.host as? Inet4Address)?.hostAddress ?: return
                            names.putIfAbsent(ip, s.attributes["fn"]?.let { String(it) } ?: s.serviceName.substringAfter('@').take(60))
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
    fun mappings(net: Network): List<Map<String, Any?>> {
        val ask = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n".toByteArray()
        var at: String? = null
        DatagramSocket().use { s ->
            net.bindSocket(s); s.soTimeout = 3000
            s.send(DatagramPacket(ask, ask.size, InetAddress.getByName("239.255.255.250"), 1900))
            val p = DatagramPacket(ByteArray(2048), 2048)
            runCatching { s.receive(p); at = Regex("(?im)^location:\\s*(\\S+)").find(String(p.data, 0, p.length))?.groupValues?.get(1) }
        }
        val page = URL(at ?: return emptyList())
        if (!InetAddress.getByName(page.host).isSiteLocalAddress) return emptyList()
        val xml = (net.openConnection(page) as HttpURLConnection).run { connectTimeout = 3000; readTimeout = 3000; inputStream.use { String(it.readNBytesMax(200_000)) } }
        val type = Regex("urn:schemas-upnp-org:service:WAN(?:IP|PPP)Connection:\\d").find(xml) ?: return emptyList()
        val path = Regex("<controlURL>([^<]+)</controlURL>").find(xml, type.range.first)?.groupValues?.get(1) ?: return emptyList()
        val control = URL(page, path)
        if (control.host != page.host) return emptyList()
        return buildList {
            for (i in 0 until 40) {
                val body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:GetGenericPortMappingEntry xmlns:u=\"${type.value}\"><NewPortMappingIndex>$i</NewPortMappingIndex></u:GetGenericPortMappingEntry></s:Body></s:Envelope>"
                val r = (net.openConnection(control) as HttpURLConnection).run {
                    connectTimeout = 3000; readTimeout = 3000; doOutput = true; requestMethod = "POST"
                    setRequestProperty("Content-Type", "text/xml"); setRequestProperty("SOAPAction", "\"${type.value}#GetGenericPortMappingEntry\"")
                    outputStream.use { it.write(body.toByteArray()) }
                    if (responseCode != 200) return@buildList
                    inputStream.use { String(it.readNBytesMax(20_000)) }
                }
                fun t(k: String) = Regex("<$k[^>]*>([^<]*)<").find(r)?.groupValues?.get(1).orEmpty()
                add(mapOf("out" to t("NewExternalPort"), "to" to t("NewInternalClient") + ":" + t("NewInternalPort"), "what" to t("NewPortMappingDescription"), "proto" to t("NewProtocol")))
            }
        }
    }
}

fun java.io.InputStream.readNBytesMax(most: Int): ByteArray { val o = java.io.ByteArrayOutputStream(); val b = ByteArray(8192); while (o.size() < most) { val n = read(b, 0, minOf(b.size, most - o.size())); if (n < 0) break; o.write(b, 0, n) }; return o.toByteArray() }

/** Where a link ends up. The pages are fetched without cookies and nothing in them is run. */
object Links {
    private val KNOWN = listOf("google.com", "youtube.com", "facebook.com", "instagram.com", "whatsapp.com", "amazon.com", "amazon.in", "apple.com", "microsoft.com", "netflix.com", "paypal.com", "linkedin.com", "twitter.com", "telegram.org", "github.com", "flipkart.com", "paytm.com", "phonepe.com", "sbi.co.in", "onlinesbi.sbi", "hdfcbank.com", "icicibank.com", "axisbank.com", "kotak.com", "irctc.co.in", "incometax.gov.in", "uidai.gov.in", "dhl.com", "fedex.com", "indiapost.gov.in", "steamcommunity.com", "binance.com", "coinbase.com")
    private val TWO = setOf("co", "com", "gov", "org", "net", "ac", "edu")
    fun site(h: String): String { val p = h.split('.'); return if (p.size > 2 && p[p.size - 2] in TWO && p.last().length == 2) p.takeLast(3).joinToString(".") else p.takeLast(2).joinToString(".") }

    /** The same letters to a hurried reader. */
    fun shape(s: String) = s.lowercase().replace("rn", "m").replace("vv", "w").replace("cl", "d").replace('0', 'o').replace('1', 'l').replace('i', 'l').replace('5', 's').replace('3', 'e').replace("-", "").map { LOOK[it] ?: it }.joinToString("")
    private val LOOK = mapOf('а' to 'a', 'е' to 'e', 'о' to 'o', 'р' to 'p', 'с' to 'c', 'у' to 'y', 'х' to 'x', 'і' to 'l', 'ӏ' to 'l', 'ԁ' to 'd', 'ѕ' to 's', 'ο' to 'o', 'α' to 'a', 'ν' to 'v', 'á' to 'a', 'à' to 'a', 'ä' to 'a', 'é' to 'e', 'è' to 'e', 'í' to 'l', 'ì' to 'l', 'ó' to 'o', 'ò' to 'o', 'ö' to 'o', 'ú' to 'u', 'ü' to 'u', 'ñ' to 'n', 'ł' to 'l')

    fun signs(u: URI): List<Pair<String, String>> = buildList {
        val h = u.host ?: run { add("stop" to "This isn’t a web address"); return@buildList }
        val shown = IDN.toUnicode(h)
        if (u.rawUserInfo != null) add("stop" to "The name before the @ is a trick. It really goes to $shown")
        if (Regex("\\d+\\.\\d+\\.\\d+\\.\\d+").matches(h) || h.startsWith("[")) add("stop" to "It goes to a number instead of a name")
        if (shown != h && shown.any { it.code > 127 } && shown.any { it in 'a'..'z' }) add("stop" to "It mixes alphabets to look like another name")
        val own = site(h)
        if (own !in KNOWN) {
            val like = KNOWN.firstOrNull { k -> shape(site(shown)) == shape(k) || shape(site(shown).substringBefore('.')) == shape(k.substringBefore('.')) && k.substringBefore('.').length > 4 }
            if (like != null) add("stop" to "It looks like $like, but isn’t")
            else KNOWN.firstOrNull { k -> k.substringBefore('.').length > 4 && h.removeSuffix(own).plus(own.substringBefore('.')).contains(k.substringBefore('.')) }?.let { add("stop" to "It uses the name ${it.substringBefore('.')}, but belongs to $own") }
        }
        if (u.scheme == "http") add("wait" to "It isn’t encrypted")
        if (h.count { it == '.' } >= 4) add("wait" to "It has a very long name")
        if (u.port != -1 && u.port != 443 && u.port != 80) add("wait" to "It uses an unusual port")
        if (u.path.orEmpty().lowercase().let { it.endsWith(".apk") || it.endsWith(".exe") || it.endsWith(".zip") || it.endsWith(".scr") }) add("wait" to "It downloads a file")
    }

    fun check(job: Job): Outcome {
        val raw = (job.args["url"] as String).trim()
        val text = Regex("(?i)https?://[^\\s\"'<>]+").find(raw)?.value ?: raw.takeIf { Regex("^[\\w.-]+\\.[a-zA-Z]{2,}(/\\S*)?$").matches(it) }?.let { "https://$it" }
            ?: return Outcome("none", "Not a web link", mapOf("url" to raw, "hops" to emptyList<Any>(), "signs" to emptyList<Any>()))
        val hops = ArrayList<Map<String, Any?>>(); val signs = LinkedHashSet<Pair<String, String>>()
        var at: URI? = runCatching { parse(text) }.getOrNull() ?: throw Cant("That link is broken")
        val first = at!!
        while (at != null && hops.size < 10 && !job.stopped) {
            val u = at; at = null
            signs += signs(u)
            val inside = runCatching { InetAddress.getAllByName(u.host).any { it.isSiteLocalAddress || it.isLoopbackAddress || it.isLinkLocalAddress } }.getOrNull()
            if (inside == null) { hops += mapOf("url" to u.toString(), "code" to 0, "note" to "No such server"); break }
            if (inside) { signs += "stop" to "It reaches into your own network"; hops += mapOf("url" to u.toString(), "code" to 0, "note" to "Not opened"); break }
            job.say(mapOf("now" to u.host, "n" to hops.size + 1))
            try {
                val k = u.toURL().openConnection() as HttpURLConnection
                k.instanceFollowRedirects = false; k.connectTimeout = 8000; k.readTimeout = 8000
                k.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36")
                val code = k.responseCode
                val cert = (k as? HttpsURLConnection)?.serverCertificates?.firstOrNull() as? java.security.cert.X509Certificate
                val age = cert?.let { (System.currentTimeMillis() - it.notBefore.time) / 86_400_000 }
                hops += mapOf("url" to u.toString(), "code" to code, "type" to k.contentType, "age" to age)
                val to = k.getHeaderField("Location")
                if (code in 300..399 && to != null) at = parse(u.resolve(to.replace(" ", "%20")).toString())
                else if (code == 200 && k.contentType?.contains("html") == true) {
                    val page = k.inputStream.use { String(it.readNBytesMax(300_000)) }
                    Regex("(?i)<meta[^>]+http-equiv=[\"']?refresh[^>]+url=([^\"'>]+)").find(page)?.let { at = parse(u.resolve(it.groupValues[1].trim()).toString()) }
                    if (Regex("(?i)<input[^>]+type=[\"']?password").containsMatchIn(page)) signs += "wait" to "The page asks for a password"
                    if (k.contentType.contains("android.package-archive")) signs += "wait" to "It downloads an app"
                }
                k.disconnect()
            } catch (e: javax.net.ssl.SSLException) { signs += "stop" to "Its certificate isn’t valid"; hops += mapOf("url" to u.toString(), "code" to 0, "note" to "Certificate isn’t valid") }
            catch (e: java.io.IOException) { hops += mapOf("url" to u.toString(), "code" to 0, "note" to "No answer") }
        }
        val end = URI(hops.last()["url"] as String)
        if (site(end.host ?: "") != site(first.host ?: "")) signs += "none" to "It ends at ${end.host}, not at ${first.host}"
        val stop = signs.any { it.first == "stop" }; val wait = signs.any { it.first == "wait" }
        return Outcome(if (stop) "stop" else if (wait) "wait" else "ok", if (stop) "Don’t open it" else if (wait) "Be careful" else "Nothing odd", mapOf("url" to first.toString(), "end" to end.toString(), "host" to end.host, "hops" to hops, "signs" to signs.map { mapOf("state" to it.first, "text" to it.second) }))
    }

    private fun parse(s: String): URI? { val u = URL(s); if (u.protocol != "http" && u.protocol != "https") return null; return URI(u.protocol, u.userInfo, IDN.toASCII(u.host), u.port, null, null, null).let { URI(it.toString() + (if (u.path.isEmpty()) "/" else u.path) + (u.query?.let { q -> "?$q" } ?: "")) } }
}
