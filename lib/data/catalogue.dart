// The catalogue on this device (watcher.db, see tool/build-db.mjs), shaped as the site's
// src/lib/data.js shapes its files.
import 'dart:convert';
import 'dart:io' show ZLibDecoder;
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../access/access_client.dart';
import 'hidden.dart';
import 'source_checks.dart';
import 'filters.dart' show Spellings, spellingsOf;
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
    this.rank = 0,
    this.key = '',
    this.fold = '',
    this.credits = '',
    this.aka = '',
    this.spelt,
    this.tagline,
    this.ended,
    this.seasons,
    this.networks = const [],
    this.language,
    this.fans,
    this.note,
    this.score,
    this.votes,
    this.added,
    bool noSource = false,
  }) : _marked = noSource;

  final String slug, title, type;
  final int? year, runtime, episodes, at;
  final List<String> genres, director, cast, stills, countries, networks;
  final String? poster, overview, backdrop, trailer, tconst, tagline, ended, language;
  final int? seasons;
  final num? fans;
  // Filled in for a row of the whole catalogue: what search and sorting look at.
  final String key, fold, credits;
  // Other ways people write the name (misspellings, short names like "ddlj"), folded, one a
  // line. Search looks at them; nothing shows them.
  final String aka;
  // The forms of those search also looks through, worked out as the whole catalogue is read
  // (filters.dart's spellingsOf); null for a title read on its own.
  final Spellings? spelt;
  // What a card says under a franchise folder's name ("11 films") in place of a credit.
  final String? note;
  // Its score out of 10 (TMDB's, or an anime's own), and how many voted (-1: a score with no
  // count). Null in a catalogue from before them.
  final double? score;
  final int? votes;
  // The day it first came into Watcher's catalogue (days since 1970), for Recently added.
  final int? added;
  // Released, and the service's daily source check found nothing to play on its shared add-ons
  // (the catalogue's `unplayable` page), or the service says so since (data/hidden.dart: the
  // check's latest, the admin's "Hide (no source)", less "Show anyway"). Left out wherever titles
  // are offered; still shown where the person already has it (My list, Continue watching,
  // downloads, history), and its page still opens. A title not checked yet, or not out yet, is
  // never marked by the check.
  bool get noSource => HiddenTitles.shared.decide(slug, _marked);
  // What the catalogue's own page says.
  final bool _marked;

  // Enough votes for the score to mean something; an anime's own score always counts.
  bool get rated => score != null && score! > 0 && (votes == -1 || (votes ?? 0) >= 50);

  // "7.8", for a card; empty when there's no score worth showing.
  String get scoreLabel => rated ? score!.toStringAsFixed(1) : '';
  int rank;
  // Everything else a title page shows.
  final Map<String, dynamic>? record;

  bool get series => episodes != null;
  // A franchise folder standing on a shelf or in My list, not a title of its own.
  bool get folder => slug.startsWith(folderPrefix);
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
    if (note != null) return note!;
    if (series) return _withYear('Series');
    return _withYear(director.isEmpty ? '' : surnameOf(director.first));
  }
}

// The word a name is known by in a caption: its last, past a suffix ("Jr.", "III") and initials
// ("Sundar C", "Ashok D.", "J.J."), as a filing order goes past a suffix. A name
// of initials alone keeps its last word.
const nameSuffixes = {'jr', 'sr', 'ii', 'iii', 'iv'};
final _initials = RegExp(r'^(\p{L}\.)+$', unicode: true);
String surnameOf(String name) {
  final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  for (final w in words.reversed) {
    final bare = w.replaceAll(RegExp(r'[,.]+$'), '');
    if (bare.isEmpty || nameSuffixes.contains(bare.toLowerCase())) continue;
    // "C", "D.", "J.J.": letters each standing for a name.
    if (bare.length == 1 || _initials.hasMatch(w.replaceAll(',', ''))) continue;
    return bare;
  }
  return words.isEmpty ? '' : words.last.replaceAll(RegExp(r',+$'), '');
}

// Franchise folders are kept in My list, and stand on shelves, as "franchise:<id>".
const folderPrefix = 'franchise:';

// Where a card or a row opens: its title page, or its folder's.
String hrefOf(Title m) =>
    m.folder ? '/franchise/${m.slug.substring(folderPrefix.length)}' : '/title/${m.slug}';

// Films that belong together: a universe (the Marvel films, the YRF Spy films) or a series of
// films (Fast & Furious), its films in the order they came out, as index positions.
class Franchise {
  const Franchise(this.id, this.name, this.films, {this.poster, this.backdrop, this.overview});

  // One folder of the catalogue's `franchises` page. Its own poster, backdrop and overview (TMDB's
  // collection's) come in catalogues built since they were collected; older ones have none.
  factory Franchise.fromPage(Map<String, dynamic> f) => Franchise(
    f['id'] as String,
    f['name'] as String,
    (f['films'] as List).cast<int>(),
    poster: switch (f['poster']) {
      final String p when _jpg.hasMatch(p) => p.substring(0, p.length - 4),
      _ => null,
    },
    backdrop: switch (f['backdrop']) {
      final String b when _picture.hasMatch(b) => b,
      _ => null,
    },
    overview: switch (f['overview']) {
      final String o when o.trim().isNotEmpty => o.trim(),
      _ => null,
    },
  );

  // Only TMDB's plain file names, the ones Watcher's picture service serves: anything else would
  // make a card ask somewhere else for its picture, so it's left out and the fallback shows.
  static final _jpg = RegExp(r'^[A-Za-z0-9]{10,40}\.jpg$');
  static final _picture = RegExp(r'^[A-Za-z0-9]{10,40}\.(?:jpg|png)$');

  final String id, name;
  final List<int> films;
  // The poster as a title row's is, without ".jpg" (for [posterUrl]); the backdrop as a title
  // record's, with it (for [imageUrl]).
  final String? poster, backdrop, overview;

  String get slug => '$folderPrefix$id';
  String get count => '${films.length} films';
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

// A season's episode: [number, name, year, runtime, still, aired]. [aired] is the day it came out
// or comes out ("2026-12-14"), in catalogues that carry it; older ones end at the still.
class Episode {
  const Episode(this.number, this.name, this.year, this.runtime, this.still, [this.aired]);

  final int? number, year, runtime;
  final String? name, still;
  final DateTime? aired;
}

DateTime? _day(Object? v) => switch (v is String && v.length >= 10 ? DateTime.tryParse(v) : null) {
  final DateTime d => DateTime(d.year, d.month, d.day),
  _ => null,
};

// The start of [when]'s day, where this device is.
DateTime dayOf(DateTime when) => DateTime(when.year, when.month, when.day);

// The day an episode can be watched here: the day after its air date. The dates are the
// broadcaster's, mostly an American evening, which is already the next day in India, and copies
// take a while to appear. Counted in days, so a clock change doesn't move it.
DateTime outDayOf(DateTime aired) => DateTime(aired.year, aired.month, aired.day + 1);

// Whether an episode is out by [now] (today by default): from the day after its air date, or,
// with no date, unless its year is still to come. Not out: no Play, no Download, not "Up next"
// (title page, Download season or series, and the player's next episode, streams.dart).
bool episodeOut(Episode e, {DateTime? now}) {
  final today = dayOf(now ?? DateTime.now());
  final aired = e.aired;
  if (aired != null) return !outDayOf(aired).isAfter(today);
  final year = e.year;
  return year == null || year <= today.year;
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

// Format 2 keeps each title's details and each series' episodes packed (tool/build-db.mjs):
// zlib, the details with the catalogue's dictionary of what records usually say.
String unpack(Uint8List packed, [List<int>? words]) =>
    utf8.decode(ZLibDecoder(dictionary: words).convert(packed));

// Whether [table] has [column], for telling a catalogue's shape from the file itself.
bool hasColumn(Database db, String table, String column) =>
    db.select('SELECT 1 FROM pragma_table_info(?) WHERE name = ?', [table, column]).isNotEmpty;

class Catalogue {
  Catalogue(String path) : db = sqlite3.open(path, mode: OpenMode.readOnly) {
    genres = (_page('genres') as List).cast<String>();
  }

  final Database db;
  late final List<String> genres;

  // A format 2 catalogue's details and episodes are packed; a format 1 one's are plain JSON.
  late final bool packed = hasColumn(db, 'details', 'packed');
  late final List<int>? _words = packed ? utf8.encode(_meta('words') ?? '') : null;

  // The file, for reading it again away from the screen.
  late final String path =
      db.select("SELECT file FROM pragma_database_list WHERE name = 'main'").first['file']
          as String;

  // The titles whose details list [keyword] (TMDB's, "based on novel or book"; any case), by
  // slug. Goes through every title's details, so it's for another thread (filters.dart's
  // keywordTitles).
  static Set<String> slugsWithKeyword(String path, String keyword) {
    final c = Catalogue(path);
    try {
      final want = keyword.trim().toLowerCase();
      if (want.isEmpty) return const {};
      final out = <String>{};
      final rows = c.packed
          ? c.db.select('SELECT slug, packed AS record FROM details')
          : c.db.select('SELECT slug, record FROM details WHERE record LIKE ?', ['%keywords%']);
      for (final r in rows) {
        final value = r['record'];
        final String text;
        try {
          text = value is Uint8List ? unpack(value, c._words) : value as String;
        } on Object {
          continue;
        }
        // Most details don't have it at all: only those that may are read in full.
        if (!text.toLowerCase().contains(want)) continue;
        final d = jsonDecode(text);
        final list = d is Map ? d['keywords'] : null;
        if (list is! List) continue;
        for (final k in list) {
          final name = k is Map ? k['name'] : k;
          if (name is String && name.trim().toLowerCase() == want) {
            out.add(r['slug'] as String);
            break;
          }
        }
      }
      return out;
    } finally {
      c.db.close();
    }
  }

  // Every title's details as text, by slug, unpacked one at a time: for reading the whole
  // catalogue once on another thread (themes.dart's index). One that can't be read is passed by.
  // Read a row at a time, not all at once: the details of every title are a large part of the
  // file, too much to hold together on a phone.
  Iterable<(String, String)> records() sync* {
    final statement = db.prepare(
      packed ? 'SELECT slug, packed AS record FROM details' : 'SELECT slug, record FROM details',
    );
    try {
      final rows = statement.selectCursor();
      while (rows.moveNext()) {
        final r = rows.current;
        final value = r['record'];
        final String text;
        try {
          text = value is Uint8List ? unpack(value, _words) : value as String;
        } on Object {
          continue;
        }
        yield (r['slug'] as String, text);
      }
    } finally {
      statement.close();
    }
  }

  String? _meta(String key) {
    final found = db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return found.isEmpty ? null : found.first['value'] as String?;
  }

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

  // The index positions of released titles with nothing to play (tool/build-db.mjs's
  // `unplayable` page, from the service's daily source check). None in a catalogue from before it,
  // or one that can't be read: then nothing is hidden.
  late final Set<int> _pageMarked = () {
    try {
      return {for (final at in _page('unplayable') as List? ?? const []) at as int};
    } on Object {
      return const <int>{};
    }
  }();
  // The same titles by slug, for a title read on its own.
  late final Set<String> _unplayableSlugs = _pageMarked.isEmpty
      ? const {}
      : {
          for (final r in db.select(
            'SELECT slug FROM titles WHERE at IN (${_pageMarked.join(',')})',
          ))
            r['slug'] as String,
        };

  // The index positions of the titles with no source now: the page's, as the service's list
  // since says (data/hidden.dart, Title.noSource). Worked out again when that list changes.
  Set<int> get unplayable {
    final hidden = HiddenTitles.shared;
    if (!hidden.known || closed) return _pageMarked;
    if (_unplayableFor == hidden.generation) return _unplayable;
    final now = hidden.checked ? <int>{} : {..._pageMarked};
    now
      ..addAll(_positionsOf(hidden.slugs))
      ..removeAll(_positionsOf(hidden.shown));
    _unplayableFor = hidden.generation;
    return _unplayable = now;
  }

  Set<int> _unplayable = const {};
  int? _unplayableFor;

  // The index positions of these titles, those in this catalogue.
  Set<int> _positionsOf(Set<String> slugs) {
    if (slugs.isEmpty) return const {};
    try {
      return {
        for (final r in db.select(
          'SELECT at FROM titles WHERE slug IN (SELECT value FROM json_each(?))',
          [jsonEncode(slugs.toList())],
        ))
          r['at'] as int,
      };
    } on Object {
      return const {};
    }
  }

  // Whether a title is released and has no source (see Title.noSource).
  bool noSource(String slug) =>
      !closed && HiddenTitles.shared.decide(slug, _unplayableSlugs.contains(slug));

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
      noSource: _pageMarked.contains(r['at']),
    );
  }

  // Every title, for search and filters. Each row is told its genres by the shared list.
  static List<Title> readAll(String path) {
    final catalogue = Catalogue(path);
    final rows = catalogue.db.select('SELECT * FROM titles ORDER BY at');
    // A catalogue from before the other spellings has no such page.
    final akas = (catalogue._page('search:aka') as Map<String, dynamic>?) ?? const {};
    // Each title's language, networks and seasons, for the filters: columns of their own in a
    // format 2 catalogue, otherwise read from every title's details.
    final columns = hasColumn(catalogue.db, 'titles', 'language');
    final extra = columns ? const <String, _Facts>{} : catalogue._filterFacts();
    // The same few words over and over, kept once each.
    final words = <String, String>{};
    _Facts? factsOf(Row r) {
      if (!columns) return extra[r['slug']];
      final language = r['language'], networks = r['networks'], seasons = r['seasons'];
      return (
        language: language is String ? words.putIfAbsent(language, () => language) : null,
        networks: networks is String && networks.isNotEmpty
            ? [for (final n in networks.split('|')) words.putIfAbsent(n, () => n)]
            : const <String>[],
        seasons: seasons is int ? seasons : null,
      );
    }

    // Scores and the day each title arrived, in title order; none in an older catalogue.
    final ratings = catalogue._page('ratings') as Map<String, dynamic>?;
    final scores = (ratings?['rating'] as List?)?.cast<num>();
    final counts = (ratings?['votes'] as List?)?.cast<num>();
    final arrived = (catalogue._page('added') as List?)?.cast<num>();
    num? at(List<num>? list, int? i) =>
        list == null || i == null || i >= list.length ? null : list[i];
    final list = [
      for (final (i, r) in rows.indexed)
        () {
          final m = catalogue._row(r);
          final names = (r['credit'] as String).replaceAll('|', '\n');
          final countries = r['countries'] as String;
          final facts = factsOf(r);
          final folded = fold(m.title), credits = fold(names);
          final aka = switch (akas[m.slug]) {
            final String names => fold(names),
            _ => '',
          };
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
            rank: i,
            key: sortKey(m.title),
            fold: folded,
            credits: credits,
            aka: aka,
            spelt: spellingsOf(folded, credits, aka),
            language: facts?.language,
            networks: facts?.networks ?? const [],
            seasons: facts?.seasons,
            score: switch (at(scores, m.at)) {
              final num r when r > 0 => r / 10,
              _ => null,
            },
            votes: at(counts, m.at)?.toInt(),
            added: at(arrived, m.at)?.toInt(),
            noSource: m._marked,
          );
        }(),
    ];
    catalogue.db.close();
    return list;
  }

  // Each title's language, networks and seasons, for the filters, from a format 1 catalogue,
  // which keeps them only in each title's full record: read from there in one go (going
  // through every record, 225 ms on a PC). A catalogue whose records can't be read this way
  // just has none, and those filters don't show.
  Map<String, _Facts> _filterFacts() {
    final facts = <String, _Facts>{};
    // The same few words over and over, kept once each.
    final words = <String, String>{};
    try {
      for (final r in db.select(
        r"SELECT slug, json_extract(record, '$.language') AS language, "
        r"json_extract(record, '$.networks') AS networks, "
        r"json_extract(record, '$.seasons') AS seasons FROM details",
      )) {
        final language = r['language'];
        final networks = r['networks'];
        final seasons = r['seasons'];
        facts[r['slug'] as String] = (
          language: language is String ? words.putIfAbsent(language, () => language) : null,
          networks: networks is String
              ? [
                  for (final n in jsonDecode(networks) as List)
                    if (n is String) words.putIfAbsent(n, () => n),
                ]
              : const [],
          seasons: seasons is int ? seasons : null,
        );
      }
    } on Object {
      // An older or unusual catalogue: no language, network or season filters.
    }
    return facts;
  }

  // The index positions of a country's titles, most popular first.
  List<int>? rankOf(String region) {
    final found = db.select('SELECT positions FROM ranks WHERE region = ?', [region]);
    if (found.isEmpty) return null;
    return (jsonDecode(found.first['positions'] as String) as List).cast<int>();
  }

  // Every franchise folder, most popular first. None in a catalogue from before them. Read once
  // per catalogue: a page drawn again (a film in the small player saves its place every few
  // seconds) would otherwise decode it each time.
  List<Franchise> franchises() => [...(_franchises ??= _readFranchises())];
  List<Franchise>? _franchises;
  List<Franchise> _readFranchises() => List.unmodifiable([
    for (final f in (_page('franchises') as List? ?? const []).cast<Map<String, dynamic>>())
      Franchise.fromPage(f),
  ]);

  Franchise? franchise(String id) {
    for (final f in franchises()) {
      if (f.id == id) return f;
    }
    return null;
  }

  // Folders as cards for a shelf or My list, most popular in this country first: each wears its
  // own poster, or else the poster of its most popular film there. `only` picks these folders, in
  // this order.
  List<Title> folderCards(String region, {int? limit, List<String>? only}) {
    // The same folders asked for again come from what was worked out the last time. Only for the
    // titles with no source as they are now: a change to them starts afresh. A few kept at most,
    // as each My list's folders are a key of their own.
    final generation = HiddenTitles.shared.generation;
    if (generation != _folderCardsFor || _folderCards.length >= 24) {
      _folderCards.clear();
      _folderCardsFor = generation;
    }
    final key = '$region|$limit|${only?.join(',')}';
    return _folderCards[key] ??= List.unmodifiable(_folderCards1(region, limit: limit, only: only));
  }

  final _folderCards = <String, List<Title>>{};
  int? _folderCardsFor;

  List<Title> _folderCards1(String region, {int? limit, List<String>? only}) {
    var all = franchises();
    if (all.isEmpty) return const [];
    if (only != null) {
      final byId = {for (final f in all) f.id: f};
      all = [for (final id in only) ?byId[id]];
    } else {
      // Offered only with a film to play: a folder whose films all have no source isn't. One in
      // My list ([only]) still shows, so it can be opened and taken off.
      final hidden = unplayable;
      all = [
        for (final f in all)
          if (f.films.any((at) => !hidden.contains(at))) f,
      ];
    }
    final order = rankOf(region);
    final place = order == null ? null : {for (final (i, at) in order.indexed) at: i};
    int placeOf(int at) => place?[at] ?? (1 << 30) + at;
    int bestOf(Franchise f) => f.films.reduce((a, b) => placeOf(a) <= placeOf(b) ? a : b);
    final best = {for (final f in all) f.id: bestOf(f)};
    if (only == null) all.sort((a, b) => placeOf(best[a.id]!).compareTo(placeOf(best[b.id]!)));
    if (limit != null && all.length > limit) all = all.sublist(0, limit);
    final faces = {
      for (final m in titlesAt(withHidden: true, [
        for (final f in all)
          if (f.poster == null) best[f.id]!,
      ]))
        m.at: m,
    };
    // A folder counts only the films it offers (those with a source, see Title.noSource).
    String countOf(Franchise f) {
      final n = f.films.where((at) => !unplayable.contains(at)).length;
      return '$n film${n == 1 ? '' : 's'}';
    }

    return [
      for (final f in all)
        Title(
          slug: f.slug,
          title: f.name,
          year: null,
          type: 'movie',
          genres: const [],
          runtime: null,
          episodes: null,
          director: [countOf(f)],
          cast: const [],
          poster: f.poster ?? faces[best[f.id]]?.poster,
          note: countOf(f),
        ),
    ];
  }

  // A list page's opening shelves for a country. Its counts are of every title of each kind, and
  // count only those offered: titles with no source are taken off.
  Opening? opening(String kind, String region) {
    final page = _page('shelves:$region-$kind') as Map<String, dynamic>?;
    if (page == null) return null;
    final counts = (page['counts'] as Map<String, dynamic>).cast<String, int>();
    return Opening({
      for (final MapEntry(:key, :value) in counts.entries)
        key: max(0, value - (_hiddenByKind[key] ?? 0)),
    }, _shelves(page['shelves']));
  }

  // How many titles of each kind (as the opening counts name them) have no source.
  Map<String, int> get _hiddenByKind {
    final marked = unplayable;
    if (identical(marked, _countedFrom)) return _counted;
    _countedFrom = marked;
    return _counted = marked.isEmpty
        ? const {}
        : {
            for (final r in db.select(
              'SELECT type, count(*) AS n FROM titles WHERE at IN (${marked.join(',')}) '
              'GROUP BY type',
            ))
              if (r['type'] case final int t when t >= 0 && t < _kinds.length)
                _kinds[t]: r['n'] as int,
          };
  }

  Set<int>? _countedFrom;
  Map<String, int> _counted = const {};
  static const _kinds = ['movies', 'series', 'anime'];

  List<Season> seasons(String slug) {
    final found = db.select(
      'SELECT ${packed ? 'packed' : 'seasons'} AS seasons FROM episodes WHERE slug = ?',
      [slug],
    );
    if (found.isEmpty) return const [];
    final value = found.first['seasons'];
    final text = value is Uint8List ? unpack(value) : value as String;
    return [
      for (final s in jsonDecode(text) as List)
        Season(s[0] as int, [
          for (final e in s[1] as List)
            Episode(
              _number(e[0]),
              _text(e[1]),
              _number(e[2]),
              e.length > 3 ? _number(e[3]) : null,
              e.length > 4 ? _text(e[4]) : null,
              e.length > 5 ? _day(e[5]) : null,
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

  // These index positions, in this order, less those with no source (Title.noSource) unless
  // [withHidden]: shelves, franchise folders and the like offer only what can be played. Those
  // left out are asked about again when due, so one that has gained a source comes back
  // (data/source_checks.dart).
  List<Title> titlesAt(List<int> positions, {bool withHidden = false}) {
    if (positions.isEmpty) return const [];
    final found = db.select('SELECT * FROM titles WHERE at IN (${positions.join(',')})');
    final byAt = {for (final r in found) r['at'] as int: _row(r)};
    if (!withHidden) {
      SourceChecks.shared.hiddenNear([
        for (final at in positions)
          if (unplayable.contains(at)) ?byAt[at]?.slug,
      ]);
    }
    return [
      for (final at in positions)
        if (withHidden || !unplayable.contains(at)) ?byAt[at],
    ];
  }

  List<Shelf> _shelves(Object? list, {bool withHidden = false}) => [
    for (final s in (list as List? ?? const []).cast<Map<String, dynamic>>())
      Shelf(
        title: s['title'] as String? ?? s['genre'] as String? ?? '',
        href: s['href'] as String?,
        id: s['id'] as String?,
        rows: titlesAt((s['rows'] as List).cast<int>(), withHidden: withHidden),
      ),
  ];

  // A country's home page, or nothing if it has none. Kept once read: its shelves are some
  // 2,500 titles, and Home is drawn afresh at every visit. Kept with the titles that have no
  // source, which are taken off as it's given, so a title the service shows again comes back.
  HomePageData? home(String region) {
    final all = _homes.containsKey(region) ? _homes[region] : _homes[region] = _readHome(region);
    if (all == null) return null;
    final generation = HiddenTitles.shared.generation;
    if (_offeredHomes[region] case (final g, final offered) when g == generation) return offered;
    // A shelf's titles with no source are asked about again when due (data/source_checks.dart).
    for (final s in [...all.moving, ...all.rows]) {
      SourceChecks.shared.hiddenNear([
        for (final m in s.rows)
          if (m.noSource) m.slug,
      ]);
    }
    List<Shelf> offered(List<Shelf> shelves) => [
      for (final s in shelves)
        Shelf(
          title: s.title,
          href: s.href,
          id: s.id,
          rows: [
            for (final m in s.rows)
              if (!m.noSource) m,
          ],
        ),
    ];
    bool any(List<Shelf> shelves) => shelves.any((s) => s.rows.any((m) => m.noSource));
    // Nothing on it hidden: the page as read.
    final home = any(all.moving) || any(all.rows)
        ? HomePageData(offered(all.moving), offered(all.rows))
        : all;
    _offeredHomes[region] = (generation, home);
    return home;
  }

  final _homes = <String, HomePageData?>{};
  final _offeredHomes = <String, (int, HomePageData)>{};

  HomePageData? _readHome(String region) {
    final page = _page('home:$region') as Map<String, dynamic>?;
    if (page == null) return null;
    return HomePageData(
      _shelves(page['shelves'], withHidden: true),
      _shelves(page['rows'], withHidden: true),
    );
  }

  // A country's home page read from the file at [path] on another thread (App.readHomeAhead),
  // then handed to the catalogue in use with [keepHome].
  static HomePageData? readHome(String path, String region) {
    final catalogue = Catalogue(path);
    try {
      return catalogue._readHome(region);
    } finally {
      catalogue.db.close();
    }
  }

  void keepHome(String region, HomePageData? home) => _homes.putIfAbsent(region, () => home);
  bool hasHome(String region) => _homes.containsKey(region);

  // Read once for each catalogue, not at every redraw of the header that offers them.
  late final List<String> regions = [
    for (final r in (_page('regions') as List).cast<Map<String, dynamic>>()) r['code'] as String,
  ];

  // A title's full record; null when there's no such title.
  Title? title(String slug) {
    final found = db.select(
      'SELECT ${packed ? 'packed' : 'record'} AS record FROM details WHERE slug = ?',
      [slug],
    );
    if (found.isEmpty) return null;
    final value = found.first['record'];
    final text = value is Uint8List ? unpack(value, _words) : value as String;
    final d = jsonDecode(text) as Map<String, dynamic>;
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
      noSource: _unplayableSlugs.contains(slug),
    );
  }
}

typedef _Facts = ({String? language, List<String> networks, int? seasons});
