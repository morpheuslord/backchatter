package app.backchatter.engine

/** Finds personal data in readable traffic, and hides passwords and session tokens wherever it is shown or sent. */
object Secrets {
    class Found(val kind: String, val value: String, val where: String)

    /** A secret key name, as one word or a phrase of words. camelCase, under_scores and hyphens in a key all read as word breaks. */
    private val NAME = Regex("(?i)\\b(password|passwd|pwd|pass|passcode|token|access token|refresh token|id token|secret|client secret|api key|apikey|session|sessionid|jsessionid|session id|sid|auth|otp|mpin|tpin|pin|upi pin|cvv2|cvv|cvc|pan|aadhaar|card number|account number|account no|acc no|security answer|private key|recovery code|backup code|csrf|xsrf|seed|mnemonic)\\b")
    private val CAMEL = Regex("(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])")
    /** Whether a key names a secret, reading camelCase and separators as word breaks. */
    private fun named(key: String) = NAME.containsMatchIn(CAMEL.replace(key, " ").replace('_', ' ').replace('-', ' '))

    private val HEADER = Regex("(?im)^((?:proxy-)?authorization|cookie|set-cookie|x-api-key|x-auth-token|x-csrf-token|x-access-token)(:[ \\t]*)([^\\r\\n]+)")
    /** A header-style `Name: value` line in the body whose name reads as a secret, e.g. `accessToken: ...`. */
    private val NAMED_HEADER = Regex("(?im)^([A-Za-z][A-Za-z0-9_-]{0,64}+)[ \\t]*:[ \\t]*([^\\r\\n]++)")
    /** Every key with its value, the value either a quoted string or a bare number. */
    private val JSON = Regex("(\"(?:[^\"\\\\]++|\\\\.)*+\")\\s*:\\s*(\"(?:[^\"\\\\]++|\\\\.)*+\"|-?\\d[\\d.]*+)")
    /** JSON inside an escaped JSON string, e.g. `\"otp\":\"123456\"`. Backslashes are bounded so a run of them can't slow the search. */
    private val NESTED = Regex("\\\\{1,8}\"([\\w.-]{1,64})\\\\{1,8}\"\\s*:\\s*(?:\\\\{1,8}\"([^\"\\\\]{0,8192})\\\\{1,8}\"|(-?\\d[\\d.]{0,38}))")
    /** A labelled name/value pair, e.g. `{"name":"mpin","value":"1234"}` (and the same with `"key"`). */
    private val PAIR = Regex("\"(?:name|key|id|field|type|label|param|code)\"\\s*:\\s*\"([^\"\\\\]{1,64})\"\\s*,\\s*\"(?:value|val|data|text|content|answer|input)\"\\s*:\\s*(\"(?:[^\"\\\\]++|\\\\.)*+\"|-?\\d[\\d.]{0,38})", RegexOption.IGNORE_CASE)
    /** An XML tag whose name reads as a secret, e.g. `<mpin>1234</mpin>`. */
    private val XML = Regex("<(?:\\w{1,32}:)?([\\w.-]{1,64}+)(?:\\s[^<>]{0,300})?>([^<]{1,8192})")
    private val FORM = Regex("(?:^|[?&\\s])([A-Za-z0-9_.\\[\\]-]+)=([^&\\s\"']+)", RegexOption.MULTILINE)
    private val JWT = Regex("(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,8192}+\\.[A-Za-z0-9_-]{8,8192}+\\.[A-Za-z0-9_-]{4,8192}+")
    private val HIDDEN = Regex("⟨hidden (\\d+)⟩")

    /** The text with every secret replaced by a numbered note, and the secrets in that order. */
    fun hide(text: String): Pair<String, List<String>> {
        val spans = ArrayList<IntRange>()
        HEADER.findAll(text).forEach { spans += it.groups[3]!!.range }
        NAMED_HEADER.findAll(text).forEach { m -> if (named(m.groupValues[1])) spans += m.groups[2]!!.range }
        // A quoted value keeps its quotes; a bare number is hidden whole, so it comes back without quotes.
        fun quotedOrNumber(g: MatchGroup): IntRange? {
            val r = g.range
            return if (g.value.startsWith("\"")) { if (g.value.length <= 2) null else IntRange(r.first + 1, r.last - 1) } else r
        }
        JSON.findAll(text).forEach { m ->
            if (!named(m.groupValues[1].trim('"'))) return@forEach
            quotedOrNumber(m.groups[2]!!)?.let { spans += it }
        }
        NESTED.findAll(text).forEach { m ->
            if (!named(m.groupValues[1])) return@forEach
            val str = m.groups[2]; val num = m.groups[3]
            if (str != null && str.value.isNotEmpty()) spans += str.range else if (num != null) spans += num.range
        }
        PAIR.findAll(text).forEach { m -> if (named(m.groupValues[1])) quotedOrNumber(m.groups[2]!!)?.let { spans += it } }
        FORM.findAll(text).forEach { m -> if (named(m.groupValues[1])) spans += m.groups[2]!!.range }
        XML.findAll(text).forEach { m -> if (named(m.groupValues[1])) m.groups[2]!!.takeIf { it.value.isNotBlank() }?.let { spans += it.range } }
        JWT.findAll(text).forEach { spans += it.range }
        if (spans.isEmpty()) return text to emptyList()
        spans.sortBy { it.first }
        val kept = ArrayList<String>()
        val out = StringBuilder()
        var at = 0
        for (s in spans) {
            if (s.first < at) continue
            out.append(text, at, s.first).append("⟨hidden ${kept.size + 1}⟩")
            kept += text.substring(s)
            at = s.last + 1
        }
        return out.append(text, at, text.length).toString() to kept
    }

    /** Puts the secrets back before the text is sent. */
    fun restore(text: String, kept: List<String>) = HIDDEN.replace(text) { m -> kept.getOrNull(m.groupValues[1].toInt() - 1) ?: m.value }

    internal val MAIL = Regex("(?<![A-Za-z0-9._+-])[A-Za-z0-9._+-]{1,64}(?:@|%40)[A-Za-z0-9-]{1,60}(?:\\.[A-Za-z0-9-]{2,24}){1,4}")
    private val PLACE = Regex("(?i)\"?(?:lat|latitude|geo_lat)\"?\\s*[=:]\\s*\"?(-?\\d{1,2}\\.\\d{3,})\"?[^0-9-]{1,40}?(?:lon|lng|long|longitude|geo_lon)\"?\\s*[=:]\\s*\"?(-?\\d{1,3}\\.\\d{3,})")
    private val ADS = Regex("(?i)\"?(?:gaid|aaid|adid|ad_id|advertising_id|advertisingid|idfa|rdid|google_aid|gps_adid|ifa)\"?\\s*[=:]\\s*\"?([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})")
    private val DEVICE = Regex("(?i)\"?(?:android_id|device_id|deviceid|udid|imei|serial|install_id|installation_id)\"?\\s*[=:]\\s*\"?([0-9a-zA-Z-]{8,64})")
    internal val PHONE = Regex("(?i)\"?(?:phone|mobile|msisdn|phone_number|phonenumber|tel)\"?\\s*[=:]\\s*\"?((?:\\+|%2B)?\\d[\\d -]{7,15}\\d)")
    private val WIFI = Regex("(?i)\"?(?:ssid|bssid|wifi_name)\"?\\s*[=:]\\s*\"?([^\"&,}]{2,40})")
    private val MODEL = Regex("(?i)\"?(?:device_model|devicemodel|hw_model|model_name)\"?\\s*[=:]\\s*\"?([^\"&,}]{2,40})")

    fun personal(text: String, where: String): List<Found> = buildList {
        MAIL.findAll(text).forEach { m -> if (!m.value.endsWith(".png") && !m.value.endsWith(".js")) add(Found("Email address", m.value.replace("%40", "@"), where)) }
        PLACE.findAll(text).forEach { add(Found("Location", it.groupValues[1] + ", " + it.groupValues[2], where)) }
        ADS.findAll(text).forEach { add(Found("Advertising ID", it.groupValues[1], where)) }
        DEVICE.findAll(text).forEach { add(Found("Device ID", it.groupValues[1], where)) }
        PHONE.findAll(text).forEach { add(Found("Phone number", it.groupValues[1].replace("%2B", "+"), where)) }
        WIFI.findAll(text).forEach { add(Found("Wi-Fi name", it.groupValues[1], where)) }
        MODEL.findAll(text).forEach { add(Found("Phone model", it.groupValues[1], where)) }
    }.distinctBy { it.kind to it.value }.take(40)
}
