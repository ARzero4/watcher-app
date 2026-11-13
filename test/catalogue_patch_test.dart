import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue_file.dart';

void main() {
  late Directory dir;
  late String db;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-patch');
    db = '${dir.path}/watcher.db';
    sqlite3.open(db)
      ..execute('''
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
        CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE segments (
          slug TEXT NOT NULL, season INTEGER NOT NULL, episode INTEGER NOT NULL,
          intro_start REAL, intro_end REAL, PRIMARY KEY (slug, season, episode)
        ) WITHOUT ROWID;
        INSERT INTO meta VALUES ('version', 'old'), ('format', '1');
        INSERT INTO details VALUES ('dune', '{"year":2021}'), ('gone', '{}');
        INSERT INTO segments VALUES ('lost', 1, 1, 0, 40);
      ''')
      ..close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  String patch(List<Map<String, Object?>> lines, {bool end = true}) {
    final all = [
      {'from': 'old', 'to': 'new', 'format': 1},
      ...lines,
      if (end) {'end': true, 'lines': lines.length + 2},
    ];
    final file = File('${dir.path}/patch.gz')
      ..writeAsBytesSync(gzip.encode(utf8.encode(all.map(jsonEncode).join('\n'))));
    return file.path;
  }

  List<List<Object?>> rows(String sql) {
    final open = sqlite3.open(db, mode: OpenMode.readOnly);
    try {
      return [for (final r in open.select(sql)) r.values];
    } finally {
      open.close();
    }
  }

  final good = [
    {'t': 'meta', 'clear': true},
    {
      't': 'meta',
      'columns': ['key', 'value'],
      'rows': [
        ['version', 'new'],
        ['format', '1'],
      ],
    },
    {
      't': 'details',
      'key': ['slug'],
      'delete': [
        ['gone'],
      ],
    },
    {
      't': 'details',
      'columns': ['slug', 'record'],
      'rows': [
        ['dune', '{"year":2021,"cast":["Chalamet"]}'],
        ['sinners', '{"year":2025}'],
      ],
    },
    {
      't': 'segments',
      'columns': ['slug', 'season', 'episode', 'intro_start', 'intro_end'],
      'rows': [
        ['lost', 1, 2, 10, 50],
      ],
    },
  ];

  test('a patch puts in, replaces and removes rows, and names the new version', () async {
    await applyPatch(db, patch(good), from: 'old', to: 'new');
    expect(rows("SELECT value FROM meta WHERE key = 'version'"), [
      ['new'],
    ]);
    expect(rows('SELECT slug FROM details ORDER BY slug'), [
      ['dune'],
      ['sinners'],
    ]);
    expect(
      rows("SELECT record FROM details WHERE slug = 'dune'").single.single,
      contains('Chalamet'),
    );
    expect(rows('SELECT episode FROM segments ORDER BY episode'), [
      [1],
      [2],
    ]);
  });

  test('packed values come as base64 and go in as bytes', () async {
    final bytes = zlib.encode(utf8.encode('{"year":2021}'));
    await applyPatch(
      db,
      patch([
        ...good.where((l) => l['t'] == 'meta'),
        {
          't': 'details',
          'columns': ['slug', 'record'],
          'rows': [
            [
              'dune',
              {'b': base64Encode(bytes)},
            ],
          ],
        },
      ]),
      from: 'old',
      to: 'new',
    );
    expect(rows("SELECT record FROM details WHERE slug = 'dune'").single.single, bytes);
  });

  test('a cut-off, mismatched or unsafe patch changes nothing', () async {
    Future<void> refused(String path, {String from = 'old', String to = 'new'}) async {
      await expectLater(applyPatch(db, path, from: from, to: to), throwsA(isA<FormatException>()));
      expect(rows("SELECT value FROM meta WHERE key = 'version'"), [
        ['old'],
      ]);
      expect(rows('SELECT count(*) FROM details').single.single, 2);
    }

    await refused(patch(good, end: false));
    await refused(patch(good), to: 'other');
    await refused(patch(good), from: 'older');
    await refused(
      patch([
        ...good,
        {'t': 'sqlite_master', 'clear': true},
      ]),
    );
    await refused(
      patch([
        ...good,
        {
          't': 'details',
          'columns': ['slug); DROP TABLE details; --'],
          'rows': [
            ['x'],
          ],
        },
      ]),
    );
    // A value that's neither plain nor packed bytes.
    await refused(
      patch([
        ...good,
        {
          't': 'details',
          'columns': ['slug', 'record'],
          'rows': [
            [
              'x',
              {'b': 'AA==', 'more': 1},
            ],
          ],
        },
      ]),
    );
    // Every line applied, but the catalogue still doesn't say the new version.
    await refused(patch(good.where((l) => l['t'] != 'meta').toList()));
  });
}
