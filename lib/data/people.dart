// Directors, writers, creators and cast, from a format 3 catalogue's `persons` and `credits`
// (tool/build-db.mjs): every director, writer and creator of each title and its top-billed cast,
// each person once, by the key pages and follows go by (their folded name). A catalogue without
// them (format 2's `people` table isn't read any more) has none, and then everything about
// people stays hidden: `people` is null.
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'library.dart' show fold;

// A name as the table folds it: lower case, no accents or punctuation, single spaces.
// "Penélope Cruz" and "penelope  cruz" are both "penelope cruz".
String foldName(String text) =>
    fold(text)
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

const roles = [
  'director',
  'creator',
  'writer',
  'cast',
  'composer',
  'cinematographer',
  'editor',
  'producer',
];
const roleLabels = {
  'director': 'Director',
  'creator': 'Creator',
  'writer': 'Writer',
  'cast': 'Cast',
  'composer': 'Composer',
  'cinematographer': 'Cinematographer',
  'editor': 'Editor',
  'producer': 'Producer',
};
// How a search result says who it was found by: "directed by Christopher Nolan".
const _foundBy = {
  'director': 'directed by',
  'creator': 'created by',
  'writer': 'written by',
  'cast': 'with',
  'composer': 'music by',
  'cinematographer': 'filmed by',
  'editor': 'edited by',
  'producer': 'produced by',
};

// One person's part in one title.
class Credit {
  const Credit({
    required this.fold,
    required this.name,
    required this.role,
    required this.ord,
    required this.slug,
    this.part,
  });

  // A row of credits, with what the query didn't read given.
  Credit.from(Row r, {String? fold, String? name, String? slug})
    : fold = fold ?? r['fold'] as String,
      name = name ?? r['name'] as String,
      role = roleOf(r['role'] as int),
      ord = (r['ord'] as int?) ?? 0,
      slug = slug ?? r['slug'] as String,
      part = r['part'] as String?;

  final String fold, name, role, slug;
  final int ord;
  // The character played, where known.
  final String? part;
}

// A person found by a search: their name, folded name and how many titles they have.
typedef PersonHit = ({String fold, String name, int titles});

// Where a key's lasting id is (tool/build-db.mjs's stableIds): FNV-1a of its UTF-8, from 1 to
// _idSpace; the id is that or one of the next few, within _idWindow. The keys are a title's slug
// and a person's folded name. So no index on either is needed.
const _idWindow = 32;
const _idSpace = (1 << 23) - _idWindow;
@visibleForTesting
int idStart(String key) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(key)) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return 1 + h % _idSpace;
}

// A person's key: the fold the table keeps where it isn't their name in lower case.
const _key = 'coalesce(p.fold, lower(p.name))';

bool _hasPeople(Database db) =>
    db
        .select(
          "SELECT count(*) AS n FROM sqlite_master WHERE type = 'table' "
          "AND name IN ('persons', 'credits')",
        )
        .first['n'] ==
    2;

// A role by its number in the catalogue, which is its place in [roles].
String roleOf(int code) => code >= 0 && code < roles.length ? roles[code] : 'cast';

// The catalogue in use's database (main.dart sets it; tests set their own).
Database? Function()? peopleSource;

// The people of the catalogue in use, or null when it has none.
People? get people {
  final db = peopleSource?.call();
  if (db == null) return null;
  final p = People.of(db);
  return p.present ? p : null;
}

class People {
  People._(this.db) : present = _hasPeople(db);

  static final _of = Expando<People>();
  static People of(Database db) => _of[db] ??= People._(db);

  final Database db;
  final bool present;
  Database get _db => db;

  // The catalogue's file, for searches made away from the screen.
  late final String path =
      _db.select("SELECT file FROM pragma_database_list WHERE name = 'main'").first['file']
          as String;

  // A title's id by its slug, and a person's id and name by their key; null for one not in the
  // catalogue. Each is looked for only where the build put it (idStart).
  int? _titleId(String slug) {
    final from = idStart(slug);
    final found = _db.select('SELECT id FROM titles WHERE id BETWEEN ? AND ? AND slug = ?', [
      from,
      from + _idWindow - 1,
      slug,
    ]);
    return found.isEmpty ? null : found.first['id'] as int;
  }

  ({int id, String name})? _person(String fold) {
    final from = idStart(fold);
    final found = _db.select(
      'SELECT id, name FROM persons p WHERE id BETWEEN ? AND ? AND $_key = ?',
      [from, from + _idWindow - 1, fold],
    );
    if (found.isEmpty) return null;
    return (id: found.first['id'] as int, name: found.first['name'] as String);
  }

  // A title's people: directors, creators, writers, then cast in billing order. Read once for
  // each of the last titles asked about: a title page asks four times over (its facts, More from,
  // More info, whether it has any), and again as it's built afresh. Not to be changed.
  List<Credit> creditsOf(String slug) {
    final kept = _credits.remove(slug);
    if (kept != null) return _credits[slug] = kept;
    final id = _titleId(slug);
    final List<Credit> read = id == null
        ? const []
        : List.unmodifiable([
            for (final r in _db.select(
              'SELECT $_key AS fold, p.name, c.role, c.ord, c.part FROM credits c '
              'JOIN persons p ON p.id = c.person WHERE c.title = ? ORDER BY c.role, c.ord',
              [id],
            ))
              Credit.from(r, slug: slug),
          ]);
    if (_credits.length >= 64) _credits.remove(_credits.keys.first);
    return _credits[slug] = read;
  }

  final _credits = <String, List<Credit>>{};

  // For each person in [slug]'s credits, a few of the titles they're in besides it (up to [each]),
  // read in one go rather than a query a name: what a title page needs to tell which names lead
  // somewhere (person_page.dart's personHasTitles).
  Map<String, List<String>> othersOf(String slug, {int each = 8}) {
    final id = _titleId(slug);
    if (id == null) return const {};
    final out = <String, List<String>>{};
    for (final r in _db.select(
      'SELECT $_key AS fold, t.slug FROM ('
      '  SELECT c.person, c.title, row_number() OVER (PARTITION BY c.person) AS n FROM credits c'
      '  WHERE c.person IN (SELECT person FROM credits WHERE title = ?1) AND c.title != ?1'
      ') x JOIN titles t ON t.id = x.title JOIN persons p ON p.id = x.person WHERE x.n <= ?2',
      [id, each],
    )) {
      (out[r['fold'] as String] ??= []).add(r['slug'] as String);
    }
    return out;
  }

  // Everything one person has a part in, each part once.
  List<Credit> worksOf(String fold) {
    final who = _person(fold);
    if (who == null) return const [];
    return [
      for (final r in _db.select(
        'SELECT t.slug, c.role, c.ord, c.part FROM credits c JOIN titles t ON t.id = c.title '
        'WHERE c.person = ? ORDER BY c.role, c.ord',
        [who.id],
      ))
        Credit.from(r, fold: fold, name: who.name),
    ];
  }

  // The name a folded name is written as, or null for someone not in the catalogue.
  String? nameOf(String fold) => _person(fold)?.name;

  Set<String> slugsOf(String fold, {String? role}) {
    final who = _person(fold);
    if (who == null) return {};
    return {
      for (final r in _db.select(
        'SELECT DISTINCT t.slug FROM credits c JOIN titles t ON t.id = c.title '
        'WHERE c.person = ?1 AND (?2 IS NULL OR c.role = ?2)',
        [who.id, role == null ? null : roles.indexOf(role)],
      ))
        r['slug'] as String,
    };
  }

  // The titles with all of [folds] in them, or any of them.
  Set<String> slugsFor(List<String> folds, {bool any = false}) {
    Set<String>? out;
    for (final f in folds) {
      final mine = slugsOf(f);
      out = out == null ? mine : (any ? out.union(mine) : out.intersection(mine));
    }
    return out ?? const {};
  }

  // The first-billed director and lead actor of every title, for the sorts. Reading them goes
  // through the whole credits table, so it's done once, away from the screen: until they're in,
  // null, and the sorts go by each title's own credit; then [creditSearches] ticks and the lists
  // are sorted again.
  Map<String, String>? get directors => _firstsNow?.directors;
  Map<String, String>? get leads => _firstsNow?.leads;

  ({Map<String, String> directors, Map<String, String> leads})? get _firstsNow {
    final now = _firsts;
    if (now != null || _readingFirsts) return now;
    _readingFirsts = true;
    _firstsAway(path).then(
      (found) {
        _firsts = found;
        _keys = Expando<Map<String, String>>();
        creditSearches.value++;
      },
      onError: (Object _) {
        _firsts = (directors: const {}, leads: const {});
        // A page waiting on them is let go, as when they come.
        creditSearches.value++;
      },
    );
    return null;
  }

  ({Map<String, String> directors, Map<String, String> leads})? _firsts;
  bool _readingFirsts = false;

  // The same read here and now, for a test.
  @visibleForTesting
  void readFirstsNow() {
    _firsts = firstsFrom(_db);
    _keys = Expando<Map<String, String>>();
  }

  // On another thread, sent only the path (a closure here would take the database along).
  static Future<({Map<String, String> directors, Map<String, String> leads})> _firstsAway(
    String path,
  ) => Isolate.run(() => firstsIn(path));

  // Each title's first in the role: its ord 0, as the build counts from 0 (a title without one
  // falls back to its own credit, directorOf and leadOf). Both roles in one pass over credits.
  static ({Map<String, String> directors, Map<String, String> leads}) firstsIn(String path) {
    final db = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      return _hasPeople(db) ? firstsFrom(db) : (directors: const {}, leads: const {});
    } finally {
      db.close();
    }
  }

  static ({Map<String, String> directors, Map<String, String> leads}) firstsFrom(Database db) {
    final directors = <String, String>{}, leads = <String, String>{};
    final director = roles.indexOf('director'), cast = roles.indexOf('cast');
    for (final r in db.select(
      'SELECT t.slug, p.name, c.role FROM credits c JOIN titles t ON t.id = c.title '
      'JOIN persons p ON p.id = c.person WHERE c.ord = 0 AND c.role IN (?, ?)',
      [director, cast],
    )) {
      (r['role'] == director ? directors : leads)[r['slug'] as String] = r['name'] as String;
    }
    return (directors: directors, leads: leads);
  }

  List<PersonHit> find(String words, {int limit = 8}) => findIn(_db, words, limit: limit);

  // People whose names have every word typed at a word's start ("nolan", "chris nol"), most
  // titles first.
  static List<PersonHit> findIn(Database db, String words, {int limit = 8}) {
    final parts = foldName(words).split(' ').where((w) => w.isNotEmpty).toList();
    if (parts.isEmpty || parts.join().length < 3) return const [];
    final where = parts.map((_) => "(' ' || $_key) LIKE ? ESCAPE '\\'").join(' AND ');
    final args = [
      for (final p in parts) '% ${p.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%',
    ];
    return [
      for (final r in db.select(
        // Through every person once, then their credits (SQLite would go the other way).
        'SELECT $_key AS fold, p.name, count(DISTINCT c.title) n FROM persons p '
        'CROSS JOIN credits c ON c.person = p.id WHERE $where '
        'GROUP BY p.id ORDER BY n DESC, fold LIMIT ?',
        [...args, limit],
      ))
        (fold: r['fold'] as String, name: r['name'] as String, titles: r['n'] as int),
    ];
  }

  // The same search away from the screen, on the catalogue file at [path]: a name typed into
  // search or the filter panel shouldn't hold up the page.
  static Future<List<PersonHit>> findAway(String path, String words, {int limit = 8}) =>
      Isolate.run(() {
        final db = sqlite3.open(path, mode: OpenMode.readOnly);
        try {
          return _hasPeople(db) ? findIn(db, words, limit: limit) : const <PersonHit>[];
        } finally {
          db.close();
        }
      });
}

// Filing order by surname: "Christopher Nolan" files under N, then by the whole name, so one
// person's titles stay together. A suffix ("Jr.") isn't the surname.
const _suffixes = {'jr', 'sr', 'ii', 'iii', 'iv'};
String surnameKey(String name) {
  final words = foldName(name).split(' ').where((w) => w.isNotEmpty).toList();
  while (words.length > 1 && _suffixes.contains(words.last)) {
    words.removeLast();
  }
  return words.isEmpty ? '' : '${words.last} ${words.join(' ')}';
}

// A title's first director and lead actor: from the people table where there is one, else from
// what the title's row says (a film's director, a series' leads).
String? directorOf(Title m) => people?.directors?[m.slug] ?? m.director.firstOrNull;
String? leadOf(Title m) => people?.leads?[m.slug] ?? m.cast.firstOrNull;

// Each title's surname keys, kept until the people's firsts arrive (People.directors), when
// they're worked out again.
var _keys = Expando<Map<String, String>>();
String? _keyOf(Title m, String which, String? Function(Title) name) {
  final kept = _keys[m] ??= {};
  if (kept.containsKey(which)) return kept[which]!.isEmpty ? null : kept[which];
  final n = name(m);
  final key = n == null ? '' : surnameKey(n);
  kept[which] = key;
  return key.isEmpty ? null : key;
}

// For the sorts: by surname, titles with nobody known last, then by year within each person.
int byDirector(Title a, Title b) => _bySurname(a, b, 'director', directorOf);
int byLead(Title a, Title b) => _bySurname(a, b, 'lead', leadOf);
int _bySurname(Title a, Title b, String which, String? Function(Title) name) {
  final x = _keyOf(a, which, name), y = _keyOf(b, which, name);
  if (x == null || y == null) return (x == null ? 1 : 0) - (y == null ? 1 : 0);
  final c = x.compareTo(y);
  return c != 0 ? c : (a.year ?? 0).compareTo(b.year ?? 0);
}

// Titles found through anyone credited in them: a search's words that are names of people
// (at a word's start, "nolan", "chris nol"), by title, with the words each answered and who it
// was found by. Read away from the screen; until it's back, `creditHits` is null and the search
// shows titles by name alone, then [creditSearches] ticks and the page asks again.
typedef CreditHit = ({Set<String> words, String why});

final creditSearches = ValueNotifier<int>(0);
final _creditHits = <String, Map<String, CreditHit>?>{};

Map<String, CreditHit>? creditHits(String query) {
  final p = people;
  if (p == null) return null;
  final words = _searchWords(query);
  if (words.isEmpty) return const {};
  final key = '${identityHashCode(p.db)}|${words.join(' ')}';
  if (_creditHits.containsKey(key)) return _creditHits[key];
  if (_creditHits.length > 40) _creditHits.clear();
  _creditHits[key] = null;
  final path = p.path;
  Isolate.run(() => creditHitsIn(path, words)).then(
    (found) {
      _creditHits[key] = found;
      creditSearches.value++;
    },
    onError: (Object _) {
      _creditHits[key] = const {};
      // A page waiting on creditsPending says what it has, rather than wait for good.
      creditSearches.value++;
    },
  );
  return null;
}

// Whether the titles found through people for this search are still being looked for: a page
// waits for them before it says nothing was found.
bool creditsPending(String query) => people != null && creditHits(query) == null;

// A search's words long enough to be part of a name.
List<String> _searchWords(String query) => {
  for (final w in foldName(query).split(' '))
    if (w.length >= 3) w,
}.toList();

Map<String, CreditHit> creditHitsIn(String path, List<String> words) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    return _hasPeople(db) ? creditHitsFrom(db, words) : const {};
  } finally {
    db.close();
  }
}

// How many credits a search reads at most. The people answering the most words are read first, so
// a common surname ("khan") can't crowd out the one person a whole name ("shah rukh khan") means.
const _mostCredits = 60000;

@visibleForTesting
Map<String, CreditHit> creditHitsFrom(Database db, List<String> words) {
  // Each person whose name has a word of the search at a word's start, with the words they answer.
  final wordsOf = <int, Set<String>>{};
  for (final w in words) {
    final escaped = w.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}');
    for (final r in db.select(
      "SELECT p.id FROM persons p WHERE (' ' || $_key) LIKE ? ESCAPE '\\'",
      ['% $escaped%'],
    )) {
      (wordsOf[r['id'] as int] ??= {}).add(w);
    }
  }
  if (wordsOf.isEmpty) return const {};
  // Then their credits, those answering the most words first, a few hundred people at a time.
  final order = wordsOf.keys.toList()
    ..sort((a, b) => wordsOf[b]!.length.compareTo(wordsOf[a]!.length));
  // Each person's part in each title: the person answering most words says who it was found by.
  final byTitle = <String, Map<int, ({Set<String> words, String role, int ord, String name})>>{};
  var read = 0;
  for (var at = 0; at < order.length && read < _mostCredits; at += 500) {
    final some = order.sublist(at, (at + 500).clamp(0, order.length));
    for (final r in db.select(
      'SELECT t.slug, c.person, p.name, c.role, c.ord FROM credits c '
      'JOIN persons p ON p.id = c.person JOIN titles t ON t.id = c.title '
      'WHERE c.person IN (SELECT value FROM json_each(?))',
      [jsonEncode(some)],
    )) {
      read++;
      final slug = r['slug'] as String, person = r['person'] as int;
      final people = byTitle[slug] ??= {};
      final role = roleOf(r['role'] as int), ord = r['ord'] as int;
      final was = people[person];
      // A person credited twice (directed and wrote) is found by their first role.
      final first = was == null || roles.indexOf(role) < roles.indexOf(was.role);
      people[person] = (
        words: wordsOf[person]!,
        role: first ? role : was.role,
        ord: first ? ord : was.ord,
        name: r['name'] as String,
      );
    }
  }
  return {
    for (final MapEntry(key: slug, value: people) in byTitle.entries)
      slug: () {
        // Most words answered, then the first role, then the first billed.
        int rank(({Set<String> words, String role, int ord, String name}) p) =>
            -p.words.length * 100000 +
            (roles.contains(p.role) ? roles.indexOf(p.role) : 99) * 1000 +
            p.ord;
        final best = people.values.reduce((a, b) => rank(b) < rank(a) ? b : a);
        // Only one person's words count: "tom hanks" isn't Tom Cruise and Colin Hanks together.
        return (words: best.words, why: '${_foundBy[best.role] ?? 'with'} ${best.name}');
      }(),
  };
}

// Why each title in the search showing now was found, when it was through a person; read by
// the result rows (results_view.dart). Set by browse (filters.dart) with each search.
Map<String, String> creditedWhy = const {};

// The titles of [pool] a search finds through people and not by name: every word of the search
// is either a credited person's (at a word's start) or in the title. [found] are the ones found
// by name already.
List<Title> creditedTitles(String query, List<Title> pool, List<Title> found) {
  final hits = creditHits(query);
  if (hits == null || hits.isEmpty) {
    creditedWhy = const {};
    return const [];
  }
  final words = foldName(query).split(' ').where((w) => w.isNotEmpty).toList();
  final already = {for (final m in found) m.slug};
  final why = <String, String>{};
  final out = <Title>[];
  for (final m in pool) {
    final hit = hits[m.slug];
    if (hit == null || already.contains(m.slug)) continue;
    final title = foldName(m.title);
    final ok = words.every(
      (w) =>
          hit.words.contains(w) ||
          (' $title').contains(' $w') ||
          m.fold.contains(w) ||
          (m.year != null && '${m.year}' == w),
    );
    if (!ok) continue;
    out.add(m);
    why[m.slug] = hit.why;
  }
  creditedWhy = why;
  return out;
}
