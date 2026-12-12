// Intros found by comparing two episodes' sound (intro_finder.dart): made-up episodes of
// shifting noise, with the same tune at different places in each, at another volume.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/intro_finder.dart';

const rate = 16000;

// A tune as music is: a chord from a small scale every half second, each note with its
// harmonics up to 3 kHz, and a drum (a burst of noise) on each beat, the same for the same [seed].
List<double> tune(int seconds, int seed) {
  final r = Random(seed);
  const scale = [131.0, 147.0, 165.0, 196.0, 220.0, 262.0, 294.0, 330.0];
  final out = List<double>.filled(seconds * rate, 0);
  final drum = [
    for (var i = 0; i < rate ~/ 10; i++) (r.nextDouble() * 2 - 1) * (1 - i / (rate / 10)),
  ];
  for (var n = 0; n < seconds * 2; n++) {
    final notes = [for (var k = 0; k < 3; k++) scale[r.nextInt(scale.length)]];
    for (var i = 0; i < rate ~/ 2; i++) {
      final t = i / rate;
      var v = 0.0;
      for (final f in notes) {
        for (var h = 1; h * f < 3000; h++) {
          v += sin(2 * pi * f * h * t) / h;
        }
      }
      if (i < drum.length) v += drum[i] * 2;
      out[n * rate ~/ 2 + i] = v * 0.08;
    }
  }
  return out;
}

// An episode: noise whose loudness and colour shift every quarter second (standing in for
// talk and sound), with [intro] laid over it from [at] seconds, scaled by [gain].
Int16List episode(int seconds, int seed, {List<double>? intro, int at = 0, double gain = 1}) {
  final r = Random(seed);
  final out = Int16List(seconds * rate);
  var level = 0.1, smooth = 0.5, y = 0.0;
  for (var i = 0; i < out.length; i++) {
    if (i % (rate ~/ 4) == 0) {
      level = 0.02 + r.nextDouble() * 0.2;
      smooth = 0.1 + r.nextDouble() * 0.8;
    }
    y = smooth * y + (1 - smooth) * (r.nextDouble() * 2 - 1);
    var v = y * level;
    final k = i - at * rate;
    if (intro != null && k >= 0 && k < intro.length) v = v * 0.2 + intro[k] * gain;
    out[i] = (v.clamp(-1.0, 1.0) * 32767).round();
  }
  return out;
}

void main() {
  test('two silences are not an intro', () {
    // Digital silence (or a steady hum) prints as 0 at every step: alike only by chance.
    final a = Int32List(600), b = Int32List(600);
    expect(sharedStretch(a, b), isNull);
  });

  test('the same intro at different places in two episodes is found in both', () {
    final song = tune(60, 7);
    final a = fingerprintOf(episode(240, 1, intro: song, at: 100), rate);
    final b = fingerprintOf(episode(240, 2, intro: song, at: 40, gain: 0.6), rate);
    final found = sharedStretch(a, b);
    expect(found, isNotNull);
    expect(found!.startA, closeTo(100, 2));
    expect(found.endA, closeTo(160, 2));
    expect(found.startB, closeTo(40, 2));
    expect(found.endB, closeTo(100, 2));
    expect(sureOf(found), greaterThan(0.5));
    // The ends where the intro ends, not a second after it (a smoothing that trailed behind).
    expect(found.endA, closeTo(160, 0.6));
    expect(found.endB, closeTo(100, 0.6));
    expect(found.startA, closeTo(100, 0.6));
  });

  test('episodes with nothing in common share nothing', () {
    final a = fingerprintOf(episode(240, 3, intro: tune(60, 8), at: 50), rate);
    final b = fingerprintOf(episode(240, 4, intro: tune(60, 9), at: 50), rate);
    expect(sharedStretch(a, b), isNull);
  });

  test('a fingerprint comes back the same from its bytes', () {
    final print = fingerprintOf(episode(10, 5), rate);
    expect(printFrom(printBytes(print)), print);
  });
}
