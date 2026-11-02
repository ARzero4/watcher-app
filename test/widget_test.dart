import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/player/audio.dart';
import 'package:watcher/shell/router.dart';

Title film(
  String slug, {
  int? year,
  int? runtime,
  String type = 'movie',
  int? episodes,
  int rank = 0,
  List<String> genres = const ['Drama'],
  String who = 'Jean Renoir',
}) => Title(
  slug: slug,
  title: slug,
  year: year,
  type: type,
  genres: genres,
  runtime: runtime,
  episodes: episodes,
  director: [who],
  cast: const [],
  poster: null,
  rank: rank,
  key: sortKey(slug),
  fold: fold(slug),
  credits: fold(who),
);

void main() {
  Store memoryStore() {
    final folder = Directory.systemTemp.createTempSync('watcher-store-');
    addTearDown(() => folder.deleteSync(recursive: true));
    return Store(File('${folder.path}/watcher.json'));
  }

  test('folding and filing match the site', () {
    expect(fold('Amélie'), 'amelie');
    expect(fold('Plain'), 'plain');
    expect(sortKey('The Stranger'), 'stranger');
    expect(regionName('IN'), 'India');
  });

  test('filters, sorting and search match the site', () {
    final store = memoryStore();
    final rows = [
      film('Alpha', year: 1941, runtime: 90, rank: 2, genres: const ['Comedy']),
      film('Beta', year: 1985, runtime: 120, rank: 0, who: 'René Clair'),
      film('Gamma', year: 2001, type: 'series', episodes: 12, rank: 1),
    ];
    var view = browse('all', const {}, store, rows, 1);
    expect(view.results.map((m) => m.title), ['Beta', 'Gamma', 'Alpha']);
    view = browse('movies', const {'sort': 'newest'}, store, rows, 1);
    expect(view.results.map((m) => m.title), ['Beta', 'Alpha']);
    expect(view.filtered, isTrue);
    view = browse('all', const {'q': 'rene'}, store, rows, 1);
    expect(view.results.single.title, 'Beta');
    view = browse('all', const {'decade': '1940'}, store, rows, 1);
    expect(view.results.single.title, 'Alpha');
    expect(view.chosen, 1);
    expect(describe(view.active, view.sort, view.found), '1940s.');
    // A sort that doesn't apply here is ignored.
    expect(browse('series', const {'sort': 'longest'}, store, rows, 1).sort, defaultSort);
    final groupsHere = facets('movies', readFilters(const {}), rows, store);
    expect(groupsHere.map((f) => f.group.key), containsAll(['genre', 'decade']));
    expect(
      filterHref('movies', const {}, {
        ...noFilters(),
        'genre': ['drama'],
      }, 'title'),
      '/movies?sort=title&genre=drama',
    );
  });

  test('the account copy merges without losing changes', () {
    final store = memoryStore();
    store.toggleList('mine');
    store.saveProgress('a', 100, 1000);
    final mineThen = store.progress['a']['updated'] as int;
    store.merge({
      'list': ['theirs'],
      'region': 'US',
      'progress': {
        'a': {'time': 5, 'duration': 1000, 'updated': mineThen - 1},
        'b': {'time': 50, 'duration': 1000, 'updated': 1},
      },
    });
    expect(store.list, containsAll(['mine', 'theirs']));
    expect(store.progress['a']['time'], 100);
    expect(store.progress['b']['time'], 50);
    expect(store.unsent, isTrue);
    expect(store.region, 'IN');
    store.markSent();
    store.merge({
      'list': ['theirs'],
      'region': 'US',
      'progress': {},
    });
    expect(store.list, ['theirs']);
    expect(store.region, 'US');
    expect(store.unsent, isFalse);
  });

  test('history behaves like the site', () {
    final r = AppRouter();
    r.go('/movies');
    r.go('/list');
    r.back();
    expect(r.path, '/movies');
    r.go('/anime');
    expect(r.canGoForward, isFalse);
    r.go('/series', replace: true);
    r.back();
    expect(r.path, '/movies');
  });

  test('sound settings', () {
    expect(audioOptions(Surround.automatic)['audio-channels'], 'auto');
    expect(audioOptions(Surround.surround71)['audio-channels'], '7.1');
    expect(audioOptions(Surround.stereo)['audio-channels'], 'stereo');
    final receiver = audioOptions(Surround.receiver);
    expect(receiver['audio-spdif'], contains('truehd'));
    expect(receiver['audio-exclusive'], 'yes');
    expect(audioOptions(Surround.automatic)['audio-spdif'], '');
  });
}
