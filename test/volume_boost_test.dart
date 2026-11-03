import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/volume_boost.dart';

void main() {
  Loudness up(double volume, double boost, {double hand = 1}) =>
      stepVolume(volume: volume, boost: boost, by: 0.05, hand: hand);
  Loudness down(double volume, double boost, {double hand = 1}) =>
      stepVolume(volume: volume, boost: boost, by: -0.05, hand: hand);

  test('below full, the volume moves and no boost starts', () {
    expect(up(0.5, 1).volume, closeTo(0.55, 1e-9));
    expect(up(0.5, 1).boost, 1.0);
    expect(up(0.98, 1), (volume: 1.0, boost: 1.0));
    expect(down(0.5, 1).volume, closeTo(0.45, 1e-9));
    expect(down(0.02, 1), (volume: 0.0, boost: 1.0));
  });

  test('past full, the boost rises a quarter at a time up to its top', () {
    var now = (volume: 1.0, boost: 1.0);
    final seen = <double>[];
    for (var i = 0; i < 6; i++) {
      now = up(now.volume, now.boost);
      seen.add(now.boost);
    }
    expect(seen, [1.25, 1.5, 1.75, 2.0, 2.0, 2.0]);
    expect(now.volume, 1.0);
    expect(boostTop, 2.0);
  });

  test('down takes the boost back to 100% first, then the volume', () {
    var now = (volume: 1.0, boost: 1.75);
    final seen = <Loudness>[];
    for (var i = 0; i < 5; i++) {
      now = down(now.volume, now.boost);
      seen.add(now);
    }
    expect(seen.map((l) => l.boost), [1.5, 1.25, 1.0, 1.0, 1.0]);
    expect(seen.take(3).every((l) => l.volume == 1), isTrue);
    expect(seen[4].volume, closeTo(0.9, 1e-9));
  });

  test('a hand-set boost is where the steps start, and what they come back to', () {
    // Hand-set 130%: up goes on to 150%, then 175%.
    expect(up(1, 1, hand: 1.3).boost, 1.5);
    expect(up(1, 1.5, hand: 1.3).boost, 1.75);
    // Down from 150% passes 125%, below the hand-set boost, so its own goes off.
    expect(down(1, 1.5, hand: 1.3), (volume: 1.0, boost: 1.0));
    // With none of its own on, down is the volume, as before.
    expect(down(1, 1, hand: 1.3).volume, closeTo(0.95, 1e-9));
    // A hand-set boost already at the top needs nothing more.
    expect(up(1, 1, hand: 2), (volume: 1.0, boost: 1.0));
  });

  test('a phone a hair below full still counts as full', () {
    expect(up(0.9995, 1).boost, 1.25);
  });

  test('the louder boost plays, never past the top', () {
    expect(playingBoost(1.3, 1), 1.3);
    expect(playingBoost(1.3, 1.5), 1.5);
    expect(playingBoost(1, 3), 2.0);
  });

  test('a drag runs on one scale through full into the boost', () {
    expect(loudnessLevel(0.6, 1), 0.6);
    expect(loudnessLevel(1, 1.5), 1.5);
    expect(loudnessAt(0.6), (volume: 0.6, boost: 1.0));
    expect(loudnessAt(-0.2), (volume: 0.0, boost: 1.0));
    expect(loudnessAt(1.1), (volume: 1.0, boost: 1.0));
    expect(loudnessAt(1.3), (volume: 1.0, boost: 1.25));
    expect(loudnessAt(1.5), (volume: 1.0, boost: 1.5));
    expect(loudnessAt(9), (volume: 1.0, boost: 2.0));
  });

  test('the volume says the boost while it is on', () {
    expect(volumeText(0.8), 'Volume 80%');
    expect(volumeText(1, boost: 1.25), 'Volume 125%');
    expect(volumeText(1, boost: 1.25, hand: 1.5), 'Volume 150%');
    // A hand-set boost alone shows the volume, as before.
    expect(volumeText(1, hand: 1.5), 'Volume 100%');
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
}
