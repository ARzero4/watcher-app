// Titles checked for a source as they're about to be shown (data/source_checks.dart): what's
// asked, how often, what's kept; hidden titles a list would have offered asked about again; and a
// title hidden while it's on screen left there until the page is built afresh (data/hidden.dart).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/access/access_client.dart' show Answer;
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/hidden.dart';
import 'package:watcher/data/library.dart';
import 'package:watcher/data/source_checks.dart';
import 'package:watcher/data/store.dart';

void main() {
  late Directory dir;
  var now = DateTime.utc(2026, 12, 8, 4);
  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-ask-');
    now = DateTime.utc(2026, 12, 8, 4);
  });
  tearDown(() {
    HiddenTitles.shared.reset();
    SourceChecks.shared.reset();
    dir.deleteSync(recursive: true);
  });

  String iso(DateTime t) => t.toIso8601String();

  // A service answering from [results] (slug: answer), recording what was asked.
  ({List<List<String>> asked, SourceChecks checks}) service(
    Map<String, Map<String, Object?>> results, {
    int http = 200,
  }) {
    final asked = <List<String>>[];
    final checks = SourceChecks(clock: () => now)
      ..timers = false
      ..begin((slugs) async {
        asked.add(slugs);
        return Answer(
          http: http,
          data: {
            'titles': {
              for (final s in slugs) s: results[s] ?? {'ok': null, 'at': null, 'queued': true},
            },
          },
        );
      });
    return (asked: asked, checks: checks);
  }

  test('titles coming into view are asked about together, at most 50 at once', () async {
    final (:asked, :checks) = service({});
    for (var i = 0; i < 60; i++) {
      checks.seen('film-$i');
    }
    checks
      ..seen('film-0')
      ..seen('franchise:spy');
    await checks.send();
    expect(asked.single, hasLength(50));
    expect(asked.single.first, 'film-0');
    expect(asked.single, isNot(contains('franchise:spy')), reason: 'a folder is not a title');
    // The rest wait at least a few seconds.
    await checks.send();
    expect(asked, hasLength(1));
    now = now.add(SourceChecks.gap);
    await checks.send();
    expect(asked[1], hasLength(10));
    // Queued at the service: not asked again for the hour, even when seen again.
    now = now.add(const Duration(minutes: 2));
    checks.seen('film-1');
    expect(checks.pending.$1, isEmpty);
    now = now.add(const Duration(hours: 1));
    checks.seen('film-1');
    expect(checks.pending.$1, {'film-1'});
  });

  test('a result is kept until it’s old: 14 days with a source, 3 with none', () async {
    final checked = now.subtract(const Duration(days: 1));
    final (:asked, :checks) = service({
      'heat-1995': {'ok': true, 'at': iso(checked)},
      'lost-2001': {'ok': false, 'at': iso(checked)},
      'coming-2027': {'ok': null, 'at': null, 'skip': true},
    });
    final file = File('${dir.path}/sources.json');
    checks
      ..open(file)
      ..seen('heat-1995')
      ..seen('lost-2001')
      ..seen('coming-2027');
    await checks.send();
    expect(asked.single, ['heat-1995', 'lost-2001', 'coming-2027']);
    bool due(String slug) => checks.due(slug);
    expect([due('heat-1995'), due('lost-2001'), due('coming-2027')], [false, false, false]);
    now = now.add(const Duration(days: 2, hours: 1));
    expect([due('heat-1995'), due('lost-2001'), due('coming-2027')], [false, true, false]);
    now = now.add(const Duration(days: 1));
    expect(due('coming-2027'), isTrue, reason: 'a title not out yet is asked about again');
    now = now.add(const Duration(days: 11));
    expect(due('heat-1995'), isTrue);
    // Kept on the device: a new start asks nothing it knows.
    checks.save();
    now = DateTime.utc(2026, 12, 8, 5);
    final again = SourceChecks(clock: () => now)..open(file);
    expect(again.due('heat-1995'), isFalse);
    expect(again.due('lost-2001'), isFalse);
    expect(again.due('never-seen'), isTrue);
  });

  test(
    'never more than a few asks in ten minutes; a 429 waits, a service from before stops',
    () async {
      final (:asked, :checks) = service({});
      for (var i = 0; i < 40; i++) {
        checks.seen('t-$i');
        await checks.send();
        now = now.add(SourceChecks.gap);
      }
      expect(asked, hasLength(SourceChecks.perWindow));
      now = now.add(SourceChecks.window);
      await checks.send();
      expect(asked, hasLength(SourceChecks.perWindow + 1));

      final busy = service({}, http: 429);
      busy.checks.seen('a');
      await busy.checks.send();
      busy.checks.seen('b');
      now = now.add(const Duration(minutes: 1));
      await busy.checks.send();
      expect(busy.asked, hasLength(1), reason: 'waits out the busy answer');
      now = now.add(SourceChecks.busyWait);
      await busy.checks.send();
      expect(busy.asked, hasLength(2));

      final old = service({}, http: 404);
      old.checks.seen('a');
      await old.checks.send();
      old.checks.seen('b');
      now = now.add(const Duration(hours: 1));
      await old.checks.send();
      expect(old.asked, hasLength(1));
      expect(old.checks.pending.$1, isEmpty);
    },
  );

  test('a service that answered 404 isn’t asked again on coming back, until hours later', () async {
    final (:asked, :checks) = service({}, http: 404);
    Future<Answer> ask(List<String> slugs) async {
      asked.add(slugs);
      return const Answer(http: 404);
    }

    checks.seen('a');
    await checks.send();
    expect(asked, hasLength(1));
    // Each return to the app begins again (pullSync): the 404 still stands.
    checks
      ..begin(ask)
      ..seen('b');
    now = now.add(const Duration(minutes: 5));
    await checks.send();
    expect(asked, hasLength(1));
    // Hours on, a newer service may have it.
    now = now.add(SourceChecks.goneFor);
    checks
      ..begin(ask)
      ..seen('c');
    await checks.send();
    expect(asked, hasLength(2));
    expect(asked.last, ['c']);
  });

  test('past 2000 titles, the one seen longest ago is let go, not one just seen again', () {
    final (asked: _, :checks) = service({});
    checks.seen('first');
    for (var i = 0; i < 1999; i++) {
      checks.seen('film-$i');
    }
    // A minute on, the first is seen again: now the newest.
    now = now.add(const Duration(minutes: 1));
    checks.seen('first');
    checks.seen('one-more');
    expect(checks.onScreen('first'), isTrue);
    expect(checks.onScreen('film-0'), isFalse, reason: 'the oldest went');
    expect(checks.onScreen('film-1'), isTrue);
  });

  test('hidden titles a list would offer are asked about too, a few at a time', () async {
    final (:asked, :checks) = service({});
    checks.hiddenNear([for (var i = 0; i < 30; i++) 'hidden-$i']);
    expect(checks.pending.$2, hasLength(SourceChecks.hiddenEach));
    checks.seen('shown');
    await checks.send();
    expect(asked.single.first, 'shown', reason: 'titles in view go first');
    expect(asked.single, hasLength(1 + SourceChecks.hiddenEach));
  });

  // A catalogue of four films; [hidden] its `unplayable` page.
  String build({List<int> hidden = const [1]}) {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL)')
      ..execute('CREATE TABLE episodes (slug TEXT PRIMARY KEY, seasons TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    final titles = [
      ('heat-1995', 'Heat', 1995),
      ('lost-film-2001', 'Lost Film', 2001),
      ('pathaan-2023', 'Pathaan', 2023),
      ('war-2019', 'War', 2019),
    ];
    for (final (i, t) in titles.indexed) {
      db.execute('INSERT INTO titles VALUES (?,?,?,?,0,?,120,NULL,?,?,?,0,?)', [
        i,
        t.$1,
        t.$2,
        t.$3,
        '[0]',
        'Someone',
        'US',
        '',
        'p$i',
      ]);
      db.execute('INSERT INTO details VALUES (?, ?)', [
        t.$1,
        jsonEncode({'title': t.$2, 'year': t.$3, 'type': 'movie'}),
      ]);
    }
    db.execute("INSERT INTO ranks VALUES ('IN', '[0, 1, 2, 3]')");
    db.execute('INSERT INTO pages VALUES (?, ?)', [
      'home:IN',
      jsonEncode({
        'shelves': [
          {
            'title': 'Popular',
            'rows': [0, 1, 2, 3],
          },
        ],
        'rows': [],
      }),
    ]);
    db.execute('INSERT INTO pages VALUES (?, ?)', [
      'franchises',
      jsonEncode([
        {
          'id': 'spy',
          'name': 'Spy',
          'films': [3, 1],
        },
      ]),
    ]);
    db.execute('INSERT INTO pages VALUES (?, ?)', ['unplayable', jsonEncode(hidden)]);
    db.close();
    return path;
  }

  test('shelves, folders, search and lists name the hidden titles they would offer', () async {
    final path = build();
    final catalogue = Catalogue(path);
    final checks = SourceChecks.shared..timers = false;
    catalogue.home('IN');
    expect(checks.pending.$2, {'lost-film-2001'});
    checks.reset();
    SourceChecks.shared.timers = false;
    expect(catalogue.titlesAt(catalogue.franchise('spy')!.films).map((m) => m.slug), ['war-2019']);
    expect(SourceChecks.shared.pending.$2, {'lost-film-2001'});
    // Search and the lists: what the search finds among the hidden, with the filters chosen.
    final library = Library(path, catalogue);
    await library.load('IN');
    expect(library.hidden.map((m) => m.slug), ['lost-film-2001']);
    final store = Store(File('${dir.path}/watcher.json'));
    Browsed view(String q) => browse('all', {'q': q}, store, library.rows!, library.version);
    expect(hiddenOffered('all', view('lost'), store, library.hidden).map((m) => m.slug), [
      'lost-film-2001',
    ]);
    expect(hiddenOffered('all', view('heat'), store, library.hidden), isEmpty);
    expect(hiddenOffered('series', view(''), store, library.hidden), isEmpty);
    catalogue.close();
  });

  test('a title hidden while it’s on screen stays until the page is built afresh', () async {
    final path = build(hidden: const []);
    final catalogue = Catalogue(path);
    final library = Library(path, catalogue);
    await library.load('IN');
    final hidden = HiddenTitles.shared;
    var told = 0;
    void tell() => told++;
    hidden
      ..addListener(tell)
      ..addListener(library.refilter);
    final checks = SourceChecks(clock: () => now)..timers = false;
    hidden.onScreen = checks.onScreen;
    hidden.use({'version': 'v1', 'slugs': <String>[], 'shown': <String>[], 'checked': true});
    expect(told, 1);
    // War is on screen; Heat isn't. A check finds neither has a source.
    checks.seen('war-2019');
    hidden.use({
      'version': 'v2',
      'slugs': ['war-2019', 'heat-1995'],
      'shown': <String>[],
      'checked': true,
    });
    expect(told, 2, reason: 'Heat goes at once');
    expect(hidden.held, {'war-2019'});
    expect(catalogue.home('IN')!.moving.single.rows.map((m) => m.slug), [
      'lost-film-2001',
      'pathaan-2023',
      'war-2019',
    ]);
    expect(library.rows!.map((m) => m.slug), contains('war-2019'));
    // The same list again, or one where only what's held is new, rebuilds nothing.
    hidden.use({
      'version': 'v3',
      'slugs': ['war-2019', 'heat-1995'],
      'shown': <String>[],
      'checked': true,
    });
    expect(told, 2);
    // The next page (or a changed search): it goes.
    hidden.settle();
    expect(told, 3);
    expect(hidden.held, isEmpty);
    expect(catalogue.home('IN')!.moving.single.rows.map((m) => m.slug), [
      'lost-film-2001',
      'pathaan-2023',
    ]);
    expect(library.rows!.map((m) => m.slug), isNot(contains('war-2019')));
    hidden.settle();
    expect(told, 3, reason: 'nothing held: nothing to do');
    // Seen a while ago is no longer on screen: hidden at once.
    checks.seen('pathaan-2023');
    now = now.add(SourceChecks.onScreenFor);
    hidden.use({
      'version': 'v4',
      'slugs': ['war-2019', 'heat-1995', 'pathaan-2023'],
      'shown': <String>[],
      'checked': true,
    });
    expect(told, 4);
    expect(hidden.held, isEmpty);
    // A held title the service shows again before the rebuild is simply never hidden.
    checks.seen('lost-film-2001');
    hidden.use({
      'version': 'v5',
      'slugs': ['war-2019', 'heat-1995', 'pathaan-2023', 'lost-film-2001'],
      'shown': <String>[],
      'checked': true,
    });
    expect(hidden.held, {'lost-film-2001'});
    hidden.use({
      'version': 'v6',
      'slugs': ['war-2019', 'heat-1995', 'pathaan-2023'],
      'shown': <String>[],
      'checked': true,
    });
    expect(hidden.held, isEmpty);
    hidden
      ..removeListener(tell)
      ..removeListener(library.refilter);
    catalogue.close();
  });
}
