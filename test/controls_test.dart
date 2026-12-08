// Controls that behave as people expect: when a film counts as finished, and a copy's chapters.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/player/segments.dart';

void main() {
  test('finished from where the credits start, else the last 3 minutes or a film’s last 5%', () {
    // Credits known: from their start, however long they run.
    expect(Store.finishedAt('show/1:2', 2280, 2700, credits: 2290), isFalse);
    expect(Store.finishedAt('show/1:2', 2290, 2700, credits: 2290), isTrue);
    // Credits that can't be (before the middle) are ignored.
    expect(Store.finishedAt('film', 1000, 7200, credits: 600), isFalse);
    // An episode: the last 3 minutes.
    expect(Store.finishedAt('show/1:2', 2530, 2700), isTrue);
    expect(Store.finishedAt('show/1:2', 2510, 2700), isFalse);
    // A two-hour film: its last 6 minutes (5%), not 3.
    expect(Store.finishedAt('film', 6900, 7200), isTrue);
    expect(Store.finishedAt('film', 6790, 7200), isFalse);
    // A short film: still the last 3 minutes.
    expect(Store.finishedAt('short', 1650, 1800), isTrue);
  });

  test('a copy’s chapters, in order, with their titles', () {
    const json = '[{"title":"Credits","time":2500.5},{"title":"Opening","time":0},{"time":90}]';
    final chapters = chaptersOf(json);
    expect(chapters.map((c) => c.start), [0, 90, 2500.5]);
    expect(chapters.map((c) => c.title), ['Opening', '', 'Credits']);
    // One chapter, or none, or nonsense: none to show.
    expect(chaptersOf('[{"title":"All","time":0}]'), isEmpty);
    expect(chaptersOf('not json'), isEmpty);
  });
}
