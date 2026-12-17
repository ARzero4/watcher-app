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
  String aka = '',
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
  aka: aka,
);

void main() {
  Store memoryStore() {
    final folder = Directory.systemTemp.createTempSync('watcher-store-');
    addTearDown(() => folder.deleteSync(recursive: true));
    return Store(File('${folder.path}/watcher.json'));
  }

  test('search goes by words in any order, across title, names and year', () {
    final knight = film('The Dark Knight', year: 2008, who: 'Christopher Nolan');
    final spider = film('Spider-Man: No Way Home', year: 2021, who: 'Jon Watts');
    final amelie = film('Amélie', year: 2001, who: 'Jean-Pierre Jeunet');
    final all = [knight, spider, amelie];
    expect(search('knight dark', all), [knight]);
    expect(search('the dark knight', all), [knight]);
    expect(search('nolan knight', all), [knight]);
    expect(search('dark 2008', all), [knight]);
    expect(search('dark 2009', all), isEmpty);
    expect(search('man spider home', all), [spider]);
    expect(search('spiderman nowayhome', all), [spider]);
    expect(search('darkknight', all), [knight]);
    expect(search('AMELIE jeunet', all), [amelie]);
    expect(search('  ', all), all);
  });

  test('names written in English another way are found, and one typo in a long word', () {
    final bulbbul = film('Bulbbul', year: 2020, who: 'Anvita Dutt Tripti Dimri');
    final dhoom = film('Dhoom', year: 2004, who: 'Sanjay Gadhvi');
    final khiladi = film('Khiladi 786', year: 2012, who: 'Akshay Kumar');
    final pyaar = film('Pyaar Ka Punchnama', year: 2011, who: 'Luv Ranjan');
    final dark = film('The Dark Knight', year: 2008, who: 'Christopher Nolan');
    final all = [bulbbul, dhoom, khiladi, pyaar, dark];
    expect(search('bulbul', all), [bulbbul]);
    expect(search('dhum', all), [dhoom]);
    expect(search('kiladi', all), [khiladi]);
    expect(search('pyar ka punchnama', all), [pyaar]);
    expect(search('tripti dimri', all), [bulbbul]);
    // The spelt-another-way name answers ahead of names that only hold the letters.
    expect(searchTier(bulbbul, 'bulbul'), 1);
    // A typo is forgiven only when nothing matches otherwise, and only in a longer word.
    expect(search('knigth', all), [dark]);
    expect(search('dakr', all), isEmpty);
    // Short words aren't matched loosely, so "the" doesn't find everything with a "t".
    expect(search('the', all), [dark]);
  });

  test('other names people use find a title, ahead of names that only hold the letters', () {
    final ddlj = film(
      'Dilwale Dulhania Le Jayenge',
      year: 1995,
      rank: 5,
      aka: 'ddlj\ndilwale dulhaniya le jayenge',
    );
    final endgame = film('Avengers: Endgame', year: 2019, rank: 3, aka: 'avengers 4');
    final infinity = film('Avengers: Infinity War', year: 2018, rank: 1);
    final kabhi = film('Kabhi Khushi Kabhie Gham...', year: 2001, rank: 4, aka: 'k3g');
    final oddly = film('Addle Jumps', rank: 0, who: 'Ddljones Smith');
    final all = [ddlj, endgame, infinity, kabhi, oddly];
    expect(search('ddlj', all), containsAll([ddlj, oddly]));
    expect(searchTier(ddlj, 'ddlj'), 1);
    expect(searchTier(oddly, 'ddlj'), 2);
    expect(search('avengers 4', all), [endgame]);
    expect(search('k3g', all), [kabhi]);
    expect(search('dilwale dulhaniya', all), [ddlj]);
    // Spelt another way again, or with a typo, still finds it.
    expect(search('dilvale dulhaniyaa', all), [ddlj]);
    // Nothing else changes: Avengers alone finds both, and the other names show nowhere.
    expect(search('avengers', all), containsAll([endgame, infinity]));
  });

  test('more letters written in English two ways', () {
    final zindagi = film('Zindagi Na Milegi Dobara', year: 2011);
    final qayamat = film('Qayamat Se Qayamat Tak', year: 1988);
    final pyari = film('Pyari Behna', year: 1985);
    final all = [zindagi, qayamat, pyari];
    expect(search('jindagi', all), [zindagi]);
    expect(search('kayamat se kayamat tak', all), [qayamat]);
    expect(search('pyary', all), [pyari]);
    expect(loose('quick'), loose('kuik'));
    expect(loose('coffee with karan'), loose('koffee with karan'));
    expect(loose('cinema'), isNot(loose('kinema')));
    // The c of ch isn't a k: Chhaava and Chava, not Kavanagh.
    expect(loose('chhaava'), loose('chava'));
    expect(loose('chava'), isNot(loose('kava')));
  });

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

  test('progress waits to be sent; a list or country change goes soon', () {
    final store = memoryStore();
    store.saveProgress('a', 100, 1000);
    expect(store.unsent, isTrue);
    expect(store.onlyProgress, isTrue);
    // A playing film saves every few seconds, but reaches the account about once a minute.
    expect(
      syncDelay(onlyProgress: true, sinceLastSend: const Duration(seconds: 5)),
      const Duration(seconds: 55),
    );
    expect(syncDelay(onlyProgress: true, sinceLastSend: const Duration(minutes: 5)), syncSoon);
    store.toggleList('b');
    expect(store.onlyProgress, isFalse);
    expect(syncDelay(onlyProgress: false, sinceLastSend: Duration.zero), syncSoon);
    // More progress after a list change doesn't make the list change wait.
    store.saveProgress('a', 200, 1000);
    expect(store.onlyProgress, isFalse);
    store.markSent();
    expect(store.onlyProgress, isFalse);
    store.saveProgress('a', 300, 1000);
    expect(store.onlyProgress, isTrue);
    // Taking in the account's copy keeps progress-only changes waiting.
    store.merge({
      'list': ['b'],
      'region': 'IN',
      'progress': {},
    });
    expect(store.onlyProgress, isTrue);
    store.setRegion('US');
    expect(store.onlyProgress, isFalse);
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

  test('Back steps back within a place, then goes Home, then out', () {
    final r = AppRouter();
    expect(r.canGoBack, isFalse);
    r.go('/movies');
    r.go('/list');
    r.go('/anime');
    // The way between top-level places is forgotten.
    r.back();
    expect(r.path, '/');
    expect(r.canGoBack, isFalse);
    r.go('/series');
    r.go('/title/a');
    r.go('/watch/a');
    r.go('/title/b');
    r.go('/watch/b');
    // The player goes back to its title, a title to the one opened before it, then the place
    // the way started from: the films watched are skipped.
    r.back();
    expect(r.path, '/title/b');
    r.back();
    expect(r.path, '/title/a');
    r.back();
    expect(r.path, '/series');
    r.forward();
    expect(r.path, '/title/a');
    r.back();
    r.back();
    expect(r.path, '/');
    expect(r.canGoBack, isFalse);
    // From Home, a title and its player step back the same way.
    r.go('/title/c');
    r.go('/watch/c');
    r.back();
    r.back();
    expect(r.path, '/');
    // A refined list replaces itself.
    r.go('/settings');
    r.go('/addons');
    r.back();
    expect(r.path, '/settings');
    r.go('/movies?genre=Drama');
    r.go('/movies?genre=Crime', replace: true);
    r.back();
    expect(r.path, '/');
    // Pages opened from a page go back to it: a franchise, a person, Year in review.
    r.go('/list');
    r.go('/franchise/mcu');
    r.go('/title/d');
    r.back();
    expect(r.path, '/franchise/mcu');
    r.back();
    expect(r.path, '/list');
    // A page opened again cuts the way back to it.
    r.go('/title/e');
    r.go('/title/f');
    r.go('/title/e');
    r.back();
    expect(r.path, '/list');
  });

  test('Leaving the player never leads back into it', () {
    final r = AppRouter();
    r.go('/movies');
    r.go('/title/a');
    r.go('/watch/a');
    // The player's own Back arrow, then Back again: out, not round in a loop.
    r.leavePlayer('/title/a');
    expect(r.path, '/title/a');
    r.forward();
    expect(r.path, '/title/a');
    r.back();
    expect(r.path, '/movies');
    // A player opened from Home, as its featured title's Play does, leaves to Home, not to a
    // title page never opened.
    r.go('/');
    r.go('/watch/b');
    r.leavePlayer('/title/b');
    expect(r.path, '/');
    r.forward();
    expect(r.path, '/');
    // And one opened from Downloads leaves to Downloads.
    r.go('/downloads');
    r.go('/watch/b');
    r.leavePlayer('/title/b');
    expect(r.path, '/downloads');
    // The phone's Back from the player, then Forward: the player stays closed.
    r.go('/title/b');
    r.go('/watch/b');
    r.back();
    expect(r.path, '/title/b');
    r.forward();
    expect(r.path, '/title/b');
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
