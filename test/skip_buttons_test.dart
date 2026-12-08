import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/watch_page.dart' show skipScale;
import 'package:watcher/player/segments.dart';

void main() {
  test('chapters named for the intro, recap and credits give their times', () {
    const json =
        '[{"title":"Previously on","time":0},{"title":"Opening Credits","time":62.5},'
        '{"title":"Chapter 2","time":150},{"title":"End Credits","time":2500}]';
    final t = chapterTimes(json, 2600);
    expect(t.recap, (start: 0.0, end: 62.5));
    expect(t.intro, (start: 62.5, end: 150.0));
    expect(t.credits, (start: 2500.0, end: 2600.0));
  });

  test('OP and ED count only as a whole name, and odd lists give nothing', () {
    final anime = chapterTimes(
      '[{"title":"Prologue","time":0},{"title":"OP","time":90},{"title":"Part A","time":180},'
      '{"title":"ED 1","time":1300},{"title":"Preview","time":1390}]',
      1420,
    );
    expect(anime.intro, (start: 90.0, end: 180.0));
    expect(anime.credits, (start: 1300.0, end: 1390.0));
    final named = chapterTimes('[{"title":"Ed\'s story","time":0},{"title":"Top","time":60}]', 100);
    expect(named.credits, isNull);
    expect(named.intro, isNull);
    expect(chapterTimes('', 100).intro, isNull);
    expect(chapterTimes('{"x":1}', 100).intro, isNull);
    // Untitled chapters, and a part with no length, count for nothing.
    expect(chapterTimes('[{"time":0},{"title":"Intro","time":50},{"time":50}]', 100).intro, isNull);
  });

  test('the chapters win over the catalogue, part by part', () {
    const chapters = SkipTimes(intro: (start: 10, end: 70));
    const listed = SkipTimes(intro: (start: 0, end: 60), credits: (start: 1200, end: 1300));
    final both = chapters.or(listed);
    expect(both.intro, (start: 10.0, end: 70.0));
    expect(both.credits, (start: 1200.0, end: 1300.0));
    expect(SkipTimes.none.or(null).intro, isNull);
  });

  test('skip shows inside the intro, next from the credits or near the end', () {
    const t = SkipTimes(intro: (start: 30, end: 90), credits: (start: 1200, end: 1300));
    expect(skipAt(t, 20), isNull);
    expect(skipAt(t, 30)?.kind, 'intro');
    expect(skipAt(t, 89.5), isNull, reason: 'too little left to be worth skipping');
    expect(nextAt(t, 1199, 1300), isNull);
    expect(nextAt(t, 1200, 1300)?.kind, 'credits');
    expect(nextAt(SkipTimes.none, 1260, 1300), isNull);
    expect(nextAt(SkipTimes.none, 1275, 1300)?.start, 1270);
    expect(nextAt(SkipTimes.none, 20, 40), isNull, reason: 'a clip too short to have an end');
  });

  test('an intro running to the film’s end, or far too long, is never skipped to', () {
    // Times from another cut, or in the wrong units: skipping would land on the end.
    const late = SkipTimes(intro: (start: 30, end: 1298));
    expect(skipAt(late, 40, duration: 1300), isNull);
    const long = SkipTimes(recap: (start: 0, end: 400));
    expect(skipAt(long, 10, duration: 3000), isNull);
    // Past the copy's end entirely.
    const past = SkipTimes(intro: (start: 60, end: 5000));
    expect(skipAt(past, 70, duration: 1300), isNull);
    // A good one still shows, and the buttons follow the copy's length.
    const good = SkipTimes(intro: (start: 30, end: 120));
    expect(skipAt(good, 40, duration: 1300)?.end, 120);
    final b = SkipButtons();
    b.follow(late, 40, 1300, hasNext: false);
    expect(b.skip, isNull);
  });

  test('a button shows for its whole part, and once used, not until the viewer goes back', () {
    const t = SkipTimes(intro: (start: 30, end: 90));
    final b = SkipButtons();
    expect(b.follow(t, 10, 1300, hasNext: true), isFalse);
    expect(b.follow(t, 31, 1300, hasNext: true), isTrue);
    final offer = b.skip!;
    expect(b.shown(offer), offer);
    // Still there well into the part, and gone as it ends.
    b.follow(t, 85, 1300, hasNext: true);
    expect(b.shown(b.skip), offer);
    b.follow(t, 89.5, 1300, hasNext: true);
    expect(b.shown(b.skip), isNull);
    // Used: gone for the rest of the part.
    b.follow(t, 40, 1300, hasNext: true);
    b.used(offer);
    b.follow(t, 50, 1300, hasNext: true);
    expect(b.shown(b.skip), isNull);
    // Back before the intro: it can show again.
    b.follow(t, 5, 1300, hasNext: true);
    b.follow(t, 31, 1300, hasNext: true);
    expect(b.shown(b.skip), offer);
    // No next episode, no Next button.
    b.follow(t, 1290, 1300, hasNext: false);
    expect(b.next, isNull);
    b.follow(t, 1290, 1300, hasNext: true);
    expect(b.next, isNotNull);
    expect(b.clear(), isTrue);
  });

  test('Skip intro and Next episode grow with the window, up to twice', () {
    expect(skipScale(const Size(390, 844)), 1);
    expect(skipScale(const Size(1280, 720)), 1);
    expect(skipScale(const Size(1920, 1080)), 1.5);
    expect(skipScale(const Size(2560, 1440)), 2);
    expect(skipScale(const Size(3840, 2160)), 2);
    // A wide but short window goes by its height.
    expect(skipScale(const Size(3440, 720)), 1);
  });
}
