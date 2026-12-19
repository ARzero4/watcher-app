// The player on phones, TVs and boxes short of memory (docs/device-audit.md): the still held over
// a switch, the store sized by a copy's bitrate, the boost's filter and the lane's parts.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/engine.dart';
import 'package:watcher/player/fast_lane.dart';
import 'package:watcher/player/still_frame.dart';
import 'package:watcher/player/volume_boost.dart';

void main() {
  group('the still over a switch', () {
    test('its size is told from its bytes, rows padded or not', () {
      // 4 by 2, rows of exactly 16 bytes.
      expect(frameSize(32, [(4, 2)]), (width: 4, height: 2, stride: 16));
      // Rows padded to 64 bytes: still 4 by 2.
      expect(frameSize(128, [(4, 2)]), (width: 4, height: 2, stride: 64));
      // The first size that doesn't fit is passed over for one that does.
      expect(frameSize(32, [(5, 3), (4, 2)]), (width: 4, height: 2, stride: 16));
      expect(frameSize(33, [(4, 2)]), isNull);
      expect(frameSize(32, [(0, 0)]), isNull);
      // Rows far longer than the picture's pixels: another size, not this one.
      expect(frameSize(4096, [(4, 2)]), isNull);
    });

    test('made smaller, keeping its shape, as opaque RGBA', () {
      // 4 by 2 of BGR0: each pixel's blue is its index, green 100, red 200, the fourth byte 0.
      final raw = Uint8List(32);
      for (var i = 0; i < 8; i++) {
        raw[i * 4] = i;
        raw[i * 4 + 1] = 100;
        raw[i * 4 + 2] = 200;
      }
      final same = shrinkFrame(raw, width: 4, height: 2, stride: 16, most: 10);
      expect((same.width, same.height), (4, 2));
      expect(same.rgba.sublist(0, 8), [200, 100, 0, 255, 200, 100, 1, 255]);
      final half = shrinkFrame(raw, width: 4, height: 2, stride: 16, most: 2);
      expect((half.width, half.height), (2, 1));
      // Every other pixel of the first row, red first, opaque.
      expect(half.rgba, [200, 100, 0, 255, 200, 100, 2, 255]);
    });
  });

  group('the store', () {
    const mb = 1024 * 1024;
    test('a 4K copy on a phone gets 30 s ahead, within the phone\'s most', () {
      // 40 Mbps: 5 MB a second, 150 MB for 30 s.
      expect(Engine.storeFor(android: true, tv: false, low: false, rate: 5.0 * mb), (150, 24));
      // 100 Mbps: no more than 192 MB.
      expect(Engine.storeFor(android: true, tv: false, low: false, rate: 12.5 * mb), (192, 24));
      // A light copy keeps the phone's own, never less.
      expect(Engine.storeFor(android: true, tv: false, low: false, rate: 0.3 * mb), (96, 24));
      // A TV to 128, a box short of memory keeps its own, a computer's is ample.
      expect(Engine.storeFor(android: true, tv: true, low: false, rate: 12.5 * mb), (128, 16));
      expect(Engine.storeFor(android: true, tv: true, low: true, rate: 12.5 * mb), (24, 8));
      expect(Engine.storeFor(android: false, tv: false, low: false, rate: 12.5 * mb), (512, 128));
      // Under Data Saver, little ahead whatever the copy.
      expect(
        Engine.storeFor(android: true, tv: false, low: false, dataSaver: true, rate: 5.0 * mb),
        (32, 8),
      );
    });

    test('a phone fills its store again once a third of it is left', () {
      expect(Engine.refillAt(android: false, held: 120), 0);
      expect(Engine.refillAt(android: true), 10);
      // Ten seconds held of a 4K copy: filled all the time.
      expect(Engine.refillAt(android: true, held: 10), 10);
      expect(Engine.refillAt(android: true, held: 90), 30);
      expect(Engine.refillAt(android: true, held: 600), 60);
    });
  });

  test('the boost stays in the filters at 0 dB, its gain changed in place', () {
    expect(boostFilter(1.0), isNull);
    expect(boostFilterAt(0), '@boost:lavfi=[volume=0.0dB,alimiter=limit=0.97]');
    expect(boostFilter(2.0), boostFilterAt(6.0));
  });

  test('a TV or a box short of memory holds fewer parts ahead in the lane', () {
    final was = FastLane.small;
    addTearDown(() => FastLane.small = was);
    FastLane.small = false;
    final usual = (FastLane.ahead, FastLane.mostAhead);
    FastLane.small = true;
    expect(FastLane.ahead, lessThan(usual.$1));
    expect(FastLane.mostAhead, lessThan(usual.$2));
    expect(FastLane.mostAhead, greaterThanOrEqualTo(FastLane.ahead));
  });
}
