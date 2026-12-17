// The loading circle over a film, with a fake player: it shows only when the film has really
// stopped (its time standing and mpv saying the sound has too, or that it waits to fill its
// store), and goes the moment the time moves again. Wired as watch_page.dart wires it
// (checkStall, timeMoved, showHeld, loadingCircle, the mini player's circle).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/health.dart';
import 'package:watcher/player/watch_page.dart' show loadingCircle;

// What the player says: its time (a stream, as media_kit's), whether it's playing, and what mpv
// says when asked (paused to fill its store, where the sound is). media_kit's "buffering" is
// there too, flickering as mpv's core-idle does: nothing reads it once the film plays.
class FakePlayer {
  final positions = StreamController<Duration>.broadcast(sync: false);
  final buffering = StreamController<bool>.broadcast();
  Duration at = Duration.zero;
  bool playing = true, completed = false, cachePaused = false;
  double? sound = 0;
  int asked = 0;

  // A new picture: the time moves.
  void frame(Duration step) {
    at += step;
    positions.add(at);
  }
}

// The player page's circle, wired as watch_page.dart wires it.
class Page {
  Page(this.player) {
    watch = StallWatch(
      clock: () => now,
      ask: () async {
        player.asked++;
        return (cachePaused: player.cachePaused, sound: player.sound);
      },
    );
    player.positions.stream.listen((_) => timeMoved());
  }

  final FakePlayer player;
  late final StallWatch watch;
  DateTime now = DateTime(2026, 12, 11, 20);
  bool started = false, failed = false, switching = false, handedOver = false;
  bool oldHeld = false, stalled = false;

  bool get oldPlaying => switching && !handedOver;

  // checkStall.
  Future<void> tick() async {
    final meant = player.playing && !player.completed && (started || oldPlaying);
    showHeld(await watch.check(playing: meant));
  }

  // timeMoved.
  void timeMoved() {
    if (watch.moved()) showHeld(false);
  }

  void showHeld(bool held) {
    oldHeld = oldPlaying && held;
    stalled = started && held;
  }

  bool get loadingShown =>
      loadingCircle(started: started, failed: failed, oldPlaying: oldPlaying, oldHeld: oldHeld);
  // The circle over the full player: the opening one, or the held one.
  bool get circle => loadingShown || stalled;
  // The mini player's (MiniFrame's loading).
  bool get mini => loadingShown || stalled;

  // [d] of the film, a check every 200 ms (StallWatch.every), with a new picture every 40 ms when
  // [frames], the sound moving on when [sound]. What the circle showed at each check.
  Future<List<bool>> run(
    Duration d, {
    bool frames = true,
    bool sound = true,
    Duration frameEvery = const Duration(milliseconds: 40),
  }) async {
    final seen = <bool>[];
    var since = Duration.zero;
    for (var t = Duration.zero; t < d; t += StallWatch.every) {
      for (var f = Duration.zero; f < StallWatch.every; f += const Duration(milliseconds: 40)) {
        now = now.add(const Duration(milliseconds: 40));
        since += const Duration(milliseconds: 40);
        if (sound && player.sound != null) player.sound = player.sound! + 0.04;
        if (frames && since >= frameEvery) {
          since = Duration.zero;
          player.frame(frameEvery);
        }
        await pumpEvents();
      }
      await tick();
      seen.add(circle);
      expect(mini, circle);
    }
    return seen;
  }
}

Future<void> pumpEvents() => Future<void>.delayed(Duration.zero);

void main() {
  test('playing normally, with media_kit\'s buffering flickering: no circle', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    var flicks = 0;
    player.buffering.stream.listen((_) => flicks++);
    final shown = <bool>[];
    for (var i = 0; i < 10; i++) {
      player.buffering.add(i.isEven);
      shown.addAll(await page.run(const Duration(milliseconds: 600)));
    }
    expect(flicks, greaterThan(0));
    expect(shown, everyElement(isFalse));
    // mpv wasn't even asked: the time kept moving.
    expect(player.asked, 0);
  });

  test('a picture held on screen while the sound plays on: no circle', () async {
    // A film with a variable frame rate: one picture for two seconds, the sound going on.
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    final held = await page.run(
      const Duration(seconds: 3),
      frameEvery: const Duration(milliseconds: 2000),
    );
    expect(held, everyElement(isFalse));
    expect(player.asked, greaterThan(0));
  });

  test('a time heard late (the app\'s thread busy) doesn\'t show the circle', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    // The thread was busy for 0.9 s: pictures came meanwhile, their times not yet heard when
    // the check runs. No sound reading either (a film without sound).
    player
      ..sound = null
      ..frame(const Duration(milliseconds: 900));
    page.now = page.now.add(const Duration(milliseconds: 900));
    await page.tick();
    expect(page.circle, isFalse);
  });

  test('a real stop: the circle after a moment, gone the moment the time moves', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    // Nothing comes: no picture, no sound.
    final stopped = await page.run(const Duration(seconds: 2), frames: false, sound: false);
    // Not within the first half second; by a second, yes.
    expect(stopped.take(2), everyElement(isFalse));
    expect(stopped.skip(4), everyElement(isTrue));
    // A picture: gone at once, without waiting for the next check.
    player.frame(const Duration(milliseconds: 40));
    await pumpEvents();
    expect(page.circle, isFalse);
    expect(page.stalled, isFalse);
  });

  test('a copy with no sound: a still picture isn\'t taken as held, a full store is', () async {
    final player = FakePlayer()..sound = null;
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    // One picture for two seconds; mpv isn't waiting for its store.
    final still = await page.run(const Duration(seconds: 2), frames: false, sound: false);
    expect(still, everyElement(isFalse));
    expect(player.asked, greaterThan(0));
    player.cachePaused = true;
    final stopped = await page.run(const Duration(seconds: 1), frames: false, sound: false);
    expect(stopped.last, isTrue);
  });

  test('an answer that comes after the viewer paused doesn\'t show the circle', () async {
    var now = DateTime(2026, 12, 11, 20);
    final answer = Completer<({bool cachePaused, double? sound})>();
    final watch = StallWatch(clock: () => now, ask: () => answer.future);
    now = now.add(const Duration(seconds: 1));
    final asking = watch.check(playing: true);
    await pumpEvents();
    // Paused meanwhile.
    expect(await watch.check(playing: false), isFalse);
    answer.complete((cachePaused: true, sound: null));
    expect(await asking, isFalse);
    expect(watch.held, isFalse);
  });

  test('mpv paused to fill its store: the circle at once past the moment', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    player.cachePaused = true;
    final stopped = await page.run(const Duration(seconds: 1), frames: false, sound: false);
    // At the first check past 0.6 s.
    expect(stopped.indexOf(true), 2);
    player.cachePaused = false;
    final going = await page.run(const Duration(seconds: 1));
    expect(going, everyElement(isFalse));
  });

  test('paused by the viewer: no circle, and a moment\'s grace going on again', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    player.playing = false;
    expect(await page.run(const Duration(seconds: 2), frames: false, sound: false), [
      for (var i = 0; i < 10; i++) false,
    ]);
    // Play: the watch_page's playing listener restarts the watch.
    player.playing = true;
    page.watch.restart();
    final going = await page.run(const Duration(milliseconds: 400), frames: false, sound: false);
    expect(going, everyElement(isFalse));
  });

  test('a seek: the circle only until its pictures come', () async {
    final player = FakePlayer();
    final page = Page(player)..started = true;
    await page.run(const Duration(seconds: 1));
    // The time jumps to the place sought, then stands while it loads.
    player
      ..at = const Duration(minutes: 40)
      ..positions.add(player.at);
    await pumpEvents();
    final loading = await page.run(const Duration(seconds: 2), frames: false, sound: false);
    expect(loading.first, isFalse);
    expect(loading.last, isTrue);
    player.frame(const Duration(milliseconds: 40));
    await pumpEvents();
    expect(page.circle, isFalse);
    expect(await page.run(const Duration(seconds: 1)), everyElement(isFalse));
  });

  test(
    'a copy switch: none over the copy before while it plays; then until the next plays',
    () async {
      final player = FakePlayer();
      final page = Page(player)..started = true;
      await page.run(const Duration(seconds: 1));
      // Another copy opens; the one before plays on.
      page
        ..started = false
        ..switching = true;
      expect(await page.run(const Duration(seconds: 2)), everyElement(isFalse));
      // The one before stops to load meanwhile: the viewer is waiting.
      final old = await page.run(const Duration(seconds: 2), frames: false, sound: false);
      expect(old.last, isTrue);
      expect(page.oldHeld, isTrue);
      // It goes on again: the circle goes.
      player.frame(const Duration(milliseconds: 40));
      await pumpEvents();
      expect(page.circle, isFalse);
      // The new copy takes over: the circle while it opens (the old one has gone).
      page.handedOver = true;
      expect(page.circle, isTrue);
      // It starts (its length is known): the circle goes with its first pictures.
      page.started = true;
      page.watch.restart();
      page.switching = false;
      expect(await page.run(const Duration(seconds: 2)), everyElement(isFalse));
    },
  );

  test('the mini player shows the same circle as the full player', () async {
    final player = FakePlayer();
    final page = Page(player);
    // Opening: the circle in both.
    expect(page.mini, isTrue);
    page.started = true;
    page.watch.restart();
    await page.run(const Duration(seconds: 1));
    expect(page.mini, isFalse);
    await page.run(const Duration(seconds: 2), frames: false, sound: false);
    expect(page.mini, isTrue);
    player.frame(const Duration(milliseconds: 40));
    await pumpEvents();
    expect(page.mini, isFalse);
  });

  test('a copy that said its length but has no picture yet keeps the circle', () {
    // Its length known (started), nothing drawn and no sound yet: still waiting, not black.
    expect(
      loadingCircle(
        started: true,
        failed: false,
        oldPlaying: false,
        oldHeld: false,
        pictured: false,
      ),
      isTrue,
    );
    // Its first picture drawn: the circle goes by its time moving from here.
    expect(loadingCircle(started: true, failed: false, oldPlaying: false, oldHeld: false), isFalse);
    // Failed, or the copy before still playing on over it: no circle.
    expect(
      loadingCircle(
        started: true,
        failed: true,
        oldPlaying: false,
        oldHeld: false,
        pictured: false,
      ),
      isFalse,
    );
    expect(
      loadingCircle(
        started: true,
        failed: false,
        oldPlaying: true,
        oldHeld: false,
        pictured: false,
      ),
      isFalse,
    );
  });
}
