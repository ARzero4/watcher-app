// The catalogue on this device (watcher.db, see tool/build-db.mjs), shaped as the site's
// src/lib/data.js shapes its files.
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../access/access_client.dart';
import 'library.dart' show fold, sortKey;

const _img = 'https://image.tmdb.org/t/p';
const _types = ['movie', 'series', 'anime'];

// A poster's address at about this width. Posters the site holds itself start with a slash.
// Every card and list takes one size, the one the service holds for every title, so one saved
// copy on this device serves them all; only the large poster on Home and title pages is bigger.
String posterUrl(String path, int width) {
  if (path.startsWith('/')) return '$apiAddress$path.webp';
  return '$_img/w${width <= 600 ? 342 : 780}/$path.jpg';
}

String imageUrl(String path, int size) => '$_img/w$size/$path';

class Title {
  Title({
    required this.slug,
    required this.title,
    required this.year,
    required this.type,
    required this.genres,
    required this.runtime,
    required this.episodes,
    required this.director,
    required this.cast,
    required this.poster,
    this.at,
    this.overview,
    this.backdrop,
    this.stills = const [],
    this.trailer,
    this.tconst,
    this.record,
    this.countries = const [],
    this.programme = '',
    this.rank = 0,
    this.key = '',
    this.fold = '',
    this.credits = '',
    this.tagline,
    this.ended,
    this.seasons,
    this.networks = const [],
    this.language,
    this.fans,
  });

  final String slug, title, type;
  final int? year, runtime, episodes, at;
  final List<String> genres, director, cast, stills, countries, networks;
  final String? poster, overview, backdrop, trailer, tconst, tagline, ended, language;
  final int? seasons;
  final num? fans;
  // Filled in for a row of the whole catalogue: where it's filed, and what search looks at.
  final String programme, key, fold, credits;
  int rank;
  // Everything else a title page shows.
  final Map<String, dynamic>? record;

  bool get series => episodes != null;
  bool get hasArt => backdrop != null || poster != null;
  String get format => series ? 'tv' : 'film';

  // Running time for a film, episode count for a series.
  String get extent {
    if (episodes != null && episodes != 0) return '$episodes episode${episodes == 1 ? '' : 's'}';
    return runtime != null ? '$runtime min' : '';
  }

  String _withYear(String text) =>
      [if (text.isNotEmpty) text, if (year != null) '$year'].join(', ');

  // Film-criticism shorthand: "Hawks, 1940". A series says only that, short enough for the
  // narrowest card with large text, and telling it from a film on a mixed shelf.
  String get shortCredit {
    if (series) return _withYear('Series');
    return _withYear(director.isEmpty ? '' : director.first.trim().split(RegExp(r'\s+')).last);
  }

  String get directedBy => _withYear(director.join(' and '));
}

class Shelf {
  const Shelf({required this.title, required this.href, required this.rows, this.id});

  final String title;
  final String? href, id;
  final List<Title> rows;
}

class HomePageData {
  const HomePageData(this.moving, this.rows);

  final List<Shelf> moving, rows;
}

class Opening {
  const Opening(this.counts, this.shelves);

  final Map<String, int> counts;
  final List<Shelf> shelves;
}

// A season's episode: [number, name, year, runtime, still].
class Episode {
  const Episode(this.number, this.name, this.year, this.runtime, this.still);

  final int? number, year, runtime;
  final String? name, still;
}

class Season {
  const Season(this.number, this.episodes);

  final int number;
  final List<Episode> episodes;
}

// Where an episode's intro, recap and credits are, in seconds, for the skip buttons. Each part is
// null when it isn't known.
class Segments {
  const Segments({this.intro, this.recap, this.credits});

  final ({double start, double end})? intro, recap, credits;
}

class Catalogue {
  Catalogue(String path) : db = sqlite3.open(path, mode: OpenMode.readOnly) {
    genres = (_page('genres') as List).cast<String>();
  }

  final Database db;
  late final List<String> genres;

  // Lets go of the file, so a newer one can take its place.
  void close() {
    closed = true;
    db.close();
  }

  // Closed for a newer catalogue: anything still holding this one reads nothing from it.
  bool closed = false;

  Object? _page(String key) {
    final found = db.select('SELECT page FROM pages WHERE key = ?', [key]);
    return found.isEmpty ? null : jsonDecode(found.first['page'] as String);
  }

  Title _row(Row r) {
    final credit = (r['credit'] as String).isEmpty
        ? const <String>[]
        : (r['credit'] as String).split('|');
    final count = r['episodes'] as int?;
    return Title(
      at: r['at'] as int,
      slug: r['slug'] as String,
      title: r['title'] as String,
      year: r['year'] as int?,
      type: _types[r['type'] as int],
      genres: [for (final g in jsonDecode(r['genres'] as String) as List) genres[g as int]],
      runtime: r['runtime'] as int?,
      episodes: count,
      director: count != null ? const [] : credit,
      cast: count != null ? credit : const [],
      poster: r['poster'] as String?,
    );
  }

  // Every title, for search and filters. Each row is told its genres by the shared list.
  static List<Title> readAll(String path) {
    final catalogue = Catalogue(path);
    final rows = catalogue.db.select('SELECT * FROM titles ORDER BY at');
    final list = [
      for (final (i, r) in rows.indexed)
        () {
          final m = catalogue._row(r);
          final names = (r['credit'] as String).replaceAll('|', '\n');
          final countries = r['countries'] as String;
          return Title(
            at: m.at,
            slug: m.slug,
            title: m.title,
            year: m.year,
            type: m.type,
            genres: m.genres,
            runtime: m.runtime,
            episodes: m.episodes,
            director: m.director,
            cast: m.cast,
            poster: m.poster,
            countries: countries.isEmpty ? const [] : countries.split(','),
            programme: r['programme'] as String,
            rank: i,
            key: sortKey(m.title),
            fold: fold(m.title),
            credits: fold(names),
          );
        }(),
    ];
    catalogue.db.close();
    return list;
  }

  // The index positions of a country's titles, most popular first.
  List<int>? rankOf(String region) {
    final found = db.select('SELECT positions FROM ranks WHERE region = ?', [region]);
    if (found.isEmpty) return null;
    return (jsonDecode(found.first['positions'] as String) as List).cast<int>();
  }

  // A list page's opening shelves for a country.
  Opening? opening(String kind, String region) {
    final page = _page('shelves:$region-$kind') as Map<String, dynamic>?;
    if (page == null) return null;
    return Opening(
      (page['counts'] as Map<String, dynamic>).cast<String, int>(),
      _shelves(page['shelves']),
    );
  }

  List<Season> seasons(String slug) {
    final found = db.select('SELECT seasons FROM episodes WHERE slug = ?', [slug]);
    if (found.isEmpty) return const [];
    return [
      for (final s in jsonDecode(found.first['seasons'] as String) as List)
        Season(s[0] as int, [
          for (final e in s[1] as List)
            Episode(
              _number(e[0]),
              _text(e[1]),
              _number(e[2]),
              e.length > 3 ? _number(e[3]) : null,
              e.length > 4 ? _text(e[4]) : null,
            ),
        ]),
    ];
  }

  // Catalogues built before skip times have no segments table: asked once, then remembered.
  late final bool _hasSegments = db
      .select("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'segments'")
      .isNotEmpty;

  // An episode's skip times, or null when none are known. A film is season 0, episode 0.
  Segments? segments(String slug, int season, int episode) {
    if (closed || !_hasSegments) return null;
    final found = db.select(
      'SELECT * FROM segments WHERE slug = ? AND season = ? AND episode = ?',
      [slug, season, episode],
    );
    if (found.isEmpty) return null;
    final r = found.first;
    // A part is only of use with both ends, and the end after the start. Credits often have only
    // a start: they run to the end of the film.
    ({double start, double end})? part(String name) {
      final start = (r['${name}_start'] as num?)?.toDouble();
      final end =
          (r['${name}_end'] as num?)?.toDouble() ?? (name == 'credits' ? double.infinity : null);
      return start == null || end == null || end <= start ? null : (start: start, end: end);
    }

    return Segments(intro: part('intro'), recap: part('recap'), credits: part('credits'));
  }

  // Episode lists write 0 for "none" in every field, numbers and text alike.
  static int? _number(Object? v) => v is int && v != 0 ? v : null;
  static String? _text(Object? v) => v is String && v.isNotEmpty ? v : null;

  // These index positions, in this order.
  List<Title> titlesAt(List<int> positions) {
    if (positions.isEmpty) return const [];
    final found = db.select('SELECT * FROM titles WHERE at IN (${positions.join(',')})');
    final byAt = {for (final r in found) r['at'] as int: _row(r)};
    return [for (final at in positions) ?byAt[at]];
  }

  List<Shelf> _shelves(Object? list) => [
    for (final s in (list as List? ?? const []).cast<Map<String, dynamic>>())
      Shelf(
        title: s['title'] as String? ?? s['genre'] as String? ?? '',
        href: s['href'] as String?,
        id: s['id'] as String?,
        rows: titlesAt((s['rows'] as List).cast<int>()),
      ),
  ];

  // A country's home page, or nothing if it has none.
  HomePageData? home(String region) {
    final page = _page('home:$region') as Map<String, dynamic>?;
    if (page == null) return null;
    return HomePageData(_shelves(page['shelves']), _shelves(page['rows']));
  }

  List<String> get regions => [
    for (final r in (_page('regions') as List).cast<Map<String, dynamic>>()) r['code'] as String,
  ];

  // A title's full record; null when there's no such title.
  Title? title(String slug) {
    final found = db.select('SELECT record FROM details WHERE slug = ?', [slug]);
    if (found.isEmpty) return null;
    final d = jsonDecode(found.first['record'] as String) as Map<String, dynamic>;
    List<String> strings(String key) => (d[key] as List? ?? const []).cast<String>();
    final poster = d['poster'] as String?;
    return Title(
      slug: slug,
      title: d['title'] as String,
      year: d['year'] as int?,
      type: d['type'] as String? ?? 'movie',
      genres: strings('genres'),
      runtime: d['runtime'] as int?,
      episodes: d['episodes'] as int?,
      director: strings('director'),
      cast: strings('cast'),
      poster: poster?.replaceFirst(RegExp(r'\.jpg$'), ''),
      overview: d['overview'] as String?,
      backdrop: d['backdrop'] as String?,
      stills: strings('stills'),
      trailer: d['trailer'] as String?,
      tconst: d['tconst'] as String?,
      record: d,
      countries: strings('country'),
      networks: strings('networks'),
      tagline: d['tagline'] as String?,
      ended: d['ended']?.toString(),
      seasons: d['seasons'] as int?,
      language: d['language'] as String?,
      fans: d['fans'] as num?,
    );
  }
}
