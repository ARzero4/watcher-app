// Subtitles synced by ear (subtitle_sync.dart): a film's loudness made up from where its lines
// are spoken, against subtitles off by a delay, made for another frame rate, or for nothing.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/subtitle_sync.dart';

// Lines of 1-4 s, 1-6 s apart, over [minutes].
List<Cue> lines(Random r, double minutes) {
  final cues = <Cue>[];
  var at = 5.0;
  while (at < minutes * 60) {
    final long = 1 + r.nextDouble() * 3;
    cues.add((from: at, to: at + long));
    at += long + 1 + r.nextDouble() * 5;
  }
  return cues;
}

// What the meter would hear: speech about 12 LU over a background that drifts, with noise, and
// now and then a loud bang that isn't speech.
Heard hear(List<Cue> spoken, Random r, double minutes) {
  final heard = Heard();
  for (var t = 0.0; t < minutes * 60; t += Heard.step) {
    final talking = spoken.any((c) => t >= c.from && t < c.to);
    final background = -38 + 4 * sin(t / 90);
    final bang = r.nextDouble() < 0.01 ? 15 : 0;
    heard.add(t, background + (talking ? 12 : 0) + bang + r.nextDouble() * 3);
  }
  return heard;
}

void main() {
  test('a subtitle 3.2 s early is found 3.2 s early, and sure', () {
    final r = Random(1);
    final cues = lines(r, 6);
    final spoken = [for (final c in cues) (from: c.from + 3.2, to: c.to + 3.2)];
    final fit = subFitOf(cues, hear(spoken, r, 6).speech());
    expect(fit, isNotNull);
    expect(fit!.delay, closeTo(3.2, 0.15));
    expect(fit.ratio, 1.0);
    expect(sure(fit), isTrue);
  });

  test('a delay between the coarse search’s steps is still found to the tenth', () {
    final r = Random(7);
    final cues = lines(r, 6);
    final spoken = [for (final c in cues) (from: c.from - 2.7, to: c.to - 2.7)];
    final fit = subFitOf(cues, hear(spoken, r, 6).speech());
    expect(fit!.delay, closeTo(-2.7, 0.15));
    expect(sure(fit), isTrue);
  });

  test('a subtitle made for 25 fps on a 23.976 film is found by its frame rate', () {
    final r = Random(2);
    final cues = lines(r, 8);
    const ratio = 25 / 23.976;
    final spoken = [for (final c in cues) (from: c.from * ratio - 1.5, to: c.to * ratio - 1.5)];
    final fit = subFitOf(cues, hear(spoken, r, 8).speech());
    expect(fit, isNotNull);
    expect(fit!.ratio, closeTo(ratio, 1e-9));
    expect(fit.delay, closeTo(-1.5, 0.2));
    expect(sure(fit), isTrue);
  });

  test('a subtitle for something else is not sure anywhere', () {
    final r = Random(3);
    final fit = subFitOf(lines(r, 6), hear(lines(Random(99), 6), r, 6).speech());
    expect(sure(fit), isFalse);
  });

  test('too little heard says nothing', () {
    final r = Random(4);
    final cues = lines(r, 6);
    expect(subFitOf(cues, hear(cues, r, 0.5).speech()), isNull);
  });

  test('a damaged time with endless hours is read as a time, never a crash', () {
    final huge = '${'9' * 40}:00:01,000 --> ${'9' * 40}:00:02,000\nHi\n';
    expect(() => cuesOf(huge), returnsNormally);
    for (final c in cuesOf(huge)) {
      expect(c.from.isFinite, isTrue);
    }
  });

  test('cues are read from WebVTT and SubRip, and retimed in place', () {
    const vtt =
        'WEBVTT\n\n1\n00:00:01.500 --> 00:00:03.000 align:start\nHello\n\n'
        '01:02.250 --> 01:04.000\nThere\n';
    expect(cuesOf(vtt), [(from: 1.5, to: 3.0), (from: 62.25, to: 64.0)]);
    const srt = '1\n00:00:10,000 --> 00:00:12,500\nHi\n';
    expect(cuesOf(srt), [(from: 10.0, to: 12.5)]);
    final twice = retimed(vtt, 2);
    expect(twice, contains('00:00:03.000 --> 00:00:06.000 align:start'));
    expect(twice, contains('There'));
    expect(retimed(srt, 2), contains('00:00:20,000 --> 00:00:25,000'));
  });

  test('loudness from decoded sound matches the player meter on the same tone', () {
    // The tone the meter was checked with: a quiet hum, with a loud 1 kHz burst every other
    // second (the meter read -38.5 and -9.0 LUFS).
    const rate = 48000;
    final samples = Int16List(rate * 6);
    for (var i = 0; i < samples.length; i++) {
      final t = i / rate;
      final loud = t.floor() % 2 == 1;
      final v = 0.02 * sin(2 * pi * 120 * t) + (loud ? 0.5 * sin(2 * pi * 1000 * t) : 0);
      samples[i] = (v * 32767).round();
    }
    final heard = Heard();
    hearSamples(heard, samples, rate, 100);
    final speech = heard.speech();
    expect(heard.readings, greaterThan(50));
    // Quiet at 100.4 s (the middle of a quiet second), loud at 101.5 s.
    final quiet = heard.copy();
    expect(quiet.readings, heard.readings);
    final keys = speech.keys.toList()..sort();
    expect(keys.first, (100.2 / Heard.step).floor());
    expect(speech[(101.5 / Heard.step).floor()], greaterThan(0.9));
    expect(speech[(100.5 / Heard.step).floor()], 0);
    expect(loudAt(heard, 100.5), closeTo(-38.5, 1));
    expect(loudAt(heard, 101.5), closeTo(-9.0, 0.5));
  });

  test('a subtitle whose delay changes part way is found in steps', () {
    final r = Random(5);
    final cues = lines(r, 40);
    // 2 s late in the first half, 6 s late after (a scene more in this cut).
    double move(double s) => s + (s < 1200 ? 2 : 6);
    final spoken = [for (final c in cues) (from: move(c.from), to: move(c.to))];
    final all = hear(spoken, r, 40);
    // Heard only in four stretches of two minutes, as playing and sampling ahead would give.
    final heard = Heard();
    final speech = all.speech();
    final part = {
      for (final e in speech.entries)
        if ([
          300,
          900,
          1500,
          2100,
        ].any((s) => e.key * Heard.step >= s && e.key * Heard.step < s + 120))
          e.key: e.value,
    };
    expect(heard.readings, 0);
    final whole = subFitOf(cues, part);
    expect(whole, isNotNull);
    final steps = stepsOf(cues, part, whole!);
    expect(steps, isNotNull);
    expect(steps!.ratio, 1.0);
    expect(delayAt(steps.steps, 400), closeTo(2, 0.2));
    expect(delayAt(steps.steps, 2200), closeTo(6, 0.2));
  });

  test("a WAV file's samples are found past its other chunks", () {
    final head = <int>[
      ...'RIFF'.codeUnits,
      0,
      0,
      0,
      0,
      ...'WAVE'.codeUnits,
      ...'fmt '.codeUnits,
      16,
      0,
      0,
      0,
      ...List.filled(16, 0),
      ...'data'.codeUnits,
      4,
      0,
      0,
      0,
      1,
      0,
      255,
      255,
    ];
    expect(wavSamples(Uint8List.fromList(head)), [1, -1]);
  });
}

double loudAt(Heard h, double at) => h.loudAt(at)!;
