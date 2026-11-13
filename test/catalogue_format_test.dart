// The catalogue in both its shapes (tool/build-db.mjs): format 1 with each title's details and
// episodes as JSON, format 2 with them packed and the filters' facts in columns of `titles`.
// Both read the same.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/catalogue_file.dart';

const _words = '{"type":"series","genres":["Drama"],"language":"en","networks":["HBO"]}';

final _records = {
  'the-wire-2002': {
    'title': 'The Wire',
    'year': 2002,
    'type': 'series',
    'genres': ['Crime', 'Drama'],
    'cast': ['Dominic West'],
    'seasons': 5,
    'networks': ['HBO'],
    'language': 'en',
    'overview': 'Baltimore, from both sides — and the schools, the docks, the paper.',
  },
  'heat-1995': {
    'title': 'Heat',
    'year': 1995,
    'type': 'movie',
    'genres': ['Crime'],
    'director': ['Michael Mann'],
    'language': 'en',
  },
};

final _episodes = {
  'the-wire-2002': [
    [
      1,
      [
        [1, 'The Target', 2002, 62, 'still.jpg'],
        [2, 'The Detail', 2002, 0, 0],
      ],
    ],
  ],
};

String _build(Directory dir, int format) {
  final path = '${dir.path}/f$format.db';
  final packed = format == 2;
  final db = sqlite3.open(path)
    ..execute('''
      CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
      CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT NOT NULL) WITHOUT ROWID;
      CREATE TABLE titles (
        at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, year INTEGER,
        type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, credit TEXT,
        countries TEXT, programme TEXT, play INTEGER, poster TEXT
        ${packed ? ', language TEXT, networks TEXT, seasons INTEGER' : ''}
      );
      CREATE TABLE details (slug TEXT PRIMARY KEY, ${packed ? 'packed BLOB' : 'record TEXT'}
        NOT NULL) WITHOUT ROWID;
      CREATE TABLE episodes (slug TEXT PRIMARY KEY, ${packed ? 'packed BLOB' : 'seasons TEXT'}
        NOT NULL);
    ''');
  db.execute("INSERT INTO meta VALUES ('version', 'v$format'), ('format', '$format')");
  if (packed) db.execute("INSERT INTO meta VALUES ('words', ?)", [_words]);
  db.execute("INSERT INTO pages VALUES ('genres', '[\"Drama\",\"Crime\"]')");
  db.execute("INSERT INTO pages VALUES ('home:IN', ?)", [
    jsonEncode({
      'shelves': [
        {
          'title': 'Crime',
          'rows': [1, 0],
        },
      ],
      'rows': [],
    }),
  ]);
  final facts = packed ? [', ?, ?, ?', ', ?, ?, ?'] : ['', ''];
  db.execute(
    "INSERT INTO titles VALUES (0, 'the-wire-2002', 'The Wire', 2002, 1, '[0,1]', null, 60, "
    "'Dominic West', 'US', '', 1, null${facts[0]})",
    [
      if (packed) ...['en', 'HBO', 5],
    ],
  );
  db.execute(
    "INSERT INTO titles VALUES (1, 'heat-1995', 'Heat', 1995, 0, '[1]', 170, null, "
    "'Michael Mann', 'US', '', 1, null${facts[1]})",
    [
      if (packed) ...['en', '', null],
    ],
  );
  final words = utf8.encode(_words);
  for (final e in _records.entries) {
    final text = jsonEncode(e.value);
    db.execute('INSERT INTO details VALUES (?, ?)', [
      e.key,
      packed ? ZLibEncoder(dictionary: words).convert(utf8.encode(text)) : text,
    ]);
  }
  for (final e in _episodes.entries) {
    final text = jsonEncode(e.value);
    db.execute('INSERT INTO episodes VALUES (?, ?)', [
      e.key,
      packed ? zlib.encode(utf8.encode(text)) : text,
    ]);
  }
  db.close();
  return path;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-format'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a packed catalogue reads as a plain one', () {
    final one = Catalogue(_build(dir, 1)), two = Catalogue(_build(dir, 2));
    addTearDown(() {
      one.close();
      two.close();
    });
    expect(one.packed, isFalse);
    expect(two.packed, isTrue);
    for (final slug in _records.keys) {
      expect(jsonEncode(two.title(slug)!.record), jsonEncode(one.title(slug)!.record));
      expect(jsonEncode(two.title(slug)!.record), jsonEncode(_records[slug]));
    }
    expect(two.title('the-wire-2002')!.overview, contains('—'));
    expect(two.title('nothing'), isNull);
    final seasons = two.seasons('the-wire-2002');
    expect(seasons.single.episodes.map((e) => e.name), ['The Target', 'The Detail']);
    expect(seasons.single.episodes.last.runtime, isNull);
    expect(one.seasons('the-wire-2002').single.episodes.first.still, 'still.jpg');
    expect(two.seasons('heat-1995'), isEmpty);
  });

  test('the filters get the same facts from columns as from the details', () {
    for (final path in [_build(dir, 1), _build(dir, 2)]) {
      final rows = Catalogue.readAll(path);
      expect(rows.map((m) => m.language), ['en', 'en'], reason: path);
      expect(rows.map((m) => m.networks), [
        ['HBO'],
        <String>[],
      ], reason: path);
      expect(rows.map((m) => m.seasons), [5, null], reason: path);
    }
  });

  test('both pass the check; packed details that won’t unpack don’t', () {
    checkCatalogue(_build(dir, 1), version: 'v1');
    final path = _build(dir, 2);
    checkCatalogue(path, version: 'v2');
    sqlite3.open(path)
      ..execute("UPDATE meta SET value = 'other words' WHERE key = 'words'")
      ..close();
    expect(() => checkCatalogue(path), throwsA(isA<FormatException>()));
  });

  test('Home is read once, here or ahead on another thread', () {
    final path = _build(dir, 2);
    final catalogue = Catalogue(path);
    addTearDown(catalogue.close);
    final home = catalogue.home('IN');
    expect(home!.moving.single.rows.map((m) => m.slug), ['heat-1995', 'the-wire-2002']);
    expect(identical(catalogue.home('IN'), home), isTrue);
    expect(catalogue.home('US'), isNull);

    final fresh = Catalogue(path);
    addTearDown(fresh.close);
    expect(fresh.hasHome('IN'), isFalse);
    final ahead = Catalogue.readHome(path, 'IN');
    fresh.keepHome('IN', ahead);
    expect(identical(fresh.home('IN'), ahead), isTrue);
  });
}
