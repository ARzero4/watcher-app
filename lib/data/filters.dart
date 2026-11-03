// The filter menu on All, Movies, Series and Anime, as src/lib/filters.js and browse.js. Every
// choice lives in the address, so the back button works.
import 'catalogue.dart';
import 'library.dart';
import 'names.dart';
import 'store.dart';

const _genreLabels = {
  'Film-Noir': 'Film noir',
  'Sci-Fi': 'Science fiction',
  'Game-Show': 'Game show',
  'Reality-TV': 'Reality TV',
  'Talk-Show': 'Talk show',
};
// "Silent" is filed as a genre in the source data, but it describes the picture.
const _notGenres = {'Silent'};

String genreLabel(String g) => _genreLabels[g] ?? g;
String slugOf(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');

String _decade(Title m) => '${(m.year! ~/ 10) * 10}';
List<String> _countryNames(Title m) => m.countries.map(regionName).toList();

const _formats = {'tv': 'TV series', 'film': 'Film', 'ova': 'OVA'};
const _viewing = {
  'not-started': 'Not started',
  'in-progress': 'In progress',
  'in-list': 'In my list',
};
const _types = {'movie': 'Movies', 'series': 'Series', 'anime': 'Anime'};

bool _viewingTest(String value, Title m, Store s) => switch (value) {
  'not-started' => !_started(s).contains(m.slug),
  'in-progress' => _started(s).contains(m.slug),
  _ => s.list.contains(m.slug),
};

// The titles with a place to resume from, worked out once for each change to the store rather
// than by looking through all progress for every title in the catalogue.
Store? _startedOf;
int _startedAt = -1;
Set<String> _startedSlugs = const {};

Set<String> _started(Store s) {
  if (!identical(s, _startedOf) || s.version != _startedAt) {
    _startedOf = s;
    _startedAt = s.version;
    _startedSlugs = {
      for (final k in s.progress.keys)
        if (s.resumeOf(k) != null) k.split('/').first,
    };
  }
  return _startedSlugs;
}

typedef FilterState = Map<String, List<String>>;

bool _only(List<String> values, String value) => values.length == 1 && values.first == value;
// On All, choosing just one type makes the page behave like that type's own page.
bool _isKind(String kind, FilterState state, String slug, String type) =>
    kind == slug || (kind == 'all' && _only(state['type']!, type));
bool _timed(String kind, FilterState state) =>
    _isKind(kind, state, 'movies', 'movie') ||
    (_isKind(kind, state, 'anime', 'anime') && _only(state['format']!, 'film'));

int _inOrder(Iterable<String> keys, Option a, Option b) {
  final list = keys.toList();
  return list.indexOf(a.value) - list.indexOf(b.value);
}

class Option {
  const Option(this.value, this.label, this.count);

  final String value, label;
  final int count;
}

class Group {
  const Group({
    required this.key,
    required this.label,
    required this.values,
    required this.labels,
    required this.order,
    this.when,
    this.single = false,
  });

  final String key, label;
  final bool single;
  final Iterable<String> Function(Title, Store) values;
  final Map<String, String> Function(List<Title>) labels;
  final int Function(Option, Option) order;
  final bool Function(String, FilterState)? when;
}

class Facet {
  const Facet(this.group, this.options, this.chosen);

  final Group group;
  final List<Option> options;
  final List<String> chosen;
}

int _byLabel(Option a, Option b) => a.label.compareTo(b.label);

final groups = <Group>[
  Group(
    key: 'type',
    label: 'Type',
    values: (m, _) => [m.type],
    labels: (_) => _types,
    order: (a, b) => _inOrder(_types.keys, a, b),
    when: (kind, _) => kind == 'all',
  ),
  Group(
    key: 'genre',
    label: 'Genre',
    values: (m, _) => m.genres.where((g) => !_notGenres.contains(g)).map(slugOf),
    labels: (pool) => {
      for (final m in pool)
        for (final g in m.genres) slugOf(g): genreLabel(g),
    },
    order: _byLabel,
  ),
  Group(
    key: 'decade',
    label: 'Decade',
    values: (m, _) => m.year != null ? [_decade(m)] : const [],
    labels: (pool) => {
      for (final m in pool)
        if (m.year != null) _decade(m): '${_decade(m)}s',
    },
    order: (a, b) => a.value.compareTo(b.value),
  ),
  Group(
    key: 'format',
    label: 'Format',
    values: (m, _) => [m.format],
    labels: (_) => _formats,
    order: (a, b) => _inOrder(_formats.keys, a, b),
    when: (kind, state) => _isKind(kind, state, 'anime', 'anime'),
  ),
  Group(
    key: 'country',
    label: 'Country',
    values: (m, _) => _countryNames(m).map(slugOf),
    labels: (pool) => {
      for (final m in pool)
        for (final c in _countryNames(m)) slugOf(c): c,
    },
    order: _byLabel,
  ),
  Group(
    key: 'viewing',
    label: 'Your viewing',
    single: true,
    values: (m, s) => _viewing.keys.where((v) => _viewingTest(v, m, s)),
    labels: (_) => _viewing,
    order: (a, b) => _inOrder(_viewing.keys, a, b),
  ),
];

// Titles with no value for a sort go last, whichever way it runs.
int Function(Title, Title) _by<T extends Comparable<Object>>(T? Function(Title) get, int dir) =>
    (a, b) {
      final x = get(a), y = get(b);
      if (x == null || y == null) return (x == null ? 1 : 0) - (y == null ? 1 : 0);
      return dir * x.compareTo(y);
    };

class Sort {
  const Sort(this.value, this.label, this.compare, {this.timed = false});

  final String value, label;
  final int Function(Title, Title) compare;
  final bool timed;
}

const defaultSort = 'popular';

final _sorts = <Sort>[
  Sort('popular', 'Most popular', _by<num>((m) => m.rank, 1)),
  Sort('title', 'Title, A to Z', _by<String>((m) => m.key, 1)),
  Sort('newest', 'Newest first', _by<num>((m) => m.year, -1)),
  Sort('oldest', 'Oldest first', _by<num>((m) => m.year, 1)),
  Sort('shortest', 'Shortest first', _by<num>((m) => m.runtime, 1), timed: true),
  Sort('longest', 'Longest first', _by<num>((m) => m.runtime, -1), timed: true),
];

List<Sort> sortsFor(String kind, FilterState state) =>
    _sorts.where((s) => !s.timed || _timed(kind, state)).toList();

String _sortOf(Map<String, String> params) => params['sort'] ?? defaultSort;

FilterState readFilters(Map<String, String> params) => {
  for (final g in groups)
    g.key: (params[g.key] ?? '').split(',').where((s) => s.isNotEmpty).toList(),
};

Map<String, String> writeFilters(Map<String, String> params, FilterState state, String sort) {
  final next = {...params};
  if (sort != defaultSort) {
    next['sort'] = sort;
  } else {
    next.remove('sort');
  }
  for (final g in groups) {
    final values = state[g.key] ?? const [];
    if (values.isNotEmpty) {
      next[g.key] = values.join(',');
    } else {
      next.remove(g.key);
    }
  }
  return next;
}

bool _matches(Title m, Group g, List<String> values, Store store) =>
    values.isEmpty || g.values(m, store).any(values.contains);

// Every group but `except` applied; counting options needs no sorting.
List<Title> _filterList(List<Title> pool, FilterState active, Store store, [String? except]) {
  final live = groups.where((g) => g.key != except && active[g.key]!.isNotEmpty).toList();
  if (live.isEmpty) return pool;
  return pool.where((m) => live.every((g) => _matches(m, g, active[g.key]!, store))).toList();
}

// Only relevant groups take effect, so a stale choice is ignored rather than emptying the list.
FilterState _activeFilters(String kind, FilterState state) => {
  for (final g in groups) g.key: g.when == null || g.when!(kind, state) ? state[g.key]! : const [],
};

// The options each relevant group offers, counted against every other choice. Options with
// nothing behind them are dropped unless chosen, and so is a group with nothing to choose.
List<Facet> facets(String kind, FilterState state, List<Title> pool, Store store) {
  final active = _activeFilters(kind, state);
  return [
    for (final g in groups)
      if (g.when == null || g.when!(kind, state))
        () {
          final counts = <String, int>{};
          for (final m in _filterList(pool, active, store, g.key)) {
            for (final v in g.values(m, store).toSet()) {
              counts[v] = (counts[v] ?? 0) + 1;
            }
          }
          final options =
              g
                  .labels(pool)
                  .entries
                  .map((e) => Option(e.key, e.value, counts[e.key] ?? 0))
                  .where((o) => o.count > 0 || active[g.key]!.contains(o.value))
                  .toList()
                ..sort(g.order);
          return Facet(g, options, active[g.key]!);
        }(),
  ].where((f) => f.options.length > 1 || f.chosen.isNotEmpty).toList();
}

// "Comedy or Horror, 1940s, in my list. Newest first."
String describe(FilterState active, String sort, List<Title> pool) {
  final parts = [
    for (final g in groups)
      if (active[g.key]!.isNotEmpty)
        () {
          final labels = g.labels(pool);
          final text = active[g.key]!.map((v) => labels[v] ?? v).join(' or ');
          return g.key == 'viewing' ? text.toLowerCase() : text;
        }(),
  ];
  final lead = parts.join(', ');
  final sorted = sort == defaultSort
      ? null
      : _sorts.where((s) => s.value == sort).firstOrNull?.label;
  return [
    if (lead.isNotEmpty) '${lead[0].toUpperCase()}${lead.substring(1)}.',
    if (sorted != null) '$sorted.',
  ].join(' ');
}

const kindTypes = {'movies': 'movie', 'series': 'series', 'anime': 'anime'};
const kindLabels = {'movies': 'Movies', 'series': 'Series', 'anime': 'Anime'};
const browsePaths = {'/all', '/movies', '/series', '/anime'};

// The kind a list shows: its own, or on All the one type chosen alone, which makes All behave
// like that kind's page (its columns, its programmes, its opening shelves on a phone).
String kindOf(String kind, Map<String, String> params) {
  if (kind != 'all') return kind;
  final type = params['type'] ?? '';
  for (final e in kindTypes.entries) {
    if (e.value == type) return e.key;
  }
  return kind;
}

// All with nothing but one type chosen: that kind's opening view, as a phone's chips show it.
bool opensKind(Map<String, String> params) => params.length == 1 && kindOf('all', params) != 'all';

// A phone has one list, the search page, and Movies, Series and Anime are its chips: /movies
// and the rest become All with that type chosen, keeping whatever else the address asked for.
Uri phoneAddress(Uri uri) {
  final type = kindTypes[uri.path.length > 1 ? uri.path.substring(1) : ''];
  if (type == null) return uri;
  return Uri(
    path: '/all',
    queryParameters: {
      'type': type,
      for (final e in uri.queryParameters.entries)
        if (e.key != 'type') e.key: e.value,
    },
  );
}

// Search goes by words, in any order: each word typed has to be somewhere in the title, the
// names (cast and crew) or the year, so "knight dark" finds The Dark Knight and "nolan batman"
// finds Nolan's Batman films. A word can also run across a title's spaces and hyphens.
final _wordGap = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
// Each title with its spaces and marks taken out, so "spiderman" finds Spider-Man.
final _joined = Expando<String>();

List<Title> search(String query, String programme, List<Title> list) {
  final q = fold(query.trim());
  if (q.isEmpty && programme.isEmpty) return list;
  final words = q.split(_wordGap).where((w) => w.isNotEmpty).toList();
  bool has(Title m, String w) =>
      m.fold.contains(w) ||
      m.credits.contains(w) ||
      (m.year != null && '${m.year}' == w) ||
      (_joined[m] ??= m.fold.replaceAll(_wordGap, '')).contains(w);
  return list.where((m) {
    if (programme.isNotEmpty && m.programme != programme) return false;
    if (q.isEmpty) return true;
    // Only marks, such as "&": matched as typed.
    if (words.isEmpty) return m.fold.contains(q) || m.credits.contains(q);
    return words.every((w) => has(m, w));
  }).toList();
}

// How well a title's name answers a search, best first: a name that is or starts with what was
// typed, then one with every word typed at the start of its words, then the rest (names in the
// cast, a year, or the letters inside a word, as "Cloverfield" holds "love").
int searchTier(Title m, String query) {
  final q = fold(query.trim());
  if (q.isEmpty) return 0;
  if (m.fold.startsWith(q)) return 0;
  final words = q.split(_wordGap).where((w) => w.isNotEmpty);
  if (words.isNotEmpty && words.every((w) => _atWordStart(m.fold, w))) return 1;
  return 2;
}

bool _atWordStart(String text, String word) {
  for (var i = text.indexOf(word); i >= 0; i = text.indexOf(word, i + 1)) {
    if (i == 0 || _wordGap.hasMatch(text[i - 1])) return true;
  }
  return false;
}

class Browsed {
  const Browsed({
    required this.q,
    required this.programme,
    required this.pool,
    required this.found,
    required this.state,
    required this.sort,
    required this.active,
    required this.results,
    required this.chosen,
  });

  final String q, programme, sort;
  final List<Title> pool, found, results;
  final FilterState state, active;
  final int chosen;

  bool get filtered => chosen > 0 || sort != defaultSort;
}

String? _lastKey;
Browsed? _last;

// Everything a list page shows, worked out from its kind and address. The header's filter
// menu asks for the same thing, so the last answer is kept.
Browsed browse(
  String kind,
  Map<String, String> params,
  Store store,
  List<Title> rows,
  int version,
) {
  final key = '$kind?$params#$version:${store.version}';
  if (key == _lastKey) return _last!;
  final q = params['q'] ?? '';
  final wanted = params['programme'] ?? '';
  final programme = kindOf(kind, params) == 'movies' && programmes.containsKey(wanted)
      ? wanted
      : '';
  final type = kindTypes[kind];
  final pool = type == null ? rows : rows.where((m) => m.type == type).toList();
  final found = search(q, programme, pool);
  final state = readFilters(params);
  final wantedSort = _sortOf(params);
  final sort = sortsFor(kind, state).any((s) => s.value == wantedSort) ? wantedSort : defaultSort;
  final active = _activeFilters(kind, state);
  final by = _sorts.firstWhere((s) => s.value == sort).compare;
  final tie = _sorts[1].compare;
  // A search in the usual order puts names that answer it first, popular first within each.
  final tiers = q.trim().isEmpty || sort != defaultSort
      ? null
      : {for (final m in found) m: searchTier(m, q)};
  final results = [..._filterList(found, active, store)]
    ..sort((a, b) {
      final t = tiers == null ? 0 : tiers[a]! - tiers[b]!;
      if (t != 0) return t;
      final c = by(a, b);
      return c != 0 ? c : tie(a, b);
    });
  _lastKey = key;
  return _last = Browsed(
    q: q,
    programme: programme,
    pool: pool,
    found: found,
    state: state,
    sort: sort,
    active: active,
    results: results,
    chosen: groups.fold(0, (n, g) => n + active[g.key]!.length),
  );
}

// The address for a new set of choices on this kind's page.
String filterHref(String kind, Map<String, String> params, FilterState state, String sort) {
  final next = writeFilters(params, state, sort);
  return Uri(path: '/$kind', queryParameters: next.isEmpty ? null : next).toString();
}

FilterState noFilters() => {for (final g in groups) g.key: const []};
