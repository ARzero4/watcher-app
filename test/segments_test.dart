// Skip times from the catalogue, and catalogues built before they were added.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-segments-'));
  tearDown(() => dir.deleteSync(recursive: true));

  String build({bool segments = true}) {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Drama"]')''');
    if (segments) {
      db
        ..execute(
          'CREATE TABLE segments (slug TEXT NOT NULL, season INTEGER NOT NULL, '
          'episode INTEGER NOT NULL, intro_start REAL, intro_end REAL, recap_start REAL, '
          'recap_end REAL, credits_start REAL, credits_end REAL, '
          'PRIMARY KEY (slug, season, episode)) WITHOUT ROWID',
        )
        ..execute(
          "INSERT INTO segments VALUES ('show', 1, 2, 30, 95.5, NULL, NULL, 1300, 1380)",
        )
        ..execute("INSERT INTO segments VALUES ('film', 0, 0, NULL, NULL, NULL, NULL, 5400, 5350)");
    }
    db.close();
    return path;
  }

  test('an episode’s known parts are read, and unknown ones are null', () {
    final catalogue = Catalogue(build());
    final s = catalogue.segments('show', 1, 2)!;
    expect(s.intro, (start: 30.0, end: 95.5));
    expect(s.recap, isNull);
    expect(s.credits, (start: 1300.0, end: 1380.0));
    // An end before its start is no use to a skip button.
    expect(catalogue.segments('film', 0, 0)!.credits, isNull);
    expect(catalogue.segments('show', 1, 3), isNull);
    catalogue.close();
  });

  test('a catalogue from before skip times reads none', () {
    final catalogue = Catalogue(build(segments: false));
    expect(catalogue.segments('show', 1, 2), isNull);
    catalogue.close();
    expect(catalogue.segments('show', 1, 2), isNull, reason: 'a closed catalogue reads nothing');
  });
}
