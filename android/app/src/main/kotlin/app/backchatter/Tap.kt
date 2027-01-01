package app.backchatter

import app.backchatter.NdefCode.unhex
import org.json.JSONArray
import org.json.JSONObject

/**
 * Shapes one tag read into what is kept and sent with it: a stable id for the physical tag, the parts understood
 * ([fields]), the parts not ([unknown]), and what changed since the same tag was last read. A payment card or passport
 * is marked private upstream and carries only its kind, so none of its contents or exchange reaches here.
 */
object Tap {
    /** A stable id for the physical tag, the same across taps. A tag that makes up a new ID each time has no stable id. */
    fun id(d: Map<String, Any?>): String? = if (d["uid"] != null && d["random"] != true) Cards.key(d) else null

    /** What of a read goes to the server, in the words of its protocol: bytes in base64, and the facts by their names. */
    fun out(d: Map<String, Any?>): Map<String, Any?> {
        val o = Cards.out(d)
        if (d["private"] == true) return o
        val facts = (d["facts"] as? List<*>).orEmpty().mapNotNull { f -> (f as? List<*>)?.takeIf { it.size == 2 && it[1] != null }?.let { "${it[0]}" to "${it[1]}" } }.toMap()
        return (o - "facts" - "ndef") + listOfNotNull(
            facts.takeIf { it.isNotEmpty() }?.let { "fields" to it },
            (o["ndef"] as? String)?.let { h -> runCatching { h.unhex() }.getOrNull() }?.let { "ndef" to java.util.Base64.getEncoder().encodeToString(it) },
            unknown(d)?.let { "unknown" to listOf(it) },
        )
    }

    /** The understood contents, as json: kind, identity, decoded records, and facts, with what changed since last time. */
    fun fields(d: Map<String, Any?>, prev: Map<String, Any?>?): String {
        // A payment card or passport keeps only its kind, nothing of its identity or contents.
        if (d["private"] == true) return JSONObject().put("kind", d["kind"]).toString()
        val o = JSONObject().put("kind", d["kind"])
        (d["chip"] as? String)?.let { o.put("chip", it) }
        val id = JSONObject()
        for (k in listOf("uid", "atqa", "sak", "hist", "type")) (d[k] as? String)?.let { id.put(k, it) }
        (d["techs"] as? List<*>)?.takeIf { it.isNotEmpty() }?.let { id.put("techs", JSONArray(it.map { t -> "$t" })) }
        if (id.length() > 0) o.put("identity", id)
        (d["records"] as? List<*>)?.takeIf { it.isNotEmpty() }?.let { o.put("records", Tools.json(it)) }
        (d["facts"] as? List<*>)?.takeIf { it.isNotEmpty() }?.let { o.put("facts", Tools.json(it)) }
        changed(prev, d)?.let { o.put("changed", JSONArray(it)) }
        return o.toString()
    }

    /** What changed since the last read of the same tag: plain lines, nothing about the contents guessed. */
    fun changed(prev: Map<String, Any?>?, now: Map<String, Any?>): List<String>? {
        if (prev == null) return null
        val out = ArrayList<String>()
        if ("${prev["ndef"] ?: ""}" != "${now["ndef"] ?: ""}") out += "What it holds changed"
        if (prev["locked"] != true && now["locked"] == true) out += "It is now locked"
        if (now["random"] != true && prev["uid"] != null && prev["uid"] != now["uid"]) out += "Its ID changed"
        return out.ifEmpty { null }
    }

    /** The parts not understood or not readable, labelled, never guessed. Null when all of it was read and decoded. */
    fun unknown(d: Map<String, Any?>): String? {
        val out = ArrayList<String>()
        val mark = "${d["mark"] ?: ""}"
        mark.count { it == 'x' }.takeIf { it > 0 }?.let { out += "$it ${plural(it, "byte")} could not be read (locked or need a key)" }
        mark.count { it == '4' }.takeIf { it > 0 }?.let { out += "$it unused ${plural(it, "byte")}" }
        // A card says in its own words when its contents stay behind a key; keep that, don't invent contents.
        (d["about"] as? String)?.takeIf { s -> listOf("key", "balance", "trips", "opens only").any { it in s } }?.let { out += it }
        return out.ifEmpty { null }?.joinToString(". ")
    }

    private fun plural(n: Int, word: String) = if (n == 1) word else word + "s"
}
