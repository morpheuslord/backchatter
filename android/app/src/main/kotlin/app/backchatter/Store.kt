package app.backchatter

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import net.zetetic.database.sqlcipher.SQLiteDatabase
import net.zetetic.database.sqlcipher.SQLiteOpenHelper
import org.json.JSONArray
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Everything Backchatter remembers, encrypted with a key that never leaves the phone's secure hardware.
 * App records stay until the owner deletes them. Connections clear after [KEEP_DAYS].
 */
class Store private constructor(private val context: Context) :
    SQLiteOpenHelper(context, "backchatter.db", DbKey.of(context), null, VERSION, 1, null, null, false) {

    override fun onConfigure(db: SQLiteDatabase) { db.enableWriteAheadLogging() }

    override fun onCreate(db: SQLiteDatabase) = TABLES.forEach(db::execSQL)

    /** Adds the tables and columns that are new in this version. Nothing recorded is touched. */
    override fun onUpgrade(db: SQLiteDatabase, old: Int, new: Int) {
        grow(db::execSQL) { table -> db.rawQuery("PRAGMA table_info($table)").use { c -> buildSet { while (c.moveToNext()) add(c.getString(1)) } } }
    }

    fun all(sql: String, vararg args: Any?): List<Map<String, Any?>> =
        readableDatabase.rawQuery(sql, *args).use { c -> buildList { while (c.moveToNext()) add(c.row()) } }

    fun one(sql: String, vararg args: Any?) = all(sql, *args).firstOrNull()
    fun run(sql: String, vararg args: Any?) = writableDatabase.execSQL(sql, args)

    fun put(table: String, vararg values: Pair<String, Any?>): Long = writableDatabase.insertWithOnConflict(
        table, null,
        ContentValues().apply {
            for ((k, v) in values) when (v) {
                null -> putNull(k)
                is Long -> put(k, v)
                is Int -> put(k, v)
                is Double -> put(k, v)
                is ByteArray -> put(k, v)
                is Boolean -> put(k, if (v) 1 else 0)
                else -> put(k, v.toString())
            }
        },
        SQLiteDatabase.CONFLICT_REPLACE,
    )

    fun transact(work: () -> Unit) {
        val db = writableDatabase
        db.beginTransaction()
        try { work(); db.setTransactionSuccessful() } finally { db.endTransaction() }
    }

    fun clean(now: Long) = transact {
        val old = now - KEEP_DAYS * 86_400_000L
        for (t in listOf("flow", "http", "personal", "rulelog")) run("DELETE FROM $t WHERE at < ?", old)
        run("DELETE FROM step WHERE flow = 'decrypt' AND at < ?", old)
        run("DELETE FROM step WHERE flow != 'decrypt' AND at < ?", now - 90 * 86_400_000L)
        fade({ sql, before -> run(sql, before) }, now)
        // Bluetooth readings sent over time are other people's devices too, so one day like the rest of Bluetooth.
        run("DELETE FROM ble_seen WHERE at < ?", now - 86_400_000L)
        // The copy waiting in the outbox to reach the server expires with it, even if the server was never reachable.
        run("DELETE FROM outbox WHERE kind IN ('ble', 'refused:ble') AND at < ?", now - 86_400_000L)
        // Networks you joined are connection history, like flows.
        run("DELETE FROM wifi_link WHERE left > 0 AND left < ?", now - 90 * 86_400_000L)
        // Offline packets live at most seven days, whether or not the server ever took them.
        run("DELETE FROM packet WHERE us < ?", (now - KEEP_DAYS * 86_400_000L) * 1000)
        Packets.CLEAN.forEach { run(it) }
        for (t in listOf("run", "visit", "notice", "nfcitem")) run("DELETE FROM $t WHERE at < ?", now - 90 * 86_400_000L)
        run("DELETE FROM nfcrec WHERE ended > 0 AND ended < ? AND id NOT IN (SELECT rec FROM nfcitem)", now - 90 * 86_400_000L)
        // A Bluetooth run holds the devices it saw, so it goes with them.
        run("DELETE FROM run WHERE tool = 'ble' AND at < ?", now - 86_400_000L)
        run("DELETE FROM finding WHERE tool = 'ble' AND last < ?", now - 86_400_000L)
        for (c in all("SELECT id FROM capture WHERE ended > 0 AND ended < ?", old)) forget(c["id"] as Long)
    }

    fun forget(capture: Long) {
        for (t in listOf("mark", "gap", "usage")) run("DELETE FROM $t WHERE capture = ?", capture)
        run("DELETE FROM capture WHERE id = ?", capture)
        Tape.drop(context, capture)
    }

    /** Deletes connections and finished captures. App records stay. */
    fun wipe() = transact {
        run("DELETE FROM flow WHERE ended > 0")
        for (t in listOf("http", "personal")) run("DELETE FROM $t")
        run("DELETE FROM step WHERE flow = 'decrypt'")
        for (c in all("SELECT id FROM capture WHERE ended > 0")) forget(c["id"] as Long)
    }

    /** Deletes what the tools found and where. The tag library stays. */
    fun wipeTools() = transact { for (t in listOf("run", "finding", "seen", "place", "visit", "notice", "nfcitem", "nfcrec")) run("DELETE FROM $t"); run("DELETE FROM step WHERE flow != 'decrypt'") }

    /** The capture that is running, or was when Android stopped the app. */
    fun running() = one("SELECT * FROM capture WHERE ended = 0 ORDER BY id DESC LIMIT 1")

    private fun Cursor.row() = (0 until columnCount).associate { i ->
        getColumnName(i) to when (getType(i)) {
            Cursor.FIELD_TYPE_NULL -> null
            Cursor.FIELD_TYPE_INTEGER -> getLong(i)
            Cursor.FIELD_TYPE_FLOAT -> getDouble(i)
            Cursor.FIELD_TYPE_BLOB -> getBlob(i)
            else -> getString(i)
        }
    }

    companion object {
        const val KEEP_DAYS = 7
        /** Towers, neighbours and networks, and where they were heard, stay about three months. */
        const val RADIO_DAYS = 90

        /** Brings an older database to [TABLES]: [run] changes it, [columns] tells which columns a table has. */
        internal fun grow(run: (String) -> Unit, columns: (String) -> Set<String>) {
            for (sql in TABLES) {
                run(sql.replace("CREATE TABLE ", "CREATE TABLE IF NOT EXISTS ").replace("CREATE INDEX ", "CREATE INDEX IF NOT EXISTS "))
                val (table, list) = Regex("CREATE TABLE (\\w+)\\((.+)\\)").matchEntire(sql)?.destructured ?: continue
                val have = columns(table)
                list.substringBefore(", PRIMARY KEY(").split(", ").filter { it.substringBefore(' ') !in have }.forEach { run("ALTER TABLE $table ADD COLUMN $it") }
            }
        }

        /** Forgets radio readings that are too old. Bluetooth is mostly other people's devices, so one day. */
        internal fun fade(run: (String, Long) -> Unit, now: Long) {
            run("DELETE FROM seen WHERE last < ?", now - RADIO_DAYS * 86_400_000L)
            run("DELETE FROM seen WHERE kind = 'ble' AND last < ?", now - 86_400_000L)
            run("DELETE FROM place WHERE at < ?", now - RADIO_DAYS * 86_400_000L)
            run("DELETE FROM place WHERE kind = 'ble' AND at < ?", now - 86_400_000L)
        }

        /**
         * Goes up whenever [TABLES] changes. Raised 8 -> 9 to add flow.state (the decrypt disposition of a connection).
         * Raised 9 -> 10 to add the packet offline store (packet, pflow), ble_seen, wifi_link, the nfc read columns
         * (tag, fields, unknown, steps on nfcitem) and flow.link.
         * Raised 10 -> 11 to add pseq.lost: packets dropped for a run but not yet reported to the server, so the gap
         * survives a restart. onUpgrade adds the column (default null; readers and writers treat null as 0).
         * Raised 11 -> 12 to add place.ta: the timing advance a tower gave at that place, which tells how far off it was
         * from there. Null for other kinds, for towers that give none, and for places kept before.
         */
        private const val VERSION = 12
        /**
         * Every table Backchatter keeps. The ones the live-server work added, for feature code to write:
         *  - ble_seen: one row each time a Bluetooth device is noticed. address, name, dbm (signal), tx (advertised
         *    power), company (the 16-bit maker id), type (what it looks like), own (1 when it is the owner's), tag
         *    (what kind of tracker, or null), raw (the whole advert as standard base64), fields (parsed advert as
         *    json), unknown (advert parts not understood, json or text), place (json {lat,lon} or null), at (ms). Kept
         *    one day from `at`, on the phone and on the server.
         *  - wifi_link: one row per spell joined to a network. id, rev (bumped when `left`/`signal` change so the server
         *    replaces it), ssid, bssid, security, channel, joined (ms), left (ms, 0 while still joined), why (how it
         *    ended), signal (json list of [ms, dbm] over time), place (json {lat,lon} or null).
         *  - flow.link: the wifi_link id a connection ran over, or the text "mobile".
         *  - nfcitem extra columns for a read: tag (the stable tag id), fields (parsed json), unknown (text), steps
         *    (json list of what the read did).
         *  - packet / pflow: the offline store for captured network packets, see [Packets]. packet holds one captured
         *    packet: run (the uuid of the VPN spell), seq (the message number it was batched into), flow (the flow
         *    uuid), us (microsecond time), len (real length), kept (bytes actually kept), bytes (from the IP header
         *    on), ok (1 once the server confirmed it). pflow holds a run's flows: run, n (the number used in the binary
         *    layout), id (flow uuid), app, host, announced (1 once listed to the server with its host). pseq keeps the
         *    last message number handed out for a run, so numbers keep rising even after confirmed packets are deleted,
         *    and lost (packets dropped for the run, by overload or trimming, not yet carried to the server).
         */
        internal val TABLES = """
        CREATE TABLE app(pkg TEXT PRIMARY KEY, label TEXT, version TEXT, code INTEGER, signer TEXT, installer TEXT, sdk INTEGER, system INTEGER, seen INTEGER, removed INTEGER);
        CREATE TABLE change(pkg TEXT, at INTEGER, kind TEXT, was TEXT, now TEXT);
        CREATE INDEX change_pkg ON change(pkg, at);
        CREATE TABLE server(pkg TEXT, host TEXT, first INTEGER, last INTEGER, n INTEGER, up INTEGER, down INTEGER, PRIMARY KEY(pkg, host));
        CREATE TABLE flow(id INTEGER PRIMARY KEY, at INTEGER, ended INTEGER, pkg TEXT, proto INTEGER, ip TEXT, port INTEGER, host TEXT, up INTEGER, down INTEGER, failed INTEGER, blocked INTEGER, state TEXT, link TEXT);
        CREATE INDEX flow_at ON flow(at);
        CREATE INDEX flow_pkg ON flow(pkg, at);
        CREATE TABLE capture(id INTEGER PRIMARY KEY, name TEXT, start INTEGER, ended INTEGER, pkgs TEXT, minutes INTEGER, steps TEXT, step INTEGER, step_at INTEGER, alive INTEGER, how TEXT, packets INTEGER);
        CREATE TABLE mark(capture INTEGER, at INTEGER, label TEXT);
        CREATE TABLE gap(capture INTEGER, at INTEGER, until INTEGER, why TEXT);
        CREATE TABLE http(id INTEGER PRIMARY KEY, at INTEGER, pkg TEXT, host TEXT, port INTEGER, secure INTEGER, method TEXT, path TEXT, status INTEGER, type TEXT, up INTEGER, down INTEGER, ms INTEGER, note TEXT, qh TEXT, qb BLOB, rh TEXT, rb BLOB);
        CREATE INDEX http_at ON http(at);
        CREATE TABLE personal(http INTEGER, at INTEGER, pkg TEXT, host TEXT, kind TEXT, value TEXT, place TEXT);
        CREATE INDEX personal_http ON personal(http);
        CREATE TABLE rule(pkg TEXT PRIMARY KEY, mode TEXT, at INTEGER, until INTEGER);
        CREATE TABLE rulelog(at INTEGER, pkg TEXT, was TEXT, now TEXT);
        CREATE TABLE run(id INTEGER PRIMARY KEY, tool TEXT, at INTEGER, state TEXT, result TEXT, data TEXT);
        CREATE INDEX run_tool ON run(tool, at);
        CREATE TABLE finding(key TEXT PRIMARY KEY, tool TEXT, first INTEGER, last INTEGER, state TEXT, title TEXT, detail TEXT, advice TEXT, settled TEXT);
        CREATE TABLE seen(kind TEXT, key TEXT, first INTEGER, last INTEGER, n INTEGER, lat REAL, lon REAL, data TEXT, PRIMARY KEY(kind, key));
        CREATE TABLE place(kind TEXT, key TEXT, at INTEGER, lat REAL, lon REAL, level INTEGER, ta INTEGER);
        CREATE INDEX place_key ON place(kind, key, at);
        CREATE TABLE tag(id TEXT PRIMARY KEY, name TEXT, type TEXT, ndef BLOB, uid TEXT, made INTEGER, changed INTEGER, rev INTEGER, lock INTEGER, written INTEGER);
        CREATE TABLE nfcrec(id INTEGER PRIMARY KEY, name TEXT, start INTEGER, ended INTEGER);
        CREATE TABLE nfcitem(id INTEGER PRIMARY KEY, rec INTEGER, key TEXT, first INTEGER, at INTEGER, n INTEGER, how TEXT, title TEXT, sub TEXT, run INTEGER, data TEXT, tag TEXT, fields TEXT, unknown TEXT, steps TEXT);
        CREATE INDEX nfcitem_key ON nfcitem(rec, key);
        CREATE TABLE outbox(id TEXT PRIMARY KEY, kind TEXT, at INTEGER, json TEXT, state INTEGER);
        CREATE TABLE visit(at INTEGER, tool TEXT, who TEXT, what TEXT, said TEXT);
        CREATE TABLE notice(at INTEGER, pkg TEXT, loud INTEGER);
        CREATE INDEX notice_at ON notice(at);
        CREATE TABLE cert(host TEXT PRIMARY KEY, port INTEGER, first INTEGER, at INTEGER, sent INTEGER, chain TEXT, trusted INTEGER, why TEXT, was TEXT, changed INTEGER);
        CREATE TABLE testcopy(pkg TEXT PRIMARY KEY, label TEXT, at INTEGER, version TEXT, signer TEXT, used INTEGER);
        CREATE TABLE clone(pkg TEXT PRIMARY KEY, clonePkg TEXT, label TEXT, at INTEGER, version TEXT, used INTEGER);
        CREATE TABLE usage(capture INTEGER, at INTEGER, pkg TEXT, what TEXT);
        CREATE TABLE step(id INTEGER PRIMARY KEY, flow TEXT, pkg TEXT, at INTEGER, run INTEGER, job TEXT, word TEXT, detail TEXT);
        CREATE INDEX step_flow ON step(flow, pkg, id);
        CREATE TABLE ble_seen(id INTEGER PRIMARY KEY, address TEXT, name TEXT, dbm INTEGER, tx INTEGER, company INTEGER, type TEXT, own INTEGER, tag TEXT, raw TEXT, fields TEXT, unknown TEXT, place TEXT, at INTEGER);
        CREATE INDEX ble_seen_at ON ble_seen(at);
        CREATE TABLE wifi_link(id INTEGER PRIMARY KEY, rev INTEGER, ssid TEXT, bssid TEXT, security TEXT, channel INTEGER, joined INTEGER, left INTEGER, why TEXT, signal TEXT, place TEXT);
        CREATE INDEX wifi_link_joined ON wifi_link(joined);
        CREATE TABLE packet(id INTEGER PRIMARY KEY AUTOINCREMENT, run TEXT, seq INTEGER, flow TEXT, us INTEGER, len INTEGER, kept INTEGER, bytes BLOB, ok INTEGER);
        CREATE INDEX packet_run ON packet(run, seq);
        CREATE TABLE pflow(run TEXT, n INTEGER, id TEXT, app TEXT, host TEXT, announced INTEGER, PRIMARY KEY(run, n));
        CREATE TABLE pseq(run TEXT PRIMARY KEY, seq INTEGER, lost INTEGER);
        """.split(';').map { it.trim() }.filter { it.isNotEmpty() }
        @Volatile private var it: Store? = null

        fun of(c: Context): Store = it ?: synchronized(this) {
            it ?: run {
                System.loadLibrary("sqlcipher")
                Store(c.applicationContext).also { s -> it = s }
            }
        }

        fun strings(json: String?): List<String>? = json?.let { j -> JSONArray(j).let { a -> List(a.length(), a::getString) } }
    }
}

/** A random database password, itself locked with a key in the Android Keystore. */
private object DbKey {
    private const val ALIAS = "backchatter.db"

    fun of(c: Context): ByteArray {
        val prefs = c.getSharedPreferences("key", Context.MODE_PRIVATE)
        prefs.getString("db", null)?.let { saved ->
            val b = Base64.decode(saved, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, master(), GCMParameterSpec(128, b, 0, 12))
            return cipher.doFinal(b, 12, b.size - 12)
        }
        val key = ByteArray(32).also(SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, master())
        val saved = prefs.edit().putString("db", Base64.encodeToString(cipher.iv + cipher.doFinal(key), Base64.NO_WRAP)).commit()
        check(saved) { "The database key couldn't be saved" }
        return key
    }

    private fun master(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256).build(),
            )
            generateKey()
        }
    }
}
