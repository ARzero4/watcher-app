// The clock by the timeline, the picture's enhancement chosen for a copy, and the loading circle
// during a copy switch.
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/engine.dart';
import 'package:watcher/player/watch_page.dart' show clockText, loadingCircle, pinchZoom;

void main() {
  test('the clock tells the time played, the time left at the speed playing, or the end', () {
    expect(clockText('elapsed', at: 723, length: 2700), '12:03 / 45:00');
    expect(clockText('left', at: 723, length: 2700), '32:57 left');
    // At 1.5× the 32:57 left takes 21:58.
    expect(clockText('left', at: 723, length: 2700, speed: 1.5), '21:58 left');
    final now = DateTime(2026, 12, 7, 23, 8, 44);
    expect(clockText('ends', at: 723, length: 2700, now: now), 'Ends at 23:41');
    expect(clockText('ends', at: 723, length: 2700, now: now, use24: false), 'Ends at 11:41 pm');
    expect(
      clockText('ends', at: 0, length: 600, now: DateTime(2026, 12, 7, 0, 5), use24: false),
      'Ends at 12:15 am',
    );
    // Nothing known of the length yet; a live stream says only how far it's played.
    expect(clockText('left', at: 0, length: 0), '');
    expect(clockText('ends', at: 90, length: 0), '1:30');
  });

  test('a pinch zooms the picture from half to three times, 100% caught near it', () {
    expect(pinchZoom(1, 1.5), 1.5);
    expect(pinchZoom(1.5, 2), 3.0);
    expect(pinchZoom(1, 0.2), 0.5);
    expect(pinchZoom(1.5, 0.68), 1.0);
    expect(pinchZoom(1, 1.234), 1.23);
  });

  test('during a copy switch the circle waits for the old copy to go or stop', () {
    bool circle({bool started = false, bool failed = false, bool old = false, bool held = false}) =>
        loadingCircle(started: started, failed: failed, oldPlaying: old, oldHeld: held);
    // A first copy opening: the circle.
    expect(circle(), isTrue);
    // Another taking over while the one before plays on: none over it.
    expect(circle(old: true), isFalse);
    // The one before stopped to load meanwhile: the viewer is waiting, so the circle.
    expect(circle(old: true, held: true), isTrue);
    // Playing, or given up: none.
    expect(circle(started: true), isFalse);
    expect(circle(failed: true), isFalse);
  });

  test('the picture is enhanced only when chosen, and sharpened only below 1080p', () {
    expect(enhanceFor(on: false, height: 480, anime: true).shaders, isEmpty);
    expect(enhanceFor(on: false, height: 480, anime: true).deband, isFalse);
    final sharp = enhanceFor(on: true, height: 2160, anime: true);
    expect((sharp.deband, sharp.scale), (true, null));
    expect(sharp.shaders, isEmpty);
    expect(enhanceFor(on: true, height: 720, anime: true).shaders, anime4k);
    final film = enhanceFor(on: true, height: 720, anime: false);
    expect(film.scale, 'ewa_lanczossharp');
    expect(film.shaders, isEmpty);
    // The phone's chip drawing straight onto the screen takes none of it.
    expect(enhanceFor(on: true, height: 720, anime: true, direct: true).deband, isFalse);
  });

  test('the shaders used are shipped, each by name, with their licence', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final name in anime4k) {
      final file = File('assets/shaders/$name');
      expect(file.existsSync(), isTrue, reason: name);
      expect(file.readAsStringSync(), contains('MIT License'));
      expect(pubspec, contains('- assets/shaders/$name'));
      // In the app's own files, as the engine reads it.
      final data = await rootBundle.load('assets/shaders/$name');
      expect(data.lengthInBytes, file.lengthSync(), reason: name);
    }
    expect(File('assets/licences/anime4k.txt').existsSync(), isTrue);
  });
}
