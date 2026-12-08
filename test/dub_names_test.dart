// Hindi dub names from the catalogue's "search:dub" page (data/dub_names.dart): found by search
// in Latin or Devanagari, said under the result, and nothing changes without the page.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/dub_names.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/people.dart';
import 'package:watcher/data/store.dart';

void main() {
  late Directory dir;
  final open = <Catalogue>[];

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-dub-'));
  tearDown(() {
    for (final c in open) {
      if (!c.closed) c.close();
    }
    open.clear();
    catalogueSource = null;
    creditedWhy = const {};
    dir.deleteSync(recursive: true);
  });

  const films = [
    ('arya-2-2009', 'Arya 2', 2009),
    ('race-gurram-2014', 'Race Gurram', 2014),
    ('dushman-1998', 'Dushman', 1998),
  ];

  String build({bool dub = true}) {
    final path = '${dir.path}/watcher-${DateTime.now().microsecondsSinceEpoch}.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    for (final (i, f) in films.indexed) {
      db.execute("INSERT INTO titles VALUES (?,?,?,?,0,'[0]',150,NULL,'','IN','',0,NULL)", [
        i,
        f.$1,
        f.$2,
        f.$3,
      ]);
    }
    if (dub) {
      db.execute('INSERT INTO pages VALUES (?, ?)', [
        'search:dub',
        jsonEncode({
          'arya-2-2009': ['Arya Ek Deewana', 'आर्या एक दीवाना'],
          'race-gurram-2014': ['Main Hoon Lucky The Racer'],
        }),
      ]);
    }
    db.close();
    return path;
  }

  test('Devanagari comes to the same rough spelling as the Latin a Hindi name is typed in', () {
    expect(transliterate('एक'), 'ek');
    expect(transliterate('कमल'), 'kamal');
    expect(transliterate('दुश्मन'), 'dushman');
    expect(transliterate('आर्या एक दीवाना'), 'aaryaa ek diivaanaa');
    expect(skeleton('आर्या एक दीवाना'), skeleton('Arya Ek Deewana'));
    expect(skeleton('Arya Ek Deewana'), 'arya ek divana');
    expect(skeleton('दुश्मन'), skeleton('Dushman'));
    expect(skeleton('फ़िल्म'), skeleton('film'));
  });

  test('a search finds a film by its Hindi dub name, and says so under it', () {
    final path = build();
    final c = Catalogue(path);
    open.add(c);
    catalogueSource = () => c;
    final rows = Catalogue.readAll(path);
    final store = Store(File('${dir.path}/s.json'));
    var version = 0;
    List<String> found(String q) =>
        browse('all', {'q': q}, store, rows, version++).results.map((m) => m.slug).toList();

    expect(found('arya ek deewana'), ['arya-2-2009']);
    expect(creditedWhy['arya-2-2009'], 'Hindi: Arya Ek Deewana');
    // Spelt another way, partly typed, or in Devanagari.
    expect(found('aarya ek diwana'), ['arya-2-2009']);
    expect(found('ek deew'), ['arya-2-2009']);
    expect(found('दीवाना'), ['arya-2-2009']);
    expect(found('lucky the racer'), ['race-gurram-2014']);
    expect(creditedWhy['race-gurram-2014'], 'Hindi: Main Hoon Lucky The Racer');
    // Found by its own title: nothing to explain.
    expect(found('arya'), ['arya-2-2009']);
    expect(creditedWhy.containsKey('arya-2-2009'), isFalse);
    expect(DubNames.of(c).byTitle['arya-2-2009'], hasLength(2));
  });

  test('a catalogue without the page has no dub names', () {
    final path = build(dub: false);
    final c = Catalogue(path);
    open.add(c);
    catalogueSource = () => c;
    expect(dubNames, isNull);
    final rows = Catalogue.readAll(path);
    final view = browse(
      'all',
      {'q': 'arya ek deewana'},
      Store(File('${dir.path}/s.json')),
      rows,
      1,
    );
    expect(view.results, isEmpty);
  });
}
