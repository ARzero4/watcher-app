import 'dart:convert';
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
    // An account copy that lost this device's entries (the other device overwrote it) doesn't
    // take them away here; they go back up instead.
    store.merge({
      'list': ['theirs'],
      'region': 'US',
      'progress': {},
    });
    expect(store.list, containsAll(['mine', 'theirs']));
    expect(store.resumeOf('a')?['time'], 100);
    expect(store.region, 'US');
    expect(store.unsent, isTrue);
  });

  test('a removal or a finished title on one device reaches the other', () {
    final pc = memoryStore();
    pc.toggleList('film');
    pc.saveProgress('film', 600, 6000);
    final phone = memoryStore()..merge(jsonDecode(jsonEncode(pc.toSync())) as Map<String, dynamic>);
    expect(phone.list, ['film']);
    expect(phone.resumeOf('film')?['time'], 600);

    // Later on the phone: taken off the list and watched to the end.
    phone.toggleList('film');
    phone.saveProgress('film', 5950, 6000);
    // The PC still holds its old copy, with an unsent change of its own.
    pc.toggleList('other');
    pc.merge(jsonDecode(jsonEncode(phone.toSync())) as Map<String, dynamic>);
    expect(pc.list, ['other']);
    expect(pc.resumeOf('film'), isNull);
    expect(pc.continueWatching, isEmpty);
  });

  test('finishing an episode keeps the series going at the next one', () {
    final store = memoryStore();
    store.saveProgress('show/1:3', 1300, 1400, next: 'show/1:4');
    expect(store.resumeOf('show/1:3'), isNull);
    expect(store.continueWatching.single['ep'], '1:4');
    expect(store.started('show'), isTrue);
  });

  test('another account signing in on this device starts afresh', () {
    final store = memoryStore()..belongTo('alice');
    store.toggleList('hers');
    store.belongTo('alice');
    expect(store.list, ['hers']);
    store.belongTo('bob');
    expect(store.list, isEmpty);
    expect(store.owner, 'bob');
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
