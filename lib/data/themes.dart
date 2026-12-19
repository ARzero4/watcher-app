// Searching by what a title is about, not only by its name: "time travel", "sci fi", "post
// apocalyptic", "zombie", "heist". The catalogue's details list TMDB's keywords for most titles
// (some 31,000 different ones over 59,000 titles); going through every title's details for them
// takes seconds on a phone, so they're gathered once per catalogue into an index, on another
// thread, and kept beside the catalogue for the next start. Search (filters.dart) adds the
// titles of the themes a search names after those it finds by name.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'catalogue.dart';
import 'catalogue_file.dart' show versionIn;
import 'dub_names.dart' show catalogueSource;
import 'library.dart' show fold;
import 'people.dart' show creditSearches;

// ---- Words ----

final _gap = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

// A keyword or a search as plain words: lower case, accents off, and hyphens, dashes and other
// marks as spaces ("Post-apocalyptic", "post‑apocalyptic" and "post apocalyptic" are the same).
String themeText(String text) => fold(text).replaceAll(_gap, ' ').trim();

List<String> themeWords(String text) => [
  for (final w in themeText(text).split(' '))
    if (w.isNotEmpty) w,
];

// Words that say nothing about a theme, in a keyword ("based on true story") or a search ("time
// travel movies").
const _little = {'the', 'a', 'an', 'and', 'of', 'in', 'on', 'to', 'for', 'with', 'about'};
const _filler = {'movie', 'movies', 'film', 'films', 'show', 'shows', 'series', 'tv'};

// A word cut back to what its forms share, so a plural, "apocalypse" and "apocalyptic", or
// "dystopian" and "dystopia" meet: one ending off at most, never leaving a stub. Rough, and the
// same on both sides, which is all it needs to be.
String stem(String w) {
  final n = w.length;
  if (n <= 3) return w;
  if (n > 4 && w.endsWith('ies')) return '${w.substring(0, n - 3)}y';
  if (n >= 7 && w.endsWith('ing')) {
    final cut = w.substring(0, n - 3);
    // "travelling": travel.
    final m = cut.length;
    return m > 3 && cut[m - 1] == cut[m - 2] ? cut.substring(0, m - 1) : cut;
  }
  if (n >= 9 && w.endsWith('tic')) return w.substring(0, n - 3);
  if (n >= 7 && w.endsWith('ic')) return w.substring(0, n - 2);
  if (n >= 8 && w.endsWith('ian')) return w.substring(0, n - 3);
  if (n >= 7 && w.endsWith('se')) return w.substring(0, n - 2);
  if (n >= 6 && w.endsWith('es')) return w.substring(0, n - 2);
  if (w.endsWith('s') && !w.endsWith('ss')) return w.substring(0, n - 1);
  // "zombie" as "zombies" ends up.
  if (n >= 5 && w.endsWith('ie')) return '${w.substring(0, n - 2)}y';
  if (n >= 6 && w.endsWith('e')) return w.substring(0, n - 1);
  return w;
}

// A search's words for themes, each cut back: the little and filler words left out, so a search
// of only those ("the") names no theme.
List<String> themeStems(String query) {
  final words = themeWords(query);
  final kept = [
    for (final w in words)
      if (!_little.contains(w) && !_filler.contains(w)) w,
  ];
  return [for (final w in kept) stem(w)];
}

// Whether a search's word (cut back) answers a keyword's word: the same word in another form,
// or the start of one a few letters longer ("travel", "traveler"). "war" isn't "warrior".
bool _covers(String keywordWord, String w) =>
    stem(keywordWord) == w ||
    (w.length >= 4 && keywordWord.startsWith(w) && keywordWord.length - w.length <= 3);

// ---- Other ways of saying it ----

// What people type for a theme the catalogue names otherwise: a genre (by its name in the
// catalogue, "Sci-Fi"), keywords, or a kind of title. Only what the catalogue has counts: a
// keyword or genre it doesn't have is passed over.
typedef ThemeAlias = ({
  List<String> say,
  String why,
  List<String> genres,
  List<String> keywords,
  String? type,
});

const themeAliases = <ThemeAlias>[
  (
    say: ['sci fi', 'science fiction'],
    why: 'Science fiction',
    genres: ['Sci-Fi'],
    keywords: ['science fiction'],
    type: null,
  ),
  // Both genres together.
  (
    say: ['rom com', 'romantic comedy'],
    why: 'Romantic comedy',
    genres: ['Romance', 'Comedy'],
    keywords: ['romantic comedy'],
    type: null,
  ),
  (
    say: ['post apocalyptic', 'post apocalypse'],
    why: 'Post-apocalyptic',
    genres: [],
    keywords: ['post-apocalyptic future', 'post-apocalyptic', 'post-apocalypse'],
    type: null,
  ),
  (
    say: ['super hero', 'super heroes'],
    why: 'Superhero',
    genres: [],
    keywords: ['superhero', 'super hero'],
    type: null,
  ),
  (say: ['anime'], why: 'Anime', genres: [], keywords: ['anime'], type: 'anime'),
  (
    say: ['animated', 'cartoon', 'cartoons'],
    why: 'Animation',
    genres: ['Animation'],
    keywords: ['cartoon'],
    type: null,
  ),
  (
    say: ['biopic', 'biopics'],
    why: 'Biography',
    genres: ['Biography'],
    keywords: ['biopic'],
    type: null,
  ),
  (
    say: ['true story', 'true stories', 'based on a true story'],
    why: 'Based on a true story',
    genres: [],
    keywords: ['based on true story', 'true story'],
    type: null,
  ),
  (say: ['whodunnit'], why: 'Whodunit', genres: [], keywords: ['whodunit'], type: null),
];

// The alias a search is, written with or without its spaces and hyphens ("scifi", "sci-fi").
ThemeAlias? aliasOf(String query) {
  final q = themeWords(query).join();
  if (q.isEmpty) return null;
  for (final a in themeAliases) {
    for (final s in a.say) {
      if (themeWords(s).join() == q) return a;
    }
  }
  return null;
}

// ---- The index ----

class ThemeIndex {
  ThemeIndex(this.key, this.slugs, this.names, this.starts, this.postings)
    : spaced = [
        for (final n in names)
          switch (themeText(n)) {
            final t when t == n => n,
            final t => t,
          },
      ],
      _byName = {for (final (i, n) in names.indexed) n: i};

  // The catalogue's version it was made from.
  final String key;
  // The titles with any keyword, by slug; postings name them by their place here.
  final List<String> slugs;
  // Each keyword as the details say it, in lower case (as the keyword filter names it), and as
  // plain words (themeText), the same string when they're alike.
  final List<String> names, spaced;
  // Keyword i's titles are postings[starts[i]] to postings[starts[i + 1]].
  final Int32List starts, postings;
  final Map<String, int> _byName;

  int get length => names.length;
  int count(int k) => starts[k + 1] - starts[k];
  int? find(String keyword) => _byName[keyword.trim().toLowerCase()];

  Iterable<String> slugsOf(int k) sync* {
    for (var i = starts[k]; i < starts[k + 1]; i++) {
      yield slugs[postings[i]];
    }
  }

  // The titles whose details list [keyword] (any case), as Catalogue.slugsWithKeyword finds them.
  Set<String> slugsWith(String keyword) => switch (find(keyword)) {
    final k? => slugsOf(k).toSet(),
    null => const {},
  };

  static const _magic = 'watcher-themes 1';

  // Small on disk: names one to a line, each keyword's titles as gaps between their places,
  // a byte or two each, and all of it zlib'd: 1.2 MB for the full catalogue.
  Uint8List encode() {
    final b = BytesBuilder(copy: false);
    void number(int n) {
      while (n >= 0x80) {
        b.addByte((n & 0x7f) | 0x80);
        n >>= 7;
      }
      b.addByte(n);
    }

    void text(String s) {
      final bytes = utf8.encode(s);
      number(bytes.length);
      b.add(bytes);
    }

    text(_magic);
    text(key);
    number(slugs.length);
    text(slugs.join('\n'));
    number(names.length);
    text(names.join('\n'));
    for (var k = 0; k < names.length; k++) {
      number(count(k));
      var last = 0;
      for (var i = starts[k]; i < starts[k + 1]; i++) {
        number(postings[i] - last);
        last = postings[i];
      }
    }
    return Uint8List.fromList(ZLibEncoder().convert(b.takeBytes()));
  }

  // Null when the file isn't one of these, or is of another catalogue.
  static ThemeIndex? decode(List<int> packed, String key) {
    final bytes = ZLibDecoder().convert(packed);
    var at = 0;
    int number() {
      var n = 0, shift = 0;
      while (true) {
        final byte = bytes[at++];
        n |= (byte & 0x7f) << shift;
        if (byte < 0x80) return n;
        shift += 7;
      }
    }

    String text() {
      final length = number();
      final s = utf8.decode(bytes.sublist(at, at + length));
      at += length;
      return s;
    }

    List<String> lines(int n) {
      final s = text();
      return n == 0 ? <String>[] : s.split('\n');
    }

    if (text() != _magic || text() != key) return null;
    final slugs = lines(number());
    final names = lines(number());
    final starts = Int32List(names.length + 1);
    final postings = <int>[];
    for (var k = 0; k < names.length; k++) {
      starts[k] = postings.length;
      var last = 0;
      for (var n = number(); n > 0; n--) {
        last += number();
        postings.add(last);
      }
    }
    starts[names.length] = postings.length;
    return ThemeIndex(key, slugs, names, starts, Int32List.fromList(postings));
  }
}

// The list of keywords in a title's details as text, read without decoding the rest of it
// (`"keywords":["heist", ...]` or `[{"name": "heist"}, ...]`).
List<String> keywordsIn(String text) {
  final at = text.indexOf('"keywords"');
  if (at < 0) return const [];
  var i = at + '"keywords"'.length;
  while (i < text.length && (text[i] == ' ' || text[i] == ':')) {
    i++;
  }
  if (i >= text.length || text[i] != '[') return const [];
  final start = i;
  var depth = 0;
  var quoted = false;
  for (; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (quoted) {
      if (c == 0x5c) {
        i++;
      } else if (c == 0x22) {
        quoted = false;
      }
    } else if (c == 0x22) {
      quoted = true;
    } else if (c == 0x5b) {
      depth++;
    } else if (c == 0x5d && --depth == 0) {
      break;
    }
  }
  try {
    final list = jsonDecode(text.substring(start, i + 1));
    if (list is! List) return const [];
    return [
      for (final k in list)
        if ((k is Map ? k['name'] : k) case final String name when name.trim().isNotEmpty) name,
    ];
  } on Object {
    return const [];
  }
}

// Every keyword of every title in the catalogue at [path], gathered in one pass.
ThemeIndex buildThemeIndex(String path, String key) {
  final c = Catalogue(path);
  try {
    final slugs = <String>[];
    final names = <String>[];
    final byName = <String, int>{};
    final lists = <List<int>>[];
    for (final (slug, text) in c.records()) {
      final id = slugs.length;
      var used = false;
      for (final k in keywordsIn(text)) {
        final name = k.trim().toLowerCase().replaceAll('\n', ' ');
        final at = byName.putIfAbsent(name, () {
          names.add(name);
          lists.add(<int>[]);
          return names.length - 1;
        });
        final list = lists[at];
        if (list.isEmpty || list.last != id) {
          list.add(id);
          used = true;
        }
      }
      if (used) slugs.add(slug);
    }
    final starts = Int32List(names.length + 1);
    var total = 0;
    for (final (k, list) in lists.indexed) {
      starts[k] = total;
      total += list.length;
    }
    starts[names.length] = total;
    final postings = Int32List(total);
    for (final (k, list) in lists.indexed) {
      postings.setAll(starts[k], list);
    }
    return ThemeIndex(key, slugs, names, starts, postings);
  } finally {
    c.db.close();
  }
}

// Which catalogue an index is of: its version, or for one without (a test's), its size and time.
String themeKeyOf(String path) {
  final named = versionIn(path);
  final key =
      named ??
      () {
        final f = File(path).statSync();
        return '${f.size}-${f.modified.millisecondsSinceEpoch}';
      }();
  return key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}

String themeFileOf(String path, String key) => '${File(path).parent.path}/themes-$key.idx';
final _themeFile = RegExp(r'^themes-.*\.idx$');

// The index of the catalogue at [path]: the one kept beside it, or made now and kept, the older
// catalogue's taken away. A file that can't be written leaves the index for this run only.
ThemeIndex openThemeIndex(String path) {
  final key = themeKeyOf(path);
  final file = File(themeFileOf(path, key));
  if (file.existsSync()) {
    try {
      if (ThemeIndex.decode(file.readAsBytesSync(), key) case final kept?) return kept;
    } on Object {
      // Made again below.
    }
  }
  final made = buildThemeIndex(path, key);
  try {
    final part = File('${file.path}.new')..writeAsBytesSync(made.encode(), flush: true);
    part.renameSync(file.path);
    // Compared by name: the folder's listing and [file] write the separator differently on
    // Windows.
    final own = 'themes-$key.idx';
    for (final e in file.parent.listSync(followLinks: false)) {
      final name = e.uri.pathSegments.last;
      if (e is File && name != own && _themeFile.hasMatch(name)) e.deleteSync();
    }
  } on Object {
    // Kept in memory only; made again at the next start.
  }
  return made;
}

// Its own function, so what's sent to the other thread is only the path.
Future<ThemeIndex> _openAway(String path) => Isolate.run(() => openThemeIndex(path));

// ---- The index of the catalogue in use ----

Catalogue? _indexOf;
ThemeIndex? _index;
bool _loading = false, _failed = false;

// The index of the catalogue in use, or null until it's read (or made) away from the screen:
// asking starts that, the first time, and [creditSearches] ticks when it's there, for pages to
// ask again. Started by the search box taking the cursor, a search, or a keyword's list, so a
// device that never searches never reads it.
ThemeIndex? themeIndex({bool start = true}) {
  final c = catalogueSource?.call();
  if (c == null || c.closed) return null;
  if (!identical(c, _indexOf)) {
    _indexOf = c;
    _index = null;
    _loading = _failed = false;
  }
  if (_index != null || _loading || _failed || !start) return _index;
  _loading = true;
  _openAway(c.path).then(
    (index) {
      if (!identical(_indexOf, c)) return;
      _index = index;
      _loading = false;
      creditSearches.value++;
    },
    onError: (Object _) {
      if (!identical(_indexOf, c)) return;
      _failed = true;
      _loading = false;
      creditSearches.value++;
    },
  );
  return null;
}

// Whether the index of the catalogue in use is still being read or made.
bool get themeIndexLoading {
  final c = catalogueSource?.call();
  return c != null && !c.closed && identical(c, _indexOf) && _loading;
}

// Whether a search could still gain titles by theme: words enough, and the index on its way.
bool themesPending(String query) => themeIndexLoading && themeWords(query).join().length >= _fewest;

// Fewer letters than this say too little to look for a theme by.
const _fewest = 3;

// ---- Matching a search ----

// One theme a search names, and why its titles came up ("Theme: Time travel"). A title belongs
// to it with all its genres, any of its keywords, or its type.
class SearchTheme {
  const SearchTheme(
    this.why, {
    this.keywords = const [],
    this.genres = const [],
    this.type,
    this.strong = true,
  });

  final String why;
  final List<int> keywords;
  final List<String> genres;
  final String? type;
  // Said outright (an alias, a genre's name, a keyword whole); a weak one only has every word
  // of the search somewhere in it, and counts only when the search names few titles.
  final bool strong;
}

String _capital(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

// Works out the themes a search names: the keywords are looked through one at a time ([take]),
// so it can be done in pieces between frames, then [themes] puts them in order.
class ThemeSearch {
  ThemeSearch(this.query, this.index, this.genres)
    : stems = themeStems(query),
      alias = aliasOf(query) {
    // What each word's forms start with, for the first quick look: "comedy" as "comed", which
    // "comedies" starts with too.
    _roots = [
      for (final w in stems) w.length > 4 && w.endsWith('y') ? w.substring(0, w.length - 1) : w,
    ];
    _marked = [for (final w in _roots) ' $w'];
    letters = stems.join().length;
    // An alias's keywords as plain words: the catalogue writes some with other dashes
    // ("post‑apocalyptic"), which count the same.
    _aliasTexts = {
      for (final (i, k) in alias?.keywords.indexed ?? const <(int, String)>[]) themeText(k): i,
    };
  }

  final String query;
  final ThemeIndex? index;
  // Each genre's name in the catalogue and its label ("Sci-Fi", "Science fiction").
  final List<(String, String)> genres;
  final List<String> stems;
  final ThemeAlias? alias;
  late final List<String> _roots, _marked;
  late final int letters;
  late final Map<String, int> _aliasTexts;
  final _exact = <int>[], _whole = <int>[], _part = <int>[];
  final _aliased = <(int, int)>[];

  bool get worth => letters >= _fewest;
  int get keywordCount => worth ? index?.length ?? 0 : 0;

  void take(int k) {
    final s = index!.spaced[k];
    if (_aliasTexts[s] case final at?) _aliased.add((at, k));
    // Most keywords fail here, at no more than a look for each word.
    for (var i = 0; i < stems.length; i++) {
      if (!s.startsWith(_roots[i]) && !s.contains(_marked[i])) return;
    }
    final words = s.split(' ');
    // Every word of the search a word of the keyword ("war" isn't the start of "warrior")...
    for (final w in stems) {
      if (!words.any((word) => _covers(word, w))) return;
    }
    // ...and the keyword whole, or only part of it.
    var whole = true, same = true;
    for (final word in words) {
      if (_little.contains(word)) continue;
      var hit = false;
      for (final w in stems) {
        if (stem(word) == w) {
          hit = true;
          break;
        }
        if (_covers(word, w)) {
          hit = true;
          same = false;
          break;
        }
      }
      if (!hit) {
        whole = false;
        break;
      }
    }
    (whole ? (same ? _exact : _whole) : _part).add(k);
  }

  List<SearchTheme> themes() {
    if (!worth) return const [];
    final index = this.index;
    final out = <SearchTheme>[];
    final taken = <int>{};
    final alias = this.alias;
    if (alias != null) {
      final names = {for (final (name, _) in genres) name};
      // In the alias's order, the most titles first among the same words.
      final keywords = [
        for (final (_, k)
            in _aliased
              ..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : index!.count(b.$2) - index.count(a.$2)))
          k,
      ];
      final allGenres = alias.genres.isNotEmpty && alias.genres.every(names.contains);
      if (keywords.isNotEmpty || allGenres || alias.type != null) {
        out.add(
          SearchTheme(
            alias.why,
            keywords: keywords,
            genres: allGenres ? alias.genres : const [],
            type: alias.type,
          ),
        );
        taken.addAll(keywords);
      }
    }
    // A genre named outright, by its name or its label ("sci fi", "science fiction", "comedies").
    final said = stems.join(' ');
    for (final (name, label) in genres) {
      if (themeStems(name).join(' ') == said || themeStems(label).join(' ') == said) {
        if (out.any((t) => t.genres.length == 1 && t.genres.first == name)) continue;
        out.add(SearchTheme('Genre: $label', genres: [name]));
      }
    }
    if (index == null) return out;
    int bySize(int a, int b) => index.count(b).compareTo(index.count(a));
    final strong = [...(_exact..sort(bySize)), ...(_whole..sort(bySize))];
    for (final k in strong.take(6)) {
      if (taken.add(k)) out.add(SearchTheme('Theme: ${_capital(index.names[k])}', keywords: [k]));
    }
    for (final k in (_part..sort(bySize)).take(2)) {
      if (taken.add(k)) {
        out.add(SearchTheme('Theme: ${_capital(index.names[k])}', keywords: [k], strong: false));
      }
    }
    return out;
  }
}
