// Which series' new episodes are told (coming.dart's followedTitles, series_alerts.dart): My list
// or played in the last 60 days, the title page's bell either way, and a thumbs down stops it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/coming.dart';
import 'package:watcher/data/series_alerts.dart';
import 'package:watcher/data/store.dart';

void main() {
  test('followed: My list, played lately, or the bell; not muted or thumbed down', () {
    final dir = Directory.systemTemp.createTempSync('watcher-alerts-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final alerts = SeriesAlerts.shared;
    addTearDown(() {
      alerts.followed.clear();
      alerts.muted.clear();
    });
    final now = DateTime(2026, 12, 7);
    int daysAgo(int n) => now.subtract(Duration(days: n)).millisecondsSinceEpoch;
    final store = Store(File('${dir.path}/w.json'))
      ..list = ['listed']
      ..progress = {
        'recent/1:1': {'time': 300, 'duration': 3000, 'updated': daysAgo(10)},
        'old/1:1': {'time': 300, 'duration': 3000, 'updated': daysAgo(90)},
        'disliked/1:1': {'time': 300, 'duration': 3000, 'updated': daysAgo(1)},
      };
    store.setRating('disliked', -1);
    expect(followedTitles(store, now: now), {'listed', 'recent'});
    alerts.follow('old', true);
    alerts.follow('listed', false);
    expect(followedTitles(store, now: now), {'recent', 'old'});
    alerts.follow('listed', true);
    expect(followedTitles(store, now: now), {'recent', 'old', 'listed'});
  });
}
