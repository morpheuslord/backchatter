package app.backchatter

import android.app.AppOpsManager
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Process

/** Which app was on the screen, from Android's usage access. Empty until the owner grants it. */
object Use {
    fun allowed(c: Context) = c.getSystemService(AppOpsManager::class.java)
        .unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), c.packageName) == AppOpsManager.MODE_ALLOWED

    fun between(c: Context, from: Long, to: Long): List<Triple<Long, String, String>> {
        if (!allowed(c)) return emptyList()
        val events = c.getSystemService(UsageStatsManager::class.java).queryEvents(from, to) ?: return emptyList()
        val e = UsageEvents.Event()
        return buildList {
            while (events.getNextEvent(e)) when (e.eventType) {
                UsageEvents.Event.ACTIVITY_RESUMED -> add(Triple(e.timeStamp, e.packageName, "open"))
                UsageEvents.Event.ACTIVITY_PAUSED -> add(Triple(e.timeStamp, e.packageName, "close"))
                UsageEvents.Event.SCREEN_NON_INTERACTIVE -> add(Triple(e.timeStamp, "", "off"))
                UsageEvents.Event.SCREEN_INTERACTIVE -> add(Triple(e.timeStamp, "", "on"))
            }
        }
    }

    private var since = 0L
    /** The app that came to the front since the last look, or null when nothing changed. */
    fun front(c: Context, now: Long): String? {
        val from = if (since == 0L) now - 3_600_000 else since
        since = now
        return between(c, from, now).lastOrNull { it.third == "open" }?.second
    }

    fun last(c: Context): Map<String, Long> = if (!allowed(c)) emptyMap() else {
        val now = System.currentTimeMillis()
        c.getSystemService(UsageStatsManager::class.java).queryAndAggregateUsageStats(now - 30L * 86_400_000, now).mapValues { it.value.lastTimeUsed }.filterValues { it > 0 }
    }
}
