// Other spellings in the catalogue (tool/search-aka.json, built into the search:aka page), and
// catalogues built before they were added.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-aka-'));
  tearDown(() => dir.deleteSync(recursive: true));

  String build({bool aka = true}) {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Drama"]')''')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    final add = db.prepare('INSERT INTO titles VALUES (?,?,?,?,0,?,?,NULL,?,?,?,0,NULL)');
    add.execute([
      0,
      'ddlj-1995',
      'Dilwale Dulhania Le Jayenge',
      1995,
      '[0]',
      189,
      'Aditya Chopra',
      'IN',
      '',
    ]);
    add.execute([
      1,
      'k3g-2001',
      'Kabhi Khushi Kabhie Gham...',
      2001,
      '[0]',
      210,
      'Karan Johar',
      'IN',
      '',
    ]);
    add.close();
    if (aka) {
      db.execute('INSERT INTO pages VALUES (?, ?)', [
        'search:aka',
        jsonEncode({'ddlj-1995': 'ddlj', 'k3g-2001': 'k3g\nkabhi khushi kabhi gum'}),
      ]);
    }
    db.close();
    return path;
  }

  test('a title is found by its other names', () {
    final all = Catalogue.readAll(build());
    expect(all.first.aka, 'ddlj');
    expect(search('ddlj', '', all).single.title, 'Dilwale Dulhania Le Jayenge');
    expect(search('k3g', '', all).single.slug, 'k3g-2001');
    expect(search('kabhi khushi kabhi gum', '', all).single.slug, 'k3g-2001');
  });

  test('a catalogue from before the other names searches as it did', () {
    final all = Catalogue.readAll(build(aka: false));
    expect(all.every((m) => m.aka.isEmpty), isTrue);
    expect(search('ddlj', '', all), isEmpty);
    expect(search('dilwale', '', all).single.slug, 'ddlj-1995');
  });
}
