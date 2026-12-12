import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/volume_boost.dart';

void main() {
  ({double app, double? device}) up(double app, double? device) {
    final s = stepLoudness(app: app, device: device, by: volumeStep);
    return (app: s.app, device: s.device);
  }

  ({double app, double? device}) down(double app, double? device) {
    final s = stepLoudness(app: app, device: device, by: -volumeStep);
    return (app: s.app, device: s.device);
  }

  // Steps in a row, each from where the one before left the volume and its mark, as the player
  // takes them; what each left.
  List<(double, double?)> steps(double app, double? device, List<int> presses) {
    DeviceMark? mark;
    final out = <(double, double?)>[];
    for (final p in presses) {
      final s = stepLoudness(app: app, device: device, by: p * volumeStep, mark: mark);
      (app, device, mark) = (s.app, s.device, s.mark);
      out.add((app, device));
    }
    return out;
  }

  test('up, the player’s own volume climbs in the same small steps past 100% to 200%', () {
    // Several presses from 100%: 105, 110, 115…, never straight to 200%.
    var now = (app: 1.0, device: 0.6 as double?);
    final seen = <double>[];
    for (var i = 0; i < 4; i++) {
      now = up(now.app, now.device);
      seen.add(now.app);
    }
    expect(seen, [1.05, 1.1, 1.15, 1.2]);
    expect(now.device, 0.6);
    // From silence to the top is forty steps of 5%, every one the same size.
    now = (app: 0.0, device: 0.6);
    final all = <double>[];
    for (var i = 0; i < 40; i++) {
      now = up(now.app, now.device);
      all.add(now.app);
    }
    for (var i = 1; i < all.length; i++) {
      expect(all[i] - all[i - 1], closeTo(0.05, 1e-9));
    }
    expect(all.last, boostTop);
    expect(now.device, 0.6, reason: 'the device’s volume is left as it was');
  });

  test('at 200%, more raises the device’s volume, which stops at its top', () {
    expect(up(2.0, 0.6), (app: 2.0, device: 0.65));
    expect(up(2.0, 0.98), (app: 2.0, device: 1.0));
    expect(up(2.0, 1.0), (app: 2.0, device: 1.0));
    // No device volume here: it stays at the player's top.
    expect(up(2.0, null), (app: 2.0, device: null));
  });

  test('down, the player’s own volume comes down to 5%, then the device’s', () {
    var now = (app: 2.0, device: 0.5 as double?);
    for (var i = 0; i < 39; i++) {
      now = down(now.app, now.device);
    }
    expect(now, (app: 0.05, device: 0.5));
    now = down(now.app, now.device);
    expect(now, (app: 0.05, device: 0.45));
    expect(down(0.05, 0.0), (app: 0.05, device: 0.0));
    expect(down(0.05, null), (app: 0.05, device: null));
    // Set to nothing by hand: a step down is the device's, a step up the player's.
    expect(down(0.0, 0.5), (app: 0.0, device: 0.45));
    expect(up(0.0, 0.5), (app: 0.05, device: 0.5));
  });

  test('up past 200% then down retraces: the device back first, then the player', () {
    final seen = steps(1.9, 0.5, [1, 1, 1, 1, -1, -1, -1, -1]);
    expect(seen, [
      (1.95, 0.5),
      (2.0, 0.5),
      (2.0, 0.55),
      (2.0, 0.6),
      // Down: the device back to where it was, then the player's own.
      (2.0, 0.55),
      (2.0, 0.5),
      (1.95, 0.5),
      (1.9, 0.5),
    ]);
  });

  test('down past 5% then up retraces: the device back up first, then the player', () {
    final seen = steps(0.1, 0.5, [-1, -1, -1, 1, 1, 1]);
    expect(seen, [(0.05, 0.5), (0.05, 0.45), (0.05, 0.4), (0.05, 0.45), (0.05, 0.5), (0.1, 0.5)]);
  });

  test('a swipe up and back to where it began leaves the volume as it was', () {
    final seen = steps(1.8, 0.3, [for (var i = 0; i < 9; i++) 1, for (var i = 0; i < 9; i++) -1]);
    expect(seen.last, (1.8, 0.3));
  });

  test('the device moved by something else lets go of the mark', () {
    // Raised from 50% to 60%, then the device's own keys took it down to 40%: a step down is
    // the player's again, and doesn't take the device up to "where it was".
    var s = stepLoudness(app: 2.0, device: 0.55, by: volumeStep, mark: (from: 0.5, raised: true));
    expect((s.device, s.mark), (0.6, (from: 0.5, raised: true)));
    s = stepLoudness(app: 2.0, device: 0.4, by: -volumeStep, mark: s.mark);
    expect((s.app, s.device, s.mark), (1.95, 0.4, null));
    // The player's volume set by hand off its end: the mark goes too.
    s = stepLoudness(app: 1.5, device: 0.6, by: -volumeStep, mark: (from: 0.5, raised: true));
    expect((s.app, s.device, s.mark), (1.45, 0.6, null));
  });

  test('a step from between two steps lands on a whole percent', () {
    expect(up(1.234, null).app, 1.28);
    expect(down(0.07, null).app, 0.05);
  });

  test('the volume is said as the player’s own, or the device’s', () {
    expect(volumeText(1.5), 'Volume 150%');
    expect(volumeText(0.05), 'Volume 5%');
    expect(deviceVolumeText(0.6), 'Device volume 60%');
  });

  test('the player says quality and sound in plain words', () {
    expect(pictureSize(1920, 800), '1080p');
    expect(pictureSize(3840, 1600), '4K');
    expect(pictureSize(1280, 720), '720p');
    expect(pictureSize(null, 720), isNull);
    expect(speakersName(2, 'stereo'), 'Stereo');
    expect(speakersName(6, '5.1(side)'), '5.1');
    expect(speakersName(null, '7.1'), '7.1');
    expect(speakersName(1, null), 'Mono');
    expect(speakersName(null, null), isNull);
  });

  group('the volume as mpv is told it (mpv 0.42: its volume is cubic)', () {
    // What mpv plays at its volume v: (v/100)^3 of the film's loudness.
    double heard(double mpv) => pow(mpv / 100, 3).toDouble();
    double db(double share) => 20 * log(share) / ln10;

    test('up to 100%, mpv is told the cube root, so 50% is half as loud, not an eighth', () {
      expect(mpvVolumeFor(1), closeTo(100, 1e-9));
      expect(mpvVolumeFor(0), 0);
      expect(heard(mpvVolumeFor(0.5)), closeTo(0.5, 1e-9));
      // Never past 100, where mpv's own volume would clip.
      expect(mpvVolumeFor(2), closeTo(100, 1e-9));
      expect(mpvVolumeFor(-1), 0);
    });

    test('ducked under another app’s sound to 0.3, the film is 10.5 dB down, not 31', () {
      expect(db(heard(mpvVolumeFor(0.3))), closeTo(-10.46, 0.01));
      // The sleep timer's fade the same way: half way down is half as loud.
      expect(heard(mpvVolumeFor(1 * 0.5)), closeTo(0.5, 1e-9));
    });

    test('past 100%, a boost in the filters with a limiter: 200% is twice as loud, +6 dB', () {
      expect(boostDb(1), 0);
      expect(boostDb(0.4), 0);
      expect(boostFilter(1), isNull);
      expect(boostDb(2), closeTo(6.0, 0.05));
      expect(boostDb(1.5), closeTo(3.5, 0.05));
      // Never past the top.
      expect(boostDb(5), boostDb(boostTop));
      final filter = boostFilter(2)!;
      expect(filter, startsWith('@boost:lavfi=[volume=6.0dB,'));
      expect(filter, endsWith('alimiter=limit=0.97]'));
    });
  });
}
