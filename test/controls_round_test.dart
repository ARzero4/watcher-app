// Controls that behave as people expect: search finding sequels and "&", "Did you mean", the
// favourites at the top of Home, Undo putting things back where they were, episodes marked by
// hand, and what Continue watching and the hero say.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart' show fold, sortKey;
import 'package:watcher/data/store.dart';
import 'package:watcher/home/continue_shelf.dart' show placeLine;
import 'package:watcher/home/home_page.dart' show heroPlay;
import 'package:watcher/title/title_page.dart' show fromStart;

Title title(
  String slug,
  String name, {
  String type = 'movie',
  int rank = 0,
  String credits = '',
  int? episodes,
}) => Title(
  slug: slug,
  title: name,
  year: 2000,
  type: type,
  genres: const ['Drama'],
  runtime: 100,
  episodes: episodes,
  director: const [],
  cast: const [],
  poster: null,
  rank: rank,
  key: sortKey(name),
  fold: fold(name),
  credits: fold(credits),
);

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-controls-'));
  tearDown(() => folder.deleteSync(recursive: true));
  Store store() => Store(File('${folder.path}/watcher.json'));

  test('search finds a sequel by its number either way, and "&" for "and"', () {
    final rows = [
      title('rocky-ii', 'Rocky II'),
      title('rocky-2', 'Rocky 2: Another'),
      title('fast-furious', 'Fast & Furious'),
      title('hawaii', 'Hawaii'),
      title('people', 'Somebody', credits: 'the andersons'),
    ];
    List<String> find(String q) => search(q, '', rows).map((m) => m.slug).toList();
    expect(find('rocky 2'), containsAll(['rocky-ii', 'rocky-2']));
    expect(find('rocky ii'), containsAll(['rocky-ii', 'rocky-2']));
    expect(find('fast and furious'), ['fast-furious']);
    // Little words find titles, not people.
    expect(find('the'), isNot(contains('people')));
    expect(find('andersons'), ['people']);
  });

  test('a search that finds nothing offers the nearest title', () {
    final rows = [
      title('interstellar', 'Interstellar', rank: 1),
      title('inception', 'Inception', rank: 2),
    ];
    expect(didYouMean('intersteller', rows), 'Interstellar');
    expect(didYouMean('incepton', rows), 'Inception');
    expect(didYouMean('zzzzzz', rows), isNull);
  });

  test('favourites for the top of Home: up to five, the oldest giving way', () {
    final s = store();
    for (final slug in ['a', 'b', 'c', 'd', 'e']) {
      s.setFavourite(slug, true);
    }
    expect(s.favourites, ['a', 'b', 'c', 'd', 'e']);
    s.setFavourite('f', true);
    expect(s.favourites, hasLength(5));
    expect(s.favourites, isNot(contains('a')));
    s.setFavourite('c', false);
    expect(s.favourite('c'), isFalse);
    expect(s.unsent, isTrue, reason: 'kept with the account');
  });

  test('Undo puts a title back in My list where it was', () {
    final s = store()
      ..toggleList('c')
      ..toggleList('b')
      ..toggleList('a');
    expect(s.list, ['a', 'b', 'c']);
    s
      ..toggleList('b')
      ..putInList('b', 1);
    expect(s.list, ['a', 'b', 'c']);
  });

  test('taking off "watched" brings the place back; episodes marked by hand', () {
    final s = store()..saveProgress('film', 1200, 6000);
    s.setWatched('film', true);
    expect(s.resumeOf('film'), isNull);
    s.setWatched('film', false);
    expect(s.resumeOf('film')?['time'], 1200);

    s.setEpisodesWatched(['show/1:1', 'show/1:2'], true);
    expect(s.finished('show/1:1'), isTrue);
    expect(s.finished('show/1:2'), isTrue);
    s.setEpisodesWatched(['show/1:2'], false);
    expect(s.finished('show/1:2'), isFalse);
  });

  test('the hero and Continue watching say where things were left', () {
    final s = store()
      ..saveProgress('film', 4350, 6000)
      ..saveProgress('show/2:4', 1320, 2400);
    final film = title('film', 'Film');
    final show = title('show', 'Show', type: 'series', episodes: 20);
    expect(heroPlay(film, s).label, 'Resume at 1:12:30');
    expect(heroPlay(film, s).part, closeTo(4350 / 6000, 0.001));
    expect(heroPlay(show, s).label, 'Resume S2 E4 at 22:00');
    expect(heroPlay(title('new', 'New'), s).label, 'Play');
    s.setWatched('film', true);
    expect(heroPlay(film, s).label, 'Watch again');
    expect(heroPlay(film, s).href, contains('t=0'));

    final left = s.continueWatching.single;
    expect(placeLine(left), 'S2 E4 · 18 min left');
    s.saveProgress('show/2:4', 2390, 2400, next: 'show/2:5');
    expect(placeLine(s.continueWatching.single), 'Next: S2 E5');
    expect(heroPlay(show, s).label, 'Play S2 E5');
  });

  test('start from the beginning plays from 0 and keeps the episode', () {
    expect(fromStart('/watch/show?ep=2%3A4'), '/watch/show?ep=2%3A4&t=0');
    expect(fromStart('/watch/film'), '/watch/film?t=0');
  });
}
