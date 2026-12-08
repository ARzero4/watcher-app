package dev.abhiman.watcher

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.media.tv.TvContract
import android.media.tv.TvContract.Channels
import android.media.tv.TvContract.PreviewPrograms
import android.os.Build
import java.util.concurrent.Executors

// Watcher's own row on an Android TV's home screen, beside Continue watching: "My list", the
// titles in Watcher's My list, newest first, as Dart sends them (lib/android/host.dart). Tapping
// one opens its page in Watcher. Only Watcher's channel and its programmes are read and changed.
// Launchers that show no app rows (Google TV) simply don't show it.
object TvChannel {
    private const val KEY = "my-list"
    // One change at a time, in the order sent.
    private val worker = Executors.newSingleThreadExecutor()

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

    // The channel, made the first time and shown on the home screen (the first channel an app
    // asks to show is always shown).
    private fun channel(context: Context): Long {
        val resolver = context.contentResolver
        resolver.query(
            Channels.CONTENT_URI,
            arrayOf(Channels._ID, Channels.COLUMN_INTERNAL_PROVIDER_ID),
            null,
            null,
            null,
        )?.use { c ->
            while (c.moveToNext()) if (c.getString(1) == KEY) return c.getLong(0)
        }
        val open = Intent(context, MainActivity::class.java).toUri(Intent.URI_INTENT_SCHEME)
        val made = resolver.insert(
            Channels.CONTENT_URI,
            ContentValues().apply {
                put(Channels.COLUMN_TYPE, Channels.TYPE_PREVIEW)
                put(Channels.COLUMN_DISPLAY_NAME, "Watcher: My list")
                put(Channels.COLUMN_APP_LINK_INTENT_URI, open)
                put(Channels.COLUMN_INTERNAL_PROVIDER_ID, KEY)
            },
        ) ?: throw IllegalStateException("No channel")
        val id = ContentUris.parseId(made)
        logo(context, id)
        TvContract.requestChannelBrowsable(context, id)
        return id
    }

    private fun logo(context: Context, id: Long) {
        try {
            val icon = context.packageManager.getApplicationIcon(context.packageName)
            val bitmap = Bitmap.createBitmap(160, 160, Bitmap.Config.ARGB_8888)
            icon.setBounds(0, 0, 160, 160)
            icon.draw(Canvas(bitmap))
            context.contentResolver.openOutputStream(TvContract.buildChannelLogoUri(id))?.use {
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)
            }
        } catch (e: Exception) {
            // The row shows without its logo.
        }
    }

    private fun sync(context: Context, entries: List<Map<String, Any?>>) {
        val resolver = context.contentResolver
        val channel = channel(context)
        val rows = HashMap<String, Long>()
        resolver.query(
            TvContract.buildPreviewProgramsUriForChannel(channel),
            arrayOf(PreviewPrograms._ID, PreviewPrograms.COLUMN_INTERNAL_PROVIDER_ID),
            null,
            null,
            null,
        )?.use { c ->
            while (c.moveToNext()) {
                val key = c.getString(1) ?: continue
                rows[key] = c.getLong(0)
            }
        }
        val wanted = entries.mapNotNull { e -> (e["key"] as? String)?.let { it to e } }
        val keys = wanted.map { it.first }.toSet()
        for ((key, id) in rows) {
            if (key !in keys) resolver.delete(TvContract.buildPreviewProgramUri(id), null, null)
        }
        for ((i, pair) in wanted.withIndex()) {
            val (key, e) = pair
            val values = valuesOf(context, channel, key, e, wanted.size - i)
            val id = rows[key]
            if (id == null) resolver.insert(PreviewPrograms.CONTENT_URI, values)
            else resolver.update(TvContract.buildPreviewProgramUri(id), values, null, null)
        }
    }

    private fun valuesOf(
        context: Context,
        channel: Long,
        key: String,
        e: Map<String, Any?>,
        weight: Int,
    ): ContentValues {
        val open = Intent(context, MainActivity::class.java)
            .setAction(WatchNext.OPEN_PLACE)
            .putExtra(WatchNext.PLACE, e["place"] as? String ?: "")
            .putExtra(WatchNext.SEAL, WatchNext.seal(context))
        return ContentValues().apply {
            put(PreviewPrograms.COLUMN_CHANNEL_ID, channel)
            put(PreviewPrograms.COLUMN_INTERNAL_PROVIDER_ID, key)
            put(
                PreviewPrograms.COLUMN_TYPE,
                if (e["series"] == true) PreviewPrograms.TYPE_TV_SERIES else PreviewPrograms.TYPE_MOVIE,
            )
            put(PreviewPrograms.COLUMN_TITLE, e["title"] as? String ?: "")
            // Earlier in the list, further left.
            put(PreviewPrograms.COLUMN_WEIGHT, weight)
            (e["year"] as? Number)?.let { put(PreviewPrograms.COLUMN_RELEASE_DATE, it.toString()) }
            (e["overview"] as? String)?.let { put(PreviewPrograms.COLUMN_SHORT_DESCRIPTION, it) }
            (e["picture"] as? String)?.let {
                put(PreviewPrograms.COLUMN_POSTER_ART_URI, it)
                put(PreviewPrograms.COLUMN_POSTER_ART_ASPECT_RATIO, PreviewPrograms.ASPECT_RATIO_2_3)
            }
            put(PreviewPrograms.COLUMN_INTENT_URI, open.toUri(Intent.URI_INTENT_SCHEME))
        }
    }
}
