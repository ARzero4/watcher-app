package dev.abhiman.watcher

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.tv.TvContract
import android.media.tv.TvContract.WatchNextPrograms
import android.os.Build
import java.util.concurrent.Executors

// Android TV's "Continue watching" row on the TV's home screen (its Watch Next row): the films
// and episodes left part way in Watcher, kept in step with Watcher's own Continue watching as
// Dart sends it (lib/android/watch_next.dart). Tapping one opens Watcher on it. Android TV's own
// list keeps them, so only Watcher's rows are read and changed, by the key each was given.
object WatchNext {
    // Set on a row's tap: the place in Watcher to open, as Watcher's own address.
    const val OPEN_PLACE = "dev.abhiman.watcher.OPEN_PLACE"
    const val PLACE = "place"
    // Watcher's own taps (its notifications, its rows on a TV) carry this device's seal: a place
    // asked for without it came from another app, and a player asked for that way opens the
    // title's page instead (MainActivity), so nothing streams without the viewer choosing it.
    const val SEAL = "seal"

    fun seal(context: Context): String {
        val prefs = context.getSharedPreferences("watcher", Context.MODE_PRIVATE)
        prefs.getString("placeSeal", null)?.let { return it }
        val made = java.util.UUID.randomUUID().toString()
        prefs.edit().putString("placeSeal", made).apply()
        return made
    }

    fun sealed(context: Context, intent: Intent): Boolean =
        intent.getStringExtra(SEAL)?.let { it == seal(context) } ?: false

    // "/watch/<slug>?ep=1:2" as the title's own page, "/title/<slug>"; any other place as it is.
    fun asTitlePage(place: String): String {
        if (!place.startsWith("/watch/")) return place
        val slug = place.removePrefix("/watch/").substringBefore('?').substringBefore('/')
        return if (slug.isEmpty()) "" else "/title/$slug"
    }
    // One change at a time, in the order sent, so two can't both add the same title.
    private val worker = Executors.newSingleThreadExecutor()

    // The whole row as it should be now. Done away from the screen's thread, as Android's TV
    // list is another app's. Anywhere without it (a phone), it does nothing.
    fun publish(context: Context, entries: List<Map<String, Any?>>) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val app = context.applicationContext
        worker.execute {
            try {
                sync(app, entries)
            } catch (e: Exception) {
                // No TV list here, or it refused: the row stays as it was.
            }
        }
    }

    // One of Watcher's rows already in the TV's list.
    private class Row(val id: Long, val shown: Boolean, val engaged: Long)

    private fun sync(context: Context, entries: List<Map<String, Any?>>) {
        val resolver = context.contentResolver
        val rows = HashMap<String, Row>()
        resolver.query(
            WatchNextPrograms.CONTENT_URI,
            arrayOf(
                WatchNextPrograms._ID,
                WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID,
                WatchNextPrograms.COLUMN_BROWSABLE,
                WatchNextPrograms.COLUMN_LAST_ENGAGEMENT_TIME_UTC_MILLIS,
            ),
            null,
            null,
            null,
        )?.use { c ->
            while (c.moveToNext()) {
                val key = c.getString(1) ?: continue
                rows[key] = Row(c.getLong(0), c.isNull(2) || c.getInt(2) != 0, c.getLong(3))
            }
        }
        val wanted = entries.mapNotNull { e -> (e["key"] as? String)?.let { it to e } }.toMap()
        // Finished or cleared in Watcher: gone from the TV's row too.
        for ((key, row) in rows) {
            if (key !in wanted) resolver.delete(TvContract.buildWatchNextProgramUri(row.id), null, null)
        }
        for ((key, e) in wanted) {
            val values = valuesOf(context, key, e)
            val updated = (e["updated"] as? Number)?.toLong() ?: 0L
            val row = rows[key]
            when {
                row == null -> resolver.insert(WatchNextPrograms.CONTENT_URI, values)
                row.shown -> resolver.update(TvContract.buildWatchNextProgramUri(row.id), values, null, null)
                // Taken off the row on the TV: it stays off until it's watched again.
                updated > row.engaged -> {
                    resolver.delete(TvContract.buildWatchNextProgramUri(row.id), null, null)
                    resolver.insert(WatchNextPrograms.CONTENT_URI, values)
                }
            }
        }
    }

    private fun valuesOf(context: Context, key: String, e: Map<String, Any?>): ContentValues {
        val season = e["season"] as? String
        val episode = e["episode"] as? String
        val open = Intent(context, MainActivity::class.java)
            .setAction(OPEN_PLACE)
            .putExtra(PLACE, e["place"] as? String ?: "")
            .putExtra(SEAL, seal(context))
        return ContentValues().apply {
            put(WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID, key)
            put(
                WatchNextPrograms.COLUMN_WATCH_NEXT_TYPE,
                if (e["next"] == true) WatchNextPrograms.WATCH_NEXT_TYPE_NEXT
                else WatchNextPrograms.WATCH_NEXT_TYPE_CONTINUE,
            )
            put(
                WatchNextPrograms.COLUMN_TYPE,
                if (episode != null) WatchNextPrograms.TYPE_TV_EPISODE else WatchNextPrograms.TYPE_MOVIE,
            )
            put(WatchNextPrograms.COLUMN_TITLE, e["title"] as? String ?: "")
            if (episode != null) {
                put(WatchNextPrograms.COLUMN_EPISODE_DISPLAY_NUMBER, episode)
                put(WatchNextPrograms.COLUMN_SEASON_DISPLAY_NUMBER, season)
            }
            (e["year"] as? Number)?.let { put(WatchNextPrograms.COLUMN_RELEASE_DATE, it.toString()) }
            (e["overview"] as? String)?.let { put(WatchNextPrograms.COLUMN_SHORT_DESCRIPTION, it) }
            (e["picture"] as? String)?.let {
                put(WatchNextPrograms.COLUMN_POSTER_ART_URI, it)
                put(
                    WatchNextPrograms.COLUMN_POSTER_ART_ASPECT_RATIO,
                    if (e["wide"] == true) WatchNextPrograms.ASPECT_RATIO_16_9
                    else WatchNextPrograms.ASPECT_RATIO_2_3,
                )
            }
            (e["duration"] as? Number)?.let { put(WatchNextPrograms.COLUMN_DURATION_MILLIS, it.toInt()) }
            (e["position"] as? Number)?.let {
                put(WatchNextPrograms.COLUMN_LAST_PLAYBACK_POSITION_MILLIS, it.toInt())
            }
            put(
                WatchNextPrograms.COLUMN_LAST_ENGAGEMENT_TIME_UTC_MILLIS,
                (e["updated"] as? Number)?.toLong() ?: System.currentTimeMillis(),
            )
            put(WatchNextPrograms.COLUMN_INTENT_URI, open.toUri(Intent.URI_INTENT_SCHEME))
        }
    }
}
