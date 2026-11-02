// Reads every series' episodes from the built catalogue (dist/watcher.db), which isn't in git,
// so this is skipped wherever it hasn't been built.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';

void main() {
  const path = 'dist/watcher.db';

  test(
    'every series page can read its episodes, and 0 never shows as a number or a name',
    () {
      final catalogue = Catalogue(path);
      final slugs = catalogue.db.select('SELECT slug FROM episodes').map((r) => r['slug'] as String);
      var episodes = 0;
      for (final slug in slugs) {
        for (final season in catalogue.seasons(slug)) {
          for (final e in season.episodes) {
            episodes++;
            expect(e.number, isNot(0), reason: slug);
            expect(e.year, isNot(0), reason: slug);
            expect(e.runtime, isNot(0), reason: slug);
            expect(e.name, isNot(''), reason: slug);
          }
        }
      }
      expect(episodes, greaterThan(1000000));
      catalogue.db.close();
    },
    skip: File(path).existsSync() ? false : 'needs dist/watcher.db',
  );
}
