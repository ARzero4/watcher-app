package dev.abhiman.watcher

import android.app.SearchManager
import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.provider.BaseColumns
import java.io.File

// Titles in Watcher's catalogue for the system's search: an Android TV's search and voice search,
// and a phone's search where it asks apps. Read straight from the catalogue on this device
// (watcher.db, which Dart keeps current), so Watcher needn't be running. A result opens its
// title's page in Watcher (MainActivity's search answers). Nothing is sent anywhere.
class SearchProvider : ContentProvider() {
    companion object {
        private const val MOST = 20
        private const val IMAGES = "https://image.tmdb.org/t/p/w342/"
        private val COLUMNS = arrayOf(
            BaseColumns._ID,
            SearchManager.SUGGEST_COLUMN_TEXT_1,
            SearchManager.SUGGEST_COLUMN_TEXT_2,
            SearchManager.SUGGEST_COLUMN_RESULT_CARD_IMAGE,
            SearchManager.SUGGEST_COLUMN_PRODUCTION_YEAR,
            SearchManager.SUGGEST_COLUMN_CONTENT_TYPE,
            SearchManager.SUGGEST_COLUMN_INTENT_DATA,
        )

        // The titles whose name has every word of [query] in it, the best known first. Titles with
        // no source (the catalogue's `unplayable` page: index positions, from the service's daily
        // source check) are left out, as Watcher's own search leaves them out.
        fun find(db: File, query: String, most: Int = MOST): List<Array<Any?>> {
            val words = query.lowercase().split(Regex("\\s+")).filter { it.isNotBlank() }.take(6)
            if (words.isEmpty() || !db.isFile) return emptyList()
            val found = ArrayList<Array<Any?>>()
            SQLiteDatabase.openDatabase(db.path, null, SQLiteDatabase.OPEN_READONLY).use { d ->
                val hidden = HashSet<Int>()
                try {
                    d.rawQuery("SELECT page FROM pages WHERE key = 'unplayable'", null).use { c ->
                        if (c.moveToFirst()) {
                            val positions = org.json.JSONArray(c.getString(0))
                            for (i in 0 until positions.length()) hidden.add(positions.getInt(i))
                        }
                    }
                } catch (_: Exception) {
                    // A catalogue from before the page, or one that can't be read: none left out.
                }
                val where = words.joinToString(" AND ") { "lower(title) LIKE ? ESCAPE '\\'" }
                val args = words.map { w ->
                    "%" + w.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
                }.toTypedArray()
                d.rawQuery(
                    "SELECT slug, title, year, poster, episodes, at FROM titles WHERE $where " +
                        "ORDER BY (lower(title) = ?) DESC, at LIMIT ${most * 3}",
                    args + query.lowercase().trim(),
                ).use { c ->
                    var n = 0L
                    while (n < most && c.moveToNext()) {
                        if (c.getInt(5) in hidden) continue
                        val slug = c.getString(0)
                        val series = !c.isNull(4)
                        val year = if (c.isNull(2)) null else c.getInt(2)
                        val poster = c.getString(3)
                        found.add(
                            arrayOf(
                                n++,
                                c.getString(1),
                                listOfNotNull(if (series) "Series" else "Film", year?.toString())
                                    .joinToString(", "),
                                poster?.takeIf { it.isNotEmpty() && !it.startsWith("/") }
                                    ?.let { "$IMAGES$it.jpg" },
                                year,
                                if (series) "video/x-tv-series" else "video/x-movie",
                                "/title/$slug",
                            )
                        )
                    }
                }
            }
            return found
        }
    }

    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val cursor = MatrixCursor(COLUMNS)
        val context = context ?: return cursor
        // The words asked: after the path's last part, or as the selection's argument.
        val asked = selectionArgs?.firstOrNull()?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.takeIf { it != SearchManager.SUGGEST_URI_PATH_QUERY }
            ?: return cursor
        val most = uri.getQueryParameter(SearchManager.SUGGEST_PARAMETER_LIMIT)?.toIntOrNull()
            ?.coerceIn(1, MOST) ?: MOST
        try {
            for (row in find(File(context.filesDir, "watcher.db"), asked, most)) cursor.addRow(row)
        } catch (e: Exception) {
            // No catalogue yet, or one being swapped: nothing found this time.
        }
        return cursor
    }

    override fun getType(uri: Uri): String = SearchManager.SUGGEST_MIME_TYPE

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}
