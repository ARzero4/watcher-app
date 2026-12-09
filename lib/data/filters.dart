// The filter menu on All, Movies, Series and Anime, as src/lib/filters.js and browse.js. Every
// choice lives in the address, so the back button works.
import 'dart:isolate';
import 'dart:math';

import 'catalogue.dart';
import 'dub_names.dart';
import 'library.dart';
import 'names.dart';
import 'people.dart';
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

// An option left out ("not Horror") is kept in the address with a dash before it, as
// `genre=-horror`, so the addresses from before still read as they did.
const _notMark = '-';
bool isLeftOut(String value) => value.startsWith(_notMark);
String plainValue(String value) => isLeftOut(value) ? value.substring(1) : value;
String leftOut(String value) => '$_notMark$value';

// A name's slug without a dash at either end, which would read as one left out ("&TV").
String _cleanSlug(String s) => slugOf(s).replaceAll(_endDashes, '');
final _endDashes = RegExp(r'^-+|-+$');

// A group's values for a title come as a list with each value once, and the panel counts every
// title for every group each time a choice changes: so the lists are made once and shared, not
// made again for each title at each count. One value's list is the same list for every title
// with it, and a decade's name is made once.
final _ones = <String, List<String>>{};
List<String> _one(String value) => _ones[value] ??= List.unmodifiable([value]);
final _decades = <int, String>{};
String _decade(Title m) {
  final d = (m.year! ~/ 10) * 10;
  return _decades[d] ??= '$d';
}

// The same few genres, countries and networks name thousands of titles: each name's slug is
// worked out once, not once for every title that has it.
final _slugs = <String, String>{}, _countrySlugOf = <String, String>{};
final _networkSlugOf = <String, String>{};
String _slugOnce(String name) => _slugs[name] ??= slugOf(name);
String _countrySlug(String code) => _countrySlugOf[code] ??= slugOf(regionName(code));
String _networkSlug(String name) => _networkSlugOf[name] ??= _cleanSlug(name);

// Worked out once for each title, as every count in the panel asks again.
final _genreSlugs = Expando<List<String>>();
List<String> _genresOf(Title m) => _genreSlugs[m] ??= {
  for (final g in m.genres)
    if (!_notGenres.contains(g)) _slugOnce(g),
}.toList();
final _countrySlugs = Expando<List<String>>();
List<String> _countriesOf(Title m) =>
    _countrySlugs[m] ??= {for (final c in m.countries) _countrySlug(c)}.toList();
// Side by side with the networks' names (the labels read them in step); _networkValues has each
// once.
final _networkSlugs = Expando<List<String>>();
List<String> _networksOf(Title m) => m.networks.isEmpty
    ? const []
    : _networkSlugs[m] ??= [for (final n in m.networks) _networkSlug(n)];
final _networkSets = Expando<List<String>>();
List<String> _networkValues(Title m) {
  final all = _networksOf(m);
  return all.length < 2 ? all : _networkSets[m] ??= all.toSet().toList();
}

// The catalogue's languages are TMDB's codes, two of which the list of names doesn't name.
const _languageLabels = {'cn': 'Cantonese', 'xx': 'No spoken language'};
String languageLabel(String code) => _languageLabels[code] ?? languageNames[code] ?? code;

// A film's length, and how many seasons a series has.
const _lengths = {'short': 'Under 90 minutes', 'mid': '90 to 120 minutes', 'long': 'Over 2 hours'};
const _seasons = {'one': 'One season', 'few': '2 to 4 seasons', 'many': '5 or more seasons'};

List<String> _lengthOf(Title m) {
  final r = m.runtime;
  if (m.series || r == null || r <= 0) return const [];
  return r < 90
      ? const ['short']
      : r <= 120
      ? const ['mid']
      : const ['long'];
}

List<String> _seasonsOf(Title m) {
  final s = m.seasons;
  if (!m.series || s == null || s <= 0) return const [];
  return s == 1
      ? const ['one']
      : s <= 4
      ? const ['few']
      : const ['many'];
}

// A score's floors, highest first: 7.4 is in "7 and up" and "6 and up".
List<String> _floorsOf(Title m) {
  if (!m.rated) return const [];
  final s = m.score!;
  return s >= 8
      ? const ['8', '7', '6']
      : s >= 7
      ? const ['7', '6']
      : s >= 6
      ? const ['6']
      : const [];
}

const _formats = {'tv': 'TV series', 'film': 'Film', 'ova': 'OVA'};
const _ratingFloors = {'8': '8 and up', '7': '7 and up', '6': '6 and up'};
const _viewing = {
  'not-seen': 'Not seen yet',
  'in-progress': 'In progress',
  'in-list': 'In my list',
  // From before Not seen yet: an address that has it still works, but it isn't offered, as
  // leaving out In progress says the same.
  'not-started': 'Not started',
};
const _retired = {'not-started'};
const _types = {'movie': 'Movies', 'series': 'Series', 'anime': 'Anime'};

// The viewing values a title has, in _viewing's order: one shared list for each of the sixteen
// ways they can fall.
final _viewingLists = List<List<String>>.generate(16, (bits) {
  final keys = _viewing.keys.toList();
  return List.unmodifiable([
    for (var i = 0; i < keys.length; i++)
      if (bits & (1 << i) != 0) keys[i],
  ]);
});

List<String> _viewingOf(Title m, Store s) {
  final marks = _marks(s);
  final started = marks.started.contains(m.slug);
  // In _viewing's order: not seen, in progress, in my list, not started.
  final bits =
      (marks.seen.contains(m.slug) ? 0 : 1) |
      (started ? 2 : 0) |
      (marks.listed.contains(m.slug) ? 4 : 0) |
      (started ? 0 : 8);
  return _viewingLists[bits];
}

typedef _Marks = ({Set<String> started, Set<String> seen, Set<String> listed});

// The titles with a place to resume from, and those with any progress at all (started, finished
// or cleared), worked out once for each change to the store rather than by looking through all
// progress for every title in the catalogue. "Mark as not watched" takes a title back out of
// seen, until it's played again after that. One only cleared isn't seen (Store.played).
Store? _marksOf;
int _marksAt = -1;
_Marks _marked = (started: const {}, seen: const {}, listed: const {});

_Marks _marks(Store s) {
  if (!identical(s, _marksOf) || s.shape != _marksAt) {
    final started = <String>{}, seen = <String>{};
    // When each title was last played, and when one was marked as not watched.
    final played = <String, num>{}, unmarked = <String, num>{};
    num at(Object? v) => v is Map ? (v['updated'] as num?) ?? 0 : 0;
    for (final MapEntry(key: k, value: v) in s.progress.entries) {
      // Marked as watched by hand counts as seen.
      if (k.startsWith('#seen/')) {
        final slug = k.substring('#seen/'.length);
        if (s.watched(slug)) {
          seen.add(slug);
        } else {
          unmarked[slug] = at(v);
        }
        continue;
      }
      if (k.startsWith('#')) continue;
      final slug = k.split('/').first;
      if (s.resumeOf(k) != null) started.add(slug);
      // Cleared or taken out of Continue watching, and nothing more: not seen.
      if (!s.played(k)) continue;
      seen.add(slug);
      if (at(v) > (played[slug] ?? -1)) played[slug] = at(v);
    }
    for (final MapEntry(key: slug, value: marked) in unmarked.entries) {
      if (marked > (played[slug] ?? 0)) seen.remove(slug);
    }
    _marksOf = s;
    _marksAt = s.shape;
    // My list as a set: every title of the catalogue is looked up in it at each count.
    _marked = (started: started, seen: seen, listed: s.list.toSet());
  }
  return _marked;
}

typedef FilterState = Map<String, List<String>>;

bool _only(List<String> values, String value) => values.length == 1 && values.first == value;
// On All, choosing just one type makes the page behave like that type's own page.
bool _isKind(String kind, FilterState state, String slug, String type) =>
    kind == slug || (kind == 'all' && _only(state['type']!, type));
int _inOrder(Iterable<String> keys, Option a, Option b) {
  final list = keys.toList();
  return list.indexOf(a.value) - list.indexOf(b.value);
}

class Option {
  const Option(this.value, this.label, this.count, [this.total = -1]);

  final String value, label;
  // How many titles it gives with the other choices as they are, and how many it has in all.
  final int count, total;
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
    this.more = false,
  });

  final String key, label;
  final bool single;
  // Behind "More filters" in the panel, open there when one of its options is chosen.
  final bool more;
  // A title's values, each once.
  final List<String> Function(Title, Store) values;
  final Map<String, String> Function(List<Title>) labels;
  final int Function(Option, Option) order;
  final bool Function(String, FilterState)? when;
}

class Facet {
  const Facet(this.group, this.options, this.chosen);

  final Group group;
  final List<Option> options;
  // As in the address: an option left out has its dash.
  final List<String> chosen;
}

int _byLabel(Option a, Option b) => a.label.compareTo(b.label);
// The most used first, counted over every title, so the ones on show stay put as other choices
// change their counts.
int _byUse(Option a, Option b) => a.total != b.total ? b.total - a.total : _byLabel(a, b);

final groups = <Group>[
  Group(
    key: 'type',
    label: 'Type',
    values: (m, _) => _one(m.type),
    labels: (_) => _types,
    order: (a, b) => _inOrder(_types.keys, a, b),
    when: (kind, _) => kind == 'all',
  ),
  Group(
    key: 'genre',
    label: 'Genre',
    values: (m, _) => _genresOf(m),
    labels: (pool) => {
      for (final m in pool)
        for (final g in m.genres) _slugOnce(g): genreLabel(g),
    },
    order: _byUse,
  ),
  // Years are chosen as a range, `from` and `to`; the decades are quick picks for it, and are
  // counted here. An address from before the range may still name decades.
  Group(
    key: 'decade',
    label: 'Years',
    values: (m, _) => m.year != null ? _one(_decade(m)) : const [],
    labels: (pool) => {
      for (final m in pool)
        if (m.year != null) _decade(m): '${_decade(m)}s',
    },
    order: (a, b) => b.value.compareTo(a.value),
  ),
  Group(
    key: 'length',
    label: 'Length',
    values: (m, _) => _lengthOf(m),
    labels: (_) => _lengths,
    order: (a, b) => _inOrder(_lengths.keys, a, b),
    when: (kind, state) => !_isKind(kind, state, 'series', 'series'),
    more: true,
  ),
  Group(
    key: 'seasons',
    label: 'Seasons',
    values: (m, _) => _seasonsOf(m),
    labels: (_) => _seasons,
    order: (a, b) => _inOrder(_seasons.keys, a, b),
    when: (kind, state) => !_isKind(kind, state, 'movies', 'movie'),
    more: true,
  ),
  Group(
    key: 'format',
    label: 'Format',
    values: (m, _) => _one(m.format),
    labels: (_) => _formats,
    order: (a, b) => _inOrder(_formats.keys, a, b),
    when: (kind, state) => _isKind(kind, state, 'anime', 'anime'),
    more: true,
  ),
  // A score out of 10, as a floor: a title of 7.4 is in "7 and up" and "6 and up". Only titles
  // with enough votes count; a catalogue with no scores shows no such group.
  Group(
    key: 'rating',
    label: 'Rating',
    single: true,
    values: (m, _) => _floorsOf(m),
    labels: (pool) => pool.any((m) => m.rated) ? _ratingFloors : const {},
    order: (a, b) => b.value.compareTo(a.value),
  ),
  Group(
    key: 'language',
    label: 'Language',
    values: (m, _) => m.language == null ? const [] : _one(m.language!),
    labels: (pool) => {
      for (final m in pool)
        if (m.language != null) m.language!: languageLabel(m.language!),
    },
    order: _byUse,
  ),
  Group(
    key: 'country',
    label: 'Country',
    values: (m, _) => _countriesOf(m),
    labels: (pool) => {
      for (final m in pool)
        for (final c in m.countries) _countrySlug(c): regionName(c),
    },
    order: _byUse,
    more: true,
  ),
  Group(
    key: 'network',
    label: 'Network',
    values: (m, _) => _networkValues(m),
    labels: (pool) => {
      for (final m in pool)
        if (m.networks.isNotEmpty)
          for (final (i, n) in m.networks.indexed) _networksOf(m)[i]: n,
    },
    order: _byUse,
    when: (kind, state) => !_isKind(kind, state, 'movies', 'movie'),
    more: true,
  ),
  Group(
    key: 'viewing',
    label: 'Your viewing',
    single: true,
    values: _viewingOf,
    labels: (_) => _viewing,
    order: (a, b) => _inOrder(_viewing.keys, a, b),
  ),
];

// The years chosen, kept in the address apart from the groups.
const _yearKeys = ['from', 'to'];
// People chosen (folded names, people.dart), and whether titles need all of them or any.
const peopleKeys = ['people', 'peoplemode'];
// A keyword of the titles' details ("based on novel or book"), from a title page's chips: one,
// kept whole, as a keyword may have a comma.
const keywordKey = 'keyword';
// Every key of the address that is a filter.
final filterKeys = [for (final g in groups) g.key, ..._yearKeys, ...peopleKeys, keywordKey];

// Titles with no value for a sort go last, whichever way it runs.
int Function(Title, Title) _by<T extends Comparable<Object>>(T? Function(Title) get, int dir) =>
    (a, b) {
      final x = get(a), y = get(b);
      if (x == null || y == null) return (x == null ? 1 : 0) - (y == null ? 1 : 0);
      return dir * x.compareTo(y);
    };

class Sort {
  const Sort(this.value, this.label, this.compare);

  final String value, label;
  final int Function(Title, Title) compare;
}

const defaultSort = 'popular';
// Sorts no longer offered (the Length filter does what Shortest and Longest did): an address or
// the filters kept from before with one sorts the usual way.
const _retiredSorts = {'shortest', 'longest'};

// Highest rated puts titles with too few votes after the rest; Recently added is by the day a
// title came into Watcher, the newest films first among those that came the same day.
int _byScore(Title a, Title b) {
  if (a.rated != b.rated) return a.rated ? -1 : 1;
  if (!a.rated) return a.rank.compareTo(b.rank);
  final s = b.score!.compareTo(a.score!);
  return s != 0 ? s : (b.votes ?? 0).compareTo(a.votes ?? 0);
}

int _byArrival(Title a, Title b) {
  final d = (b.added ?? 0).compareTo(a.added ?? 0);
  if (d != 0) return d;
  final y = (b.year ?? 0).compareTo(a.year ?? 0);
  return y != 0 ? y : a.rank.compareTo(b.rank);
}

final _sorts = <Sort>[
  Sort('popular', 'Most popular', _by<num>((m) => m.rank, 1)),
  Sort('rated', 'Highest rated', _byScore),
  Sort('added', 'Recently added', _byArrival),
  Sort('title', 'Title, A to Z', _by<String>((m) => m.key, 1)),
  Sort('newest', 'Newest first', _by<num>((m) => m.year, -1)),
  Sort('oldest', 'Oldest first', _by<num>((m) => m.year, 1)),
  Sort('director', 'Director, A to Z', byDirector),
  Sort('lead', 'Lead actor, A to Z', byLead),
];

List<Sort> sortsFor(String kind, FilterState state) =>
    _sorts.where((s) => _bySomeone(s.value, kind, state)).toList();

// By director for anything but series; by lead actor wherever there's cast to go by: series
// always (their rows name their leads), films only with the catalogue's people.
bool _bySomeone(String sort, String kind, FilterState state) => switch (sort) {
  'director' => !_isKind(kind, state, 'series', 'series'),
  'lead' => people != null || !_isKind(kind, state, 'movies', 'movie'),
  _ => true,
};

String sortLabel(String sort) => _sorts.where((s) => s.value == sort).firstOrNull?.label ?? sort;

String _sortOf(Map<String, String> params) => params['sort'] ?? defaultSort;

FilterState readFilters(Map<String, String> params) {
  List<String> listOf(String key) =>
      (params[key] ?? '').split(',').where((s) => s.isNotEmpty && s != _notMark).toSet().toList();
  final state = {for (final g in groups) g.key: listOf(g.key)};
  int? year(String key) => int.tryParse(params[key] ?? '');
  var from = year('from'), to = year('to');
  // An address from before the range chose decades: it takes the years they cover.
  final decades = state['decade']!.map(int.tryParse).whereType<int>().toList();
  if (from == null && to == null && decades.isNotEmpty) {
    from = decades.reduce(min);
    to = decades.reduce(max) + 9;
  }
  if (from != null && to != null && from > to) (from, to) = (to, from);
  return {
    ...state,
    'decade': const [],
    'from': [if (from != null) '$from'],
    'to': [if (to != null) '$to'],
    for (final k in peopleKeys) k: listOf(k),
    keywordKey: [if (params[keywordKey]?.trim() case final k? when k.isNotEmpty) k],
  };
}

Map<String, String> writeFilters(Map<String, String> params, FilterState state, String sort) {
  final next = {...params};
  if (sort != defaultSort) {
    next['sort'] = sort;
  } else {
    next.remove('sort');
  }
  for (final key in filterKeys) {
    final values = state[key] ?? const [];
    if (values.isNotEmpty) {
      next[key] = values.join(',');
    } else {
      next.remove(key);
    }
  }
  return next;
}

// The years chosen, either end open; null when there's no range.
({int? from, int? to})? yearsOf(FilterState state) {
  final from = int.tryParse(state['from']?.firstOrNull ?? '');
  final to = int.tryParse(state['to']?.firstOrNull ?? '');
  return from == null && to == null ? null : (from: from, to: to);
}

bool _inYears(Title m, ({int? from, int? to}) years) {
  final y = m.year;
  return y != null &&
      (years.from == null || y >= years.from!) &&
      (years.to == null || y <= years.to!);
}

// The decade the years are exactly, which lights its quick pick.
String? decadeOf(FilterState state) {
  final years = yearsOf(state);
  final from = years?.from;
  return from != null && from % 10 == 0 && years!.to == from + 9 ? '$from' : null;
}

// "1940s", "1980 to 1995", "from 1980", "up to 1960".
String yearsLabel(({int? from, int? to}) years) {
  final (from, to) = (years.from, years.to);
  if (from != null && to != null) {
    if (from % 10 == 0 && to == from + 9) return '${from}s';
    return from == to ? '$from' : '$from to $to';
  }
  return from != null ? 'from $from' : 'up to $to';
}

// Whether a title passes a group's choices: one of those chosen, if any, and none left out.
bool _matches(Title m, Group g, List<String> values, Store store) {
  if (values.isEmpty) return true;
  // A few values at most: a list is as quick to look through as a set, without making one.
  final has = g.values(m, store);
  var wanted = false, any = false;
  for (final v in values) {
    if (isLeftOut(v)) {
      if (has.contains(v.substring(1))) return false;
    } else {
      wanted = true;
      if (!any && has.contains(v)) any = true;
    }
  }
  return !wanted || any;
}

// Every choice applied, the years too.
List<Title> _filterList(List<Title> pool, FilterState active, Store store) {
  final live = groups.where((g) => active[g.key]!.isNotEmpty).toList();
  final years = yearsOf(active);
  final who = _peopleIn(active);
  final about = _keywordIn(active);
  if (live.isEmpty && years == null && who == null && about == null) return pool;
  return pool
      .where(
        (m) =>
            (who == null || who.contains(m.slug)) &&
            (about == null || about.contains(m.slug)) &&
            (years == null || _inYears(m, years)) &&
            live.every((g) => _matches(m, g, active[g.key]!, store)),
      )
      .toList();
}

// How many of a search's titles are of each type ("movie", "series", "anime"), with every
// filter but the type applied: the counts on search's kind chips, which narrow by type.
Map<String, int> typeCounts(Browsed view, Store store) {
  if (_typeCountsFor case (final v, final shape) when identical(v, view) && shape == store.shape) {
    return _typeCounts;
  }
  final counts = <String, int>{};
  for (final m in _filterList(view.found, {...view.active, 'type': const []}, store)) {
    counts[m.type] = (counts[m.type] ?? 0) + 1;
  }
  _typeCountsFor = (view, store.shape);
  return _typeCounts = counts;
}

(Browsed, int)? _typeCountsFor;
Map<String, int> _typeCounts = const {};

// The titles with the people chosen, or null when none are (or the catalogue has none).
Set<String>? _peopleIn(FilterState active) {
  final chosen = active['people'] ?? const [];
  final p = people;
  if (chosen.isEmpty || p == null) return null;
  return p.slugsFor(chosen, any: (active['peoplemode'] ?? const []).contains('any'));
}

// The titles with the keyword chosen, or null when none is. Until they're read (away from the
// screen, keywordTitles), none.
Set<String>? _keywordIn(FilterState active) {
  final k = (active[keywordKey] ?? const []).firstOrNull;
  if (k == null) return null;
  return keywordTitles(k) ?? const {};
}

// The titles whose details list a keyword, by slug, read from the catalogue in use away from the
// screen: null until they're there, when [creditSearches] ticks and the page asks again. A few
// kept.
final _keywords = <String, Set<String>?>{};
Object? _keywordsFrom;

Set<String>? keywordTitles(String keyword) {
  final c = catalogueSource?.call();
  if (c == null || c.closed) return const {};
  final k = keyword.trim().toLowerCase();
  if (!identical(c, _keywordsFrom) || _keywords.length > 20) {
    _keywords.clear();
    _keywordsFrom = c;
  }
  if (_keywords.containsKey(k)) return _keywords[k];
  _keywords[k] = null;
  _slugsAway(c.path, k).then(
    (found) {
      if (!identical(_keywordsFrom, c)) return;
      _keywords[k] = found;
      creditSearches.value++;
    },
    onError: (Object _) {
      if (identical(_keywordsFrom, c)) _keywords[k] = const {};
      creditSearches.value++;
    },
  );
  return null;
}

// Its own function, so what's sent to the other thread is only the path and the keyword.
Future<Set<String>> _slugsAway(String path, String keyword) =>
    Isolate.run(() => Catalogue.slugsWithKeyword(path, keyword));

// Only relevant groups take effect, so a stale choice is ignored rather than emptying the list.
FilterState _activeFilters(String kind, FilterState state) => {
  for (final g in groups)
    g.key: g.when == null || g.when!(kind, state) ? state[g.key] ?? const [] : const [],
  for (final k in _yearKeys) k: state[k] ?? const [],
  for (final k in peopleKeys) k: state[k] ?? const [],
  keywordKey: state[keywordKey] ?? const [],
};

// What's worked out from the list alone, kept for the last list asked about: it changes only with
// a search, the catalogue or the store, not as filters are picked. How many titles each option
// has in all, and each group's names for its options.
String? _poolKey;
Map<String, Map<String, int>> _totals = const {};
final _labels = <String, Map<String, String>>{};

void _readPool(List<Title> pool, Store store) {
  final key =
      '${pool.length}:${identityHashCode(pool.firstOrNull)}:${identityHashCode(pool.lastOrNull)}'
      ':${identityHashCode(store)}:${store.shape}';
  if (key == _poolKey) return;
  _poolKey = key;
  _labels.clear();
  final totals = {for (final g in groups) g.key: <String, int>{}};
  for (final m in pool) {
    for (final g in groups) {
      final counts = totals[g.key]!;
      for (final v in g.values(m, store)) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
    }
  }
  _totals = totals;
}

// The options each relevant group offers, each counted against every other choice. An option
// that would give nothing keeps its place, to be shown dimmed, so options don't jump about as
// others are picked; one with nothing behind it at all is dropped unless chosen, and so is a
// group with nothing to choose.
// The panel is built again whenever the address, the catalogue or the store changes, often with
// the same choices: the last answer is kept for those.
Object? _facetsKey;
List<Facet> _facetsLast = const [];

List<Facet> facets(String kind, FilterState state, List<Title> pool, Store store) {
  final key = (
    kind,
    [for (final e in state.entries) '${e.key}=${e.value.join(',')}'].join('&'),
    identityHashCode(pool),
    pool.length,
    identityHashCode(store),
    store.shape,
  );
  if (key == _facetsKey) return _facetsLast;
  final answer = _facets(kind, state, pool, store);
  _facetsKey = key;
  return _facetsLast = answer;
}

List<Facet> _facets(String kind, FilterState state, List<Title> pool, Store store) {
  final active = _activeFilters(kind, state);
  _readPool(pool, store);
  final shown = [
    for (final g in groups)
      if (g.when == null || g.when!(kind, state)) g,
  ];
  final live = [
    for (final g in groups)
      if (active[g.key]!.isNotEmpty) g,
  ];
  final years = yearsOf(active);
  // One pass over the list: a title that passes every choice counts for every group; one that
  // fails a single group's choice counts for that group only, as its options are counted against
  // the other choices; one that fails two counts for none. The years are the decade group's.
  final counts = {for (final g in shown) g.key: <String, int>{}};
  for (final m in pool) {
    String? failed;
    var fails = 0;
    if (years != null && !_inYears(m, years)) {
      failed = 'decade';
      fails = 1;
    }
    for (final g in live) {
      if (_matches(m, g, active[g.key]!, store)) continue;
      failed = g.key;
      if (++fails > 1) break;
    }
    if (fails > 1) continue;
    for (final g in shown) {
      if (failed != null && g.key != failed) continue;
      final c = counts[g.key]!;
      for (final v in g.values(m, store)) {
        c[v] = (c[v] ?? 0) + 1;
      }
    }
  }
  return [
    for (final g in shown)
      () {
        final chosen = active[g.key]!.map(plainValue).toSet();
        final total = _totals[g.key]!;
        final count = counts[g.key]!;
        final options =
            (_labels[g.key] ??= g.labels(pool)).entries
                .map((e) => Option(e.key, e.value, count[e.key] ?? 0, total[e.key] ?? 0))
                .where(
                  (o) => chosen.contains(o.value) || (o.total > 0 && !_retired.contains(o.value)),
                )
                .toList()
              ..sort(g.order);
        return Facet(g, options, active[g.key]!);
      }(),
  ].where((f) {
    if (f.chosen.isNotEmpty || (f.group.key == 'decade' && years != null)) return true;
    return f.options.where((o) => o.total > 0).length > 1;
  }).toList();
}

// What a choice is called: the option's name, or "not" and its name when it's left out.
String _named(String value, Map<String, String> labels) {
  final name = labels[plainValue(value)] ?? plainValue(value);
  return isLeftOut(value) ? 'not $name' : name;
}

// "Comedy or Horror, not Drama, 1940s, in my list. Newest first."
String describe(FilterState active, String sort, List<Title> pool) {
  final years = yearsOf(active);
  final parts = [
    for (final g in groups)
      if (g.key == 'decade' && years != null)
        yearsLabel(years)
      else if (active[g.key]!.isNotEmpty)
        () {
          final labels = g.labels(pool);
          final values = active[g.key]!;
          final text = [
            values.where((v) => !isLeftOut(v)).map((v) => _named(v, labels)).join(' or '),
            for (final v in values.where(isLeftOut)) _named(v, labels),
          ].where((t) => t.isNotEmpty).join(', ');
          return g.key == 'viewing' ? text.toLowerCase() : text;
        }(),
  ];
  final lead = parts.join(', ');
  final sorted = sort == defaultSort ? null : sortLabel(sort);
  return [if (lead.isNotEmpty) '${_capital(lead)}.', if (sorted != null) '$sorted.'].join(' ');
}

// A tap on an option: chosen, then left out ("not Horror"), then neither. Holding it (a long
// press, or OK held on a remote) leaves it out at once, or brings it back from being left out.
// An empty value is a single group's Anything.
FilterState pick(FilterState state, Group g, String value, {bool hold = false}) {
  if (value.isEmpty) return {...state, g.key: const []};
  final current = state[g.key] ?? const <String>[];
  final on = current.contains(value), off = current.contains(leftOut(value));
  // A tap turns it on, and a second tap off; a hold (or a right click) leaves it out.
  final next = hold
      ? (off ? null : leftOut(value))
      : on || off
      ? null
      : value;
  return {
    ...state,
    g.key: [if (!g.single) ...current.where((v) => plainValue(v) != value), ?next],
  };
}

FilterState withYears(FilterState state, int? from, int? to) {
  if (from != null && to != null && from > to) (from, to) = (to, from);
  return {
    ...state,
    'decade': const [],
    'from': [if (from != null) '$from'],
    'to': [if (to != null) '$to'],
  };
}

// One thing chosen, as the chips above the results show it.
class Choice {
  const Choice(this.key, this.value, this.label, {this.left = false});

  // A group's key, "years" or "sort".
  final String key, value, label;
  // Left out: "not" this.
  final bool left;
}

// Everything chosen, in the panel's order, the sort last. `withType` false leaves out the
// type, which a phone's chips show already.
List<Choice> choicesOf(Browsed view, {bool withType = true}) {
  final years = yearsOf(view.active);
  final choices = <Choice>[];
  for (final g in groups) {
    if (g.key == 'decade') {
      if (years != null) choices.add(Choice('years', '', _capital(yearsLabel(years))));
      continue;
    }
    final values = view.active[g.key]!;
    if (values.isEmpty || (!withType && g.key == 'type')) continue;
    final labels = g.labels(view.pool);
    for (final v in values) {
      final name = labels[plainValue(v)] ?? plainValue(v);
      choices.add(Choice(g.key, v, name, left: isLeftOut(v)));
    }
  }
  final p = people;
  if (p != null) {
    for (final f in view.active['people'] ?? const <String>[]) {
      choices.add(Choice('people', f, p.nameOf(f) ?? f));
    }
  }
  for (final k in view.active[keywordKey] ?? const <String>[]) {
    choices.add(Choice(keywordKey, k, _capital(k)));
  }
  if (view.sort != defaultSort) choices.add(Choice('sort', view.sort, sortLabel(view.sort)));
  return choices;
}

String _capital(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

// The choices with one taken off. The sort's goes back to the usual order, outside this.
FilterState without(FilterState state, Choice c) => switch (c.key) {
  'years' => withYears(state, null, null),
  'sort' => state,
  _ => {...state, c.key: (state[c.key] ?? const []).where((v) => v != c.value).toList()},
};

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

// Words too common to find a person by.
const _little = {'the', 'a', 'an', 'and', 'of', 'in', 'on', 'to', 'for'};

const _roman = ['i', 'ii', 'iii', 'iv', 'v', 'vi', 'vii', 'viii', 'ix', 'x', 'xi', 'xii'];

// A sequel's number written the other way: "2" for "ii", "ii" for "2". Null for other words.
String? _otherNumber(String w) {
  final n = int.tryParse(w);
  if (n != null) return n >= 2 && n <= _roman.length ? _roman[n - 1] : null;
  final at = _roman.indexOf(w);
  return at >= 1 ? '${at + 1}' : null;
}

// For a search that found nothing: the title whose name is nearest the words typed, by a few
// letters, the most popular first. Null when none is near enough.
String? didYouMean(String query, List<Title> list) {
  final q = fold(query.trim());
  if (q.length < 3) return null;
  final most = q.length <= 5 ? 1 : (q.length <= 10 ? 2 : 3);
  Title? best;
  var bestApart = most + 1;
  for (final m in list) {
    if (m.folder) continue;
    final name = m.fold;
    if ((name.length - q.length).abs() > most) continue;
    final apart = _apart(name, q, bestApart);
    if (apart < bestApart || (apart == bestApart && best != null && m.rank < best.rank)) {
      if (apart <= most) {
        best = m;
        bestApart = apart;
      }
    }
  }
  return best?.title;
}

// How many letters apart two words are (edits), stopping early past [limit].
int _apart(String a, String b, int limit) {
  var before = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final now = List<int>.filled(b.length + 1, 0)..[0] = i;
    var low = now[0];
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      now[j] = min(min(now[j - 1] + 1, before[j] + 1), before[j - 1] + cost);
      if (now[j] < low) low = now[j];
    }
    if (low > limit) return limit + 1;
    before = now;
  }
  return before[b.length];
}

// Each title with its spaces and marks taken out, so "spiderman" finds Spider-Man.
final _joined = Expando<String>();

// Hindi, Urdu and other names are written in English in many ways: Bulbul or Bulbbul, Pyar or
// Pyaar, Dhoom or Dhum, Khiladi or Kiladi. Matched loosely, a letter doubled counts once, ee is
// i and oo is u, w is v, ph is f, an h after a consonant is left out, z is j (Zindagi, Jindagi),
// q and ck are k (Qayamat, Kayamat), x is ks, and a y ending a word is i (Pyari, Pyary).
String loose(String folded) {
  final s = folded
      .replaceAll('ph', 'f')
      .replaceAll('ee', 'i')
      .replaceAll('oo', 'u')
      .replaceAll('w', 'v')
      .replaceAll('z', 'j')
      .replaceAll('ck', 'k')
      .replaceAll('q', 'k')
      .replaceAll('x', 'ks')
      .replaceAll(_endY, 'i')
      .replaceAllMapped(_softH, (m) => m[1]!);
  return s.replaceAllMapped(_doubled, (m) => m[1]!);
}

final _softH = RegExp('([bcdgjkpst])h');
final _endY = RegExp('y(?![a-z])');
final _doubled = RegExp(r'(.)\1+');
final _looseName = Expando<String>();
final _looseJoined = Expando<String>();
final _looseCredits = Expando<String>();
final _akaJoined = Expando<String>();
final _looseAka = Expando<String>();
final _looseAkaJoined = Expando<String>();
// The other spellings with each one's spaces taken out, line by line.
String _joinLines(String lines) =>
    lines.split('\n').map((l) => l.replaceAll(_wordGap, '')).join('\n');

// What a search found, kept for the last few: the header's suggestions and the page ask the same
// search of the same titles at each pause in typing, and the page again when people's titles come
// in. Keyed by the list itself, which is a new one when the catalogue or its order changes. The
// lists kept are shared: not to be changed.
final _searched = <(String, String, int, int), List<Title>>{};

List<Title> search(String query, String programme, List<Title> list) {
  final key = (query.trim(), programme, identityHashCode(list), list.length);
  final kept = _searched.remove(key);
  if (kept != null) return _searched[key] = kept;
  final found = _search(query, programme, list);
  if (_searched.length >= 6) _searched.remove(_searched.keys.first);
  return _searched[key] = found;
}

// The [most] titles that answer a search best: those whose names answer it first (searchTier),
// then the most popular, out of everything found rather than the first few in the catalogue's
// order. For the header's suggestions.
List<Title> bestMatches(String query, List<Title> list, int most) {
  final found = search(query, '', list);
  if (found.isEmpty || most <= 0) return const [];
  final best = <(int, Title)>[];
  for (final m in found) {
    final tier = searchTier(m, query);
    if (best.length == most) {
      final (t, worst) = best.last;
      if (tier > t || (tier == t && m.rank >= worst.rank)) continue;
      best.removeLast();
    }
    var at = best.length;
    while (at > 0) {
      final (t, other) = best[at - 1];
      if (t < tier || (t == tier && other.rank <= m.rank)) break;
      at--;
    }
    best.insert(at, (tier, m));
  }
  return [for (final (_, m) in best) m];
}

List<Title> _search(String query, String programme, List<Title> list) {
  final q = fold(query.trim());
  if (q.isEmpty && programme.isEmpty) return list;
  final words = q.split(_wordGap).where((w) => w.isNotEmpty).toList();
  final looseWords = {for (final w in words) w: loose(w)};
  // A sequel's number either way ("Rocky 2" finds Rocky II), whole words only.
  final numbers = {
    for (final w in words)
      if (_otherNumber(w) case final other?)
        w: RegExp(r'(^|[^\p{L}\p{N}])' + other + r'($|[^\p{L}\p{N}])', unicode: true),
  };
  bool has(Title m, String w) =>
      m.fold.contains(w) ||
      // Little words ("the", "a", "and") are matched in names of titles, not of people.
      (!_little.contains(w) && m.credits.contains(w)) ||
      (m.year != null && '${m.year}' == w) ||
      (numbers[w]?.hasMatch(m.fold) ?? false) ||
      // "and" finds "&".
      (w == 'and' && m.fold.contains('&')) ||
      (_joined[m] ??= m.fold.replaceAll(_wordGap, '')).contains(w) ||
      // Another name people use for it: "ddlj", "kabi kushi kabi gam".
      (m.aka.isNotEmpty &&
          (m.aka.contains(w) || (_akaJoined[m] ??= _joinLines(m.aka)).contains(w))) ||
      // Spelt another way: from three letters, so short words don't match everything.
      (w.length >= 3 && !_little.contains(w) && _hasLoose(m, looseWords[w]!));
  bool inProgramme(Title m) => programme.isEmpty || m.programme == programme;
  final found = list.where((m) {
    if (!inProgramme(m)) return false;
    if (q.isEmpty) return true;
    // Only marks, such as "&": matched as typed.
    if (words.isEmpty) return m.fold.contains(q) || m.credits.contains(q);
    return words.every((w) => has(m, w));
  }).toList();
  if (found.isNotEmpty || words.isEmpty || !words.any((w) => w.length >= 5)) return found;
  // Nothing at all: one letter wrong, missing or extra in a longer word ("bulbull") is forgiven.
  // Each title's words and their loose spellings are worked out once and kept, as the other
  // spellings are: over the whole catalogue, working them out at every search froze the page.
  bool near(Title m, String w) =>
      has(m, w) ||
      (w.length >= 5 &&
          (_wordsOf(m).any((t) => _oneApart(t, w)) ||
              _looseWordsOf(m).any((t) => _oneApart(t, looseWords[w]!))));
  return list.where((m) => inProgramme(m) && words.every((w) => near(m, w))).toList();
}

final _titleWords = Expando<List<String>>();
final _titleLooseWords = Expando<List<String>>();
List<String> _wordsOf(Title m) => _titleWords[m] ??= [
  for (final t in '${m.fold} ${m.aka}'.split(_wordGap))
    if (t.isNotEmpty) t,
];
List<String> _looseWordsOf(Title m) =>
    _titleLooseWords[m] ??= [for (final t in _wordsOf(m)) loose(t)];

bool _hasLoose(Title m, String w) =>
    (_looseName[m] ??= loose(m.fold)).contains(w) ||
    (_looseJoined[m] ??= loose(m.fold.replaceAll(_wordGap, ''))).contains(w) ||
    (_looseCredits[m] ??= loose(m.credits)).contains(w) ||
    (m.aka.isNotEmpty &&
        ((_looseAka[m] ??= loose(m.aka)).contains(w) ||
            (_looseAkaJoined[m] ??= loose(_joinLines(m.aka))).contains(w)));

// Whether two words differ by at most one letter changed, added or left out.
bool _oneApart(String a, String b) {
  if (a == b) return true;
  if ((a.length - b.length).abs() > 1) return false;
  var i = 0, j = 0, edits = 0;
  while (i < a.length && j < b.length) {
    if (a[i] == b[j]) {
      i++;
      j++;
      continue;
    }
    if (++edits > 1) return false;
    if (a.length > b.length) {
      i++;
    } else if (b.length > a.length) {
      j++;
    } else {
      i++;
      j++;
    }
  }
  return edits + (a.length - i) + (b.length - j) <= 1;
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
  // The name as typed but spelt another way ("bulbul" for Bulbbul) comes next.
  if ((_looseName[m] ??= loose(m.fold)).startsWith(loose(q))) return 1;
  // Or by another name people use for it, as typed or spelt another way.
  if (m.aka.isNotEmpty) {
    final lq = loose(q);
    for (final name in m.aka.split('\n')) {
      if (name.startsWith(q) || loose(name).startsWith(lq)) return 1;
      if (words.isNotEmpty && words.every((w) => _atWordStart(name, w))) return 1;
    }
  }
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
    required this.pool,
    required this.found,
    required this.state,
    required this.sort,
    required this.active,
    required this.results,
    required this.chosen,
    this.why = const {},
  });

  final String q, sort;
  final List<Title> pool, found, results;
  final FilterState state, active;
  final int chosen;
  // Why a title the search found through a person or a dub name came up ("with Michael Caine"),
  // for its row to say; only this list's rows say it (results_view.dart's creditOrPlace).
  final Map<String, String> why;

  bool get filtered => chosen > 0 || sort != defaultSort;
}

String? _lastKey;
Browsed? _last;

// What a list is before its filters: the kind's titles, those the search finds among them, and
// those in the order asked for. It changes with the search, the sort or the catalogue, not as
// filters are picked; and filtering keeps the order, so a pick filters the sorted list rather
// than sorting what's left again.
String? _foundKey;
_Found? _foundLast;

// Everything a list page shows, worked out from its kind and address. The header's filter
// menu asks for the same thing, so the last answer is kept.
Browsed browse(
  String kind,
  Map<String, String> params,
  Store store,
  List<Title> rows,
  int version,
) {
  // Titles found through people come a moment later (people.dart), and the list again with them.
  final key =
      '$kind?$params#$version:${identityHashCode(store)}:${store.shape}:${creditSearches.value}';
  if (key == _lastKey) return _last!;
  final q = params['q'] ?? '';
  // The curated programmes are gone: an address with `programme=` lists as it would without.
  final state = readFilters(params);
  final wantedSort = _sortOf(params);
  final sort = sortsFor(kind, state).any((s) => s.value == wantedSort) ? wantedSort : defaultSort;
  final active = _activeFilters(kind, state);
  if (q.trim().isEmpty) creditedWhy = const {};
  final foundKey =
      '$kind|$q|$sort#$version:${identityHashCode(rows)}:${rows.length}'
      ':${creditSearches.value}';
  final (:pool, :found, :sorted, :why) = foundKey == _foundKey
      ? _foundLast!
      : _found(kind, q, sort, rows);
  _foundKey = foundKey;
  _foundLast = (pool: pool, found: found, sorted: sorted, why: why);
  final filtered = _filterList(sorted, active, store);
  // A list of its own, as every answer has been: the sorted one is kept for the next.
  final results = identical(filtered, sorted) ? [...sorted] : filtered;
  _lastKey = key;
  return _last = Browsed(
    q: q,
    why: why,
    pool: pool,
    found: found,
    state: state,
    sort: sort,
    active: active,
    results: results,
    // The years count as one, however they're chosen.
    chosen:
        groups.fold(0, (n, g) => n + active[g.key]!.length) +
        (yearsOf(active) == null ? 0 : 1) +
        (people == null ? 0 : active['people']!.length) +
        active[keywordKey]!.length,
  );
}

typedef _Found = ({
  List<Title> pool,
  List<Title> found,
  List<Title> sorted,
  Map<String, String> why,
});

_Found _found(String kind, String q, String sort, List<Title> rows) {
  final type = kindTypes[kind];
  final pool = _poolOf(rows, type);
  final byName = search(q, '', pool);
  // Then those found through anyone credited in them, after the ones found by name.
  final credited = q.trim().isEmpty ? const <Title>[] : creditedTitles(q, pool, byName);
  // And those found by a Hindi dub name (dub_names.dart), before the ones found through people.
  final dubbed = q.trim().isEmpty
      ? const <Title>[]
      : dubbedTitles(q, pool, [...byName, ...credited]);
  // Both leave why each came up in creditedWhy.
  final why = q.trim().isEmpty ? const <String, String>{} : Map<String, String>.of(creditedWhy);
  final found = credited.isEmpty && dubbed.isEmpty ? byName : [...byName, ...dubbed, ...credited];
  final by = _sorts.firstWhere((s) => s.value == sort).compare;
  final tie = _sorts.firstWhere((s) => s.value == 'title').compare;
  // A search in the usual order puts names that answer it first, popular first within each.
  final tiers = q.trim().isEmpty || sort != defaultSort
      ? null
      : {
          for (final m in byName) m: searchTier(m, q),
          for (final m in dubbed) m: 1 << 19,
          for (final m in credited) m: 1 << 20,
        };
  final sorted = [...found]
    ..sort((a, b) {
      final t = tiers == null ? 0 : tiers[a]! - tiers[b]!;
      if (t != 0) return t;
      final c = by(a, b);
      return c != 0 ? c : tie(a, b);
    });
  return (pool: pool, found: found, sorted: sorted, why: why);
}

// A kind's titles, kept for the last list and kind asked about, so a search on them is the same
// list each time and its answer can be kept (search).
List<Title> _poolOf(List<Title> rows, String? type) {
  if (type == null) return rows;
  if (identical(rows, _poolRows) && _poolType == type) return _pool;
  _poolRows = rows;
  _poolType = type;
  return _pool = rows.where((m) => m.type == type).toList();
}

List<Title>? _poolRows;
String? _poolType;
List<Title> _pool = const [];

// Hidden titles (no source, Library.hidden) this list would offer if they weren't: the kind's,
// those the search finds by name, with the filters chosen, the most popular first; the first
// [most]. Asked about again when due, so one that has gained a source comes back
// (data/source_checks.dart).
List<Title> hiddenOffered(
  String kind,
  Browsed view,
  Store store,
  List<Title> hidden, {
  int most = 10,
}) {
  if (hidden.isEmpty) return const [];
  final type = kindTypes[kind];
  final pool = [
    for (final m in hidden)
      if (type == null || m.type == type) m,
  ]..sort((a, b) => a.rank.compareTo(b.rank));
  final found = view.q.trim().isEmpty ? pool : search(view.q, '', pool);
  return _filterList(found, view.active, store).take(most).toList();
}

// The address for a new set of choices on this kind's page.
String filterHref(String kind, Map<String, String> params, FilterState state, String sort) {
  final next = writeFilters(params, state, sort);
  return Uri(path: '/$kind', queryParameters: next.isEmpty ? null : next).toString();
}

FilterState noFilters() => {for (final k in filterKeys) k: const []};

// The filters and sort in an address, without the type, which on All makes it a kind's page:
// what's remembered of a kind's last filters.
Map<String, String> filterParams(Map<String, String> params) => {
  for (final e in params.entries)
    if ((filterKeys.contains(e.key) && e.key != 'type' && e.key != keywordKey) ||
        (e.key == 'sort' && !_retiredSorts.contains(e.value)))
      e.key: e.value,
};

// The address that brings back a kind's remembered filters, or null when this one has filters
// of its own, is a search, or there's nothing remembered.
String? rememberedHref(String kind, Map<String, String> params, Map<String, String>? kept) {
  if (kept == null || kept.isEmpty) return null;
  if (filterParams(params).isNotEmpty || (params['q'] ?? '').isNotEmpty) return null;
  return Uri(path: '/$kind', queryParameters: {...params, ...kept}).toString();
}
