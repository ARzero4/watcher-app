// A phone's search page and its chips: the addresses they make, where Back goes from them, which
// tab is lit, and the order results come in.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/names.dart' show programmes;
import 'package:watcher/data/store.dart';
import 'package:watcher/shell/router.dart';

Title film(String name, {int rank = 0, String who = 'Jean Renoir', String type = 'movie'}) =>
    Title(
      slug: slugOf(name),
      title: name,
      year: null,
      type: type,
      genres: const ['Drama'],
      runtime: null,
      episodes: null,
      director: [who],
      cast: const [],
      poster: null,
      rank: rank,
      key: sortKey(name),
      fold: fold(name),
      credits: fold(who),
    );

void main() {
  Store memoryStore() {
    final folder = Directory.systemTemp.createTempSync('watcher-store-');
    addTearDown(() => folder.deleteSync(recursive: true));
    return Store(File('${folder.path}/watcher.json'));
  }

  String phone(String address) => phoneAddress(Uri.parse(address)).toString();

  test('a phone turns the kind pages into search with that chip on', () {
    expect(phone('/movies'), '/all?type=movie');
    expect(phone('/series'), '/all?type=series');
    expect(phone('/anime?genre=action&list=1'), '/all?type=anime&genre=action&list=1');
    // A stray type on a kind page is the kind's, not its own.
    expect(phone('/movies?type=series&q=love'), '/all?type=movie&q=love');
    // Everything else stays as it is.
    expect(phone('/all?q=star'), '/all?q=star');
    expect(phone('/title/interstellar-2014'), '/title/interstellar-2014');
    expect(phone('/'), '/');
  });

  test('All with one type alone is that kind', () {
    expect(kindOf('all', const {'type': 'movie'}), 'movies');
    expect(kindOf('all', const {'type': 'anime', 'q': 'x'}), 'anime');
    expect(kindOf('all', const {'type': 'movie,series'}), 'all');
    expect(kindOf('all', const {}), 'all');
    expect(kindOf('series', const {'type': 'movie'}), 'series');
    // Only the chip and nothing else opens on the kind's shelves.
    expect(opensKind(const {'type': 'series'}), isTrue);
    expect(opensKind(const {'type': 'series', 'genre': 'drama'}), isFalse);
    expect(opensKind(const {'type': 'series', 'list': '1'}), isFalse);
    expect(opensKind(const {'q': 'star'}), isFalse);
  });

  test('programmes work on search with the Movies chip on', () {
    final store = memoryStore();
    final rows = [film('Alpha'), film('Beta', type: 'series')];
    final name = programmes.keys.first;
    final view = browse('all', {'type': 'movie', 'programme': name}, store, rows, 1);
    expect(view.programme, name);
    expect(browse('all', {'programme': name}, store, rows, 2).programme, '');
  });

  test('search puts names that answer it before names in the cast and letters in a word', () {
    final store = memoryStore();
    final rows = [
      film('Cloverfield', rank: 0),
      film('Crazy Stupid Love', rank: 1),
      film('A Star Is Born', rank: 2, who: 'Bradley Cooper'),
      film('Love Actually', rank: 3),
      film('Gloves Off', rank: 4, who: 'Courtney Love'),
      film('Love', rank: 5),
    ];
    List<String> found(String q, [Map<String, String> more = const {}]) =>
        browse('all', {'q': q, ...more}, store, rows, 1).results.map((m) => m.title).toList();
    // Names that start with it first, by popularity; then the word inside a name; then the
    // cast and the letters inside a word.
    expect(found('love'), [
      'Love Actually',
      'Love',
      'Crazy Stupid Love',
      'Cloverfield',
      'Gloves Off',
    ]);
    expect(found('star'), ['A Star Is Born']);
    expect(found('born star'), ['A Star Is Born']);
    // A sort chosen by hand is kept as it is.
    expect(found('love', const {'sort': 'title'}).first, 'Cloverfield');
    expect(searchTier(rows[5], 'Love'), 0);
    expect(searchTier(rows[1], 'stupid love'), 1);
    expect(searchTier(rows[0], 'love'), 2);
  });

  test('the tab lit is the place a page belongs to', () {
    final r = AppRouter();
    expect(r.place, '/');
    r.go('/all?type=movie');
    expect(r.place, '/all');
    r.go('/title/a');
    expect(r.place, '/all', reason: 'a title opened from search keeps Search lit');
    r.go('/list');
    r.go('/title/b');
    expect(r.place, '/list');
    r.go('/');
    r.go('/title/c');
    expect(r.place, '/');
    r.go('/settings');
    r.go('/addons');
    expect(r.place, '/settings');
  });

  test('a refined list steps back to the list it came from', () {
    final r = AppRouter();
    r.go('/all?type=movie');
    // Typing and swapping chips refine in place.
    r.go('/all?type=series', replace: true);
    r.go('/all?type=series&genre=drama');
    expect(r.canGoBack, isTrue);
    r.back();
    expect(r.here.toString(), '/all?type=series');
    r.back();
    expect(r.path, '/');
    // Other places still go Home.
    r.go('/list');
    r.go('/downloads');
    r.back();
    expect(r.path, '/');
  });

  test('a phone router opens the kind pages as search', () {
    final r = AppRouter()..rewrite = phoneAddress;
    r.go('/movies?genre=drama');
    expect(r.here.toString(), '/all?type=movie&genre=drama');
    r.rewrite = null;
    r.go('/movies');
    expect(r.path, '/movies');
  });
}
