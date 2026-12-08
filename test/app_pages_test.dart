// The pages' own sums: My list's A to Z, starting a series again from its beginning, the episode
// up next, "Not seen yet" after "Mark as not watched", Undo after marking as watched, the title
// "Because you watched" starts from, and titles only cleared from Continue watching, which aren't
// seen.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/browse/my_list_page.dart' show sortedByTitle;
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/home/for_you.dart';
import 'package:watcher/title/title_page.dart' show placeKey, upNext, episodeName;

Title title(String slug, {String name = '', String type = 'movie'}) => Title(
  slug: slug,
  title: name.isEmpty ? slug : name,
  year: 2001,
  type: type,
  genres: const ['Drama'],
  runtime: 100,
  episodes: null,
  director: const [],
  cast: const [],
  poster: null,
);

// Each test asks with its own catalogue version, so browse's kept answer is never another's.
var _version = 5000;

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-pages-'));
  tearDown(() => folder.deleteSync(recursive: true));
  Store store() => Store(File('${folder.path}/watcher.json'));

  test('My list sorts A to Z by the name, without a leading "The"', () {
    // Titles as the catalogue's own records give them: no sort key.
    final list = [
      title('zodiac', name: 'Zodiac'),
      title('the-birds', name: 'The Birds'),
      title('alien', name: 'Alien'),
      title('a-quiet-place', name: 'A Quiet Place'),
    ];
    expect(sortedByTitle(list).map((m) => m.title), [
      'Alien',
      'The Birds',
      'A Quiet Place',
      'Zodiac',
    ]);
  });

  test('starting a series again clears its episode, and marks nothing else', () {
    final s = store()..saveProgress('show/2:4', 600, 2400);
    final left = s.continueWatching.single;
    expect(placeKey('show', left), 'show/2:4');
    s.clearProgress(placeKey('show', left));
    expect(s.resumeOf('show/2:4'), isNull);
    expect(s.progress.containsKey('show'), isFalse, reason: 'no stray marker for the series');
    expect(s.continueWatching, isEmpty);

    final f = store()..saveProgress('film', 600, 6000);
    expect(placeKey('film', f.continueWatching.single), 'film');
  });

  test('the episode after a finished one is up next, not a place at 0:00', () {
    final s = store()..saveProgress('show/1:1', 2390, 2400, next: 'show/1:2');
    final left = s.continueWatching.single;
    expect(left['ep'], '1:2');
    expect(upNext(left), isTrue);
    expect(episodeName(left['ep'] as String), 'S1 E2');
    s.saveProgress('show/1:2', 300, 2400);
    expect(upNext(s.continueWatching.single), isFalse);
  });

  test('"Mark as not watched" takes a title out of seen until it plays again', () async {
    final rows = [title('a'), title('b')];
    final s = store()..saveProgress('a', 600, 6000);
    List<String> notSeen() => browse(
      'all',
      {'viewing': 'not-seen'},
      s,
      rows,
      _version++,
    ).results.map((m) => m.slug).toList();
    expect(notSeen(), ['b']);
    s.setWatched('a', true);
    expect(notSeen(), ['b']);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    s.setWatched('a', false);
    expect(notSeen(), ['a', 'b']);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    s.saveProgress('a', 900, 6000);
    expect(notSeen(), ['b'], reason: 'played again after');
  });

  test('Undo after marking as watched puts the places and marks back', () {
    final s = store()
      ..saveProgress('film', 600, 6000)
      ..saveProgress('show/1:3', 300, 2400);
    final before = s.watchedBefore(['film', 'show']);
    s
      ..setWatched('film', true)
      ..setWatched('show', true);
    expect(s.continueWatching, isEmpty);
    s.putBack(before);
    expect(s.watched('film'), isFalse);
    expect(s.watched('show'), isFalse);
    expect(s.resumeOf('film')?['time'], 600);
    expect(s.resumeOf('show/1:3')?['time'], 300);
    expect(s.unsent, isTrue, reason: 'the account gets it back too');
  });

  test('"Because you watched" doesn\'t start from a title taken out after a moment', () async {
    final rows = {
      for (final slug in ['kept', 'dropped']) slug: title(slug),
    };
    final s = store()..saveProgress('kept', 600, 6000);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    s
      ..saveProgress('dropped', 30, 6000)
      ..forgetResume('dropped');
    expect(lastWatched(s, rows)?.slug, 'kept');
  });

  test('a title only cleared isn’t seen; a finished one is, and so is an older marker', () async {
    final rows = [title('cleared'), title('finished'), title('older'), title('untouched')];
    final s = store();
    // A marker from before finished titles kept their time: finished or cleared, it can't say.
    s.merge({
      'progress': {
        'older': {'time': 0, 'duration': 0, 'updated': s.finishedSince - 1000},
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 5));
    s
      ..saveProgress('cleared', 30, 6000)
      ..forgetResume('cleared')
      ..saveProgress('finished', 5990, 6000);
    expect(s.played('cleared'), isFalse);
    expect(s.played('finished'), isTrue);
    expect(s.played('older'), isTrue);
    List<String> notSeen() => browse(
      'all',
      {'viewing': 'not-seen'},
      s,
      rows,
      _version++,
    ).results.map((m) => m.slug).toList();
    expect(notSeen(), ['cleared', 'untouched']);
    // Kept on the device, so the next start tells them apart the same way.
    final again = Store(File('${folder.path}/watcher.json'));
    expect(again.finishedSince, s.finishedSince);
    expect(again.played('older'), isTrue);
    expect(again.played('cleared'), isFalse);
  });

  test('a place cleared on another device isn’t seen here, however late this one started', () {
    final s = store();
    // Cleared on a phone a day before this device first ran, sent on by the account; and a
    // marker from an older version of the app on the same day, which can't say which it was.
    final dayBefore = s.finishedSince - 86400000;
    final phone = Store(File('${folder.path}/phone.json'))
      ..saveProgress('cleared', 30, 6000)
      ..forgetResume('cleared');
    final cleared = (phone.progress['cleared'] as Map).cast<String, dynamic>();
    s.merge({
      'progress': {
        'cleared': {...cleared, 'updated': dayBefore + 0.5},
        'older': {'time': 0, 'duration': 0, 'updated': dayBefore},
      },
    });
    expect(s.played('cleared'), isFalse);
    expect(s.played('older'), isTrue);
    expect(
      browse(
        'all',
        {'viewing': 'not-seen'},
        s,
        [title('cleared'), title('older')],
        _version++,
      ).results.map((m) => m.slug),
      ['cleared'],
    );
  });

  test('"For you" still offers a title only cleared, not one started or finished', () {
    Title shown(String slug) => Title(
      slug: slug,
      title: slug,
      year: 2001,
      type: 'movie',
      genres: const ['Drama'],
      runtime: 100,
      episodes: null,
      director: const [],
      cast: const [],
      poster: '/p/$slug.jpg',
    );
    final rows = [
      for (final slug in ['seed', 'cleared', 'started', 'finished', 'new']) shown(slug),
    ];
    final s = store()
      ..saveProgress('cleared', 30, 6000)
      ..forgetResume('cleared')
      ..saveProgress('started', 600, 6000)
      ..saveProgress('finished', 5990, 6000);
    expect(alike(rows.first, rows, s).map((m) => m.slug).toSet(), {'cleared', 'new'});
  });

  test(
    'an episode only cleared doesn’t start "Because you watched"; a finished one does',
    () async {
      final rows = {
        for (final slug in ['done', 'gone']) slug: title(slug, type: 'series'),
      };
      final s = store()..saveProgress('done/1:1', 2390, 2400);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      s
        ..saveProgress('gone/1:1', 60, 2400)
        ..forgetResume('gone');
      expect(lastWatched(s, rows)?.slug, 'done');
    },
  );
}
