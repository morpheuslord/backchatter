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
class Store private constructor(context: Context) :
    SQLiteOpenHelper(context, "backchatter.db", DbKey.of(context), null, 1, 1, null, null, false) {

    override fun onConfigure(db: SQLiteDatabase) { db.enableWriteAheadLogging() }

    override fun onCreate(db: SQLiteDatabase) {
        """
        CREATE TABLE app(pkg TEXT PRIMARY KEY, label TEXT, version TEXT, code INTEGER, signer TEXT, installer TEXT, sdk INTEGER, system INTEGER, seen INTEGER, removed INTEGER);
        CREATE TABLE change(pkg TEXT, at INTEGER, kind TEXT, was TEXT, now TEXT);
        CREATE INDEX change_pkg ON change(pkg, at);
        CREATE TABLE server(pkg TEXT, host TEXT, first INTEGER, last INTEGER, n INTEGER, up INTEGER, down INTEGER, PRIMARY KEY(pkg, host));
        CREATE TABLE flow(id INTEGER PRIMARY KEY, at INTEGER, ended INTEGER, pkg TEXT, proto INTEGER, ip TEXT, port INTEGER, host TEXT, up INTEGER, down INTEGER, failed INTEGER);
        CREATE INDEX flow_at ON flow(at);
        CREATE INDEX flow_pkg ON flow(pkg, at);
        CREATE TABLE capture(id INTEGER PRIMARY KEY, name TEXT, start INTEGER, ended INTEGER, pkgs TEXT, minutes INTEGER, steps TEXT, step INTEGER, step_at INTEGER, alive INTEGER, how TEXT);
        CREATE TABLE mark(capture INTEGER, at INTEGER, label TEXT);
        CREATE TABLE gap(capture INTEGER, at INTEGER, until INTEGER, why TEXT);
        CREATE TABLE usage(capture INTEGER, at INTEGER, pkg TEXT, what TEXT);
        """.split(';').map { it.trim() }.filter { it.isNotEmpty() }.forEach(db::execSQL)
    }

    override fun onUpgrade(db: SQLiteDatabase, old: Int, new: Int) = Unit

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
        run("DELETE FROM flow WHERE at < ?", old)
        for (c in all("SELECT id FROM capture WHERE ended > 0 AND ended < ?", old)) forget(c["id"] as Long)
    }

    fun forget(capture: Long) {
        for (t in listOf("mark", "gap", "usage")) run("DELETE FROM $t WHERE capture = ?", capture)
        run("DELETE FROM capture WHERE id = ?", capture)
    }

    /** Deletes connections and finished captures. App records stay. */
    fun wipe() = transact {
        run("DELETE FROM flow WHERE ended > 0")
        for (c in all("SELECT id FROM capture WHERE ended > 0")) forget(c["id"] as Long)
    }

    /** The capture that is running, or was when Android stopped the app. */
    fun running() = one("SELECT * FROM capture WHERE ended = 0 ORDER BY id DESC LIMIT 1")

    private fun Cursor.row() = (0 until columnCount).associate { i ->
        getColumnName(i) to when (getType(i)) {
            Cursor.FIELD_TYPE_NULL -> null
            Cursor.FIELD_TYPE_INTEGER -> getLong(i)
            Cursor.FIELD_TYPE_FLOAT -> getDouble(i)
            else -> getString(i)
        }
    }

    companion object {
        const val KEEP_DAYS = 7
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
