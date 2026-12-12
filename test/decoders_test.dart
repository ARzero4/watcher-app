import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/decoders.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';

StreamInfo info(String name) => StreamInfo.of(Stream({'url': 'https://x/$name', 'name': name}));

void main() {
  late PlayerPrefs prefs;
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('watcher-decoders');
    prefs = PlayerPrefs(File('${dir.path}/player.json'));
  });

  test('reads ten-bit colour from the name, and from HDR', () {
    expect(info('Film 1080p x265 10bit').tenBit, isTrue);
    expect(info('Film 2160p HDR HEVC').tenBit, isTrue);
    expect(info('Film 1080p x264').tenBit, isFalse);
  });

  test('a phone plays what its hardware decodes, and small copies without it', () {
    final phone = Decoders({
      'H.264': (height: 2160, tenBitHeight: 0),
      'HEVC': (height: 2160, tenBitHeight: 2160),
    });
    expect(phone.decodes(info('Film 2160p HDR HEVC'), prefs), isTrue);
    expect(phone.decodes(info('Film 2160p x264'), prefs), isTrue);
    // No AV1 chip: only up to 1080p, in eight bits.
    expect(phone.decodes(info('Film 2160p AV1'), prefs), isFalse);
    expect(phone.decodes(info('Film 1080p AV1'), prefs), isTrue);
    expect(phone.decodes(info('Film 1080p AV1 10bit'), prefs), isFalse);
  });

  test('ten-bit counts only up to the size a ten-bit decoder takes', () {
    final phone = Decoders({'HEVC': (height: 2160, tenBitHeight: 1080)});
    expect(phone.decodes(info('Film 2160p HEVC'), prefs), isTrue);
    expect(phone.decodes(info('Film 2160p HDR HEVC'), prefs), isFalse);
    expect(phone.decodes(info('Film 1080p HDR HEVC'), prefs), isTrue);
  });

  test('a copy whose name gives no size is not held back', () {
    final phone = Decoders({'H.264': (height: 1080, tenBitHeight: 0)});
    expect(phone.decodes(info('Downloaded'), prefs), isTrue);
  });

  test('what dropped frames is left out, by what was decoded, then forgotten', () {
    final phone = Decoders({'HEVC': (height: 2160, tenBitHeight: 2160)});
    Decoders.tooHeavy('HEVC', 2160, true, prefs);
    expect(phone.decodes(info('Film 2160p HDR HEVC'), prefs), isFalse);
    expect(phone.decodes(info('Film 1080p HDR HEVC'), prefs), isTrue);
    expect(phone.decodes(info('Film 2160p HEVC'), prefs), isTrue);
    Decoders.forget(prefs);
    expect(phone.decodes(info('Film 2160p HDR HEVC'), prefs), isTrue);
  });

  test('an old note of a copy too heavy runs out', () {
    final phone = Decoders({'HEVC': (height: 2160, tenBitHeight: 2160)});
    final old = DateTime.now().subtract(const Duration(days: 4)).millisecondsSinceEpoch;
    prefs.set({
      'tooHeavy': {
        'HEVC 10': {'height': 2160, 'at': old},
      },
    });
    expect(phone.decodes(info('Film 2160p HDR HEVC'), prefs), isTrue);
  });

  test('the player names codecs the way copies do', () {
    expect(Decoders.codecNamed('hevc'), 'HEVC');
    expect(Decoders.codecNamed('h264'), 'H.264');
    expect(Decoders.codecNamed('mpeg2video'), isNull);
  });

  test('ranking puts a copy the phone cannot decode below one it can', () {
    bool decodes(StreamInfo i) => (i.height ?? 0) <= 1080;
    final sharp = bestScore(info('Film 2160p HEVC'), Viewing(screen: 2160, decodes: decodes));
    final soft = bestScore(info('Film 1080p HEVC'), Viewing(screen: 2160, decodes: decodes));
    expect(soft, lessThan(sharp));
  });

  test('a phone draws straight to the screen once the usual drawing failed it, for a week', () {
    expect(Decoders.drawDirect(prefs), isFalse);
    Decoders.needDirect(prefs);
    expect(Decoders.drawDirect(prefs), isTrue);
    expect(Decoders.drawDirect(prefs, now: DateTime.now().add(const Duration(days: 8))), isFalse);
    // Forgetting what was learnt forgets this too.
    Decoders.forget(prefs);
    expect(Decoders.drawDirect(prefs), isFalse);
  });

  test('the old Direct to screen switch is dropped from what was saved', () {
    final dir = Directory.systemTemp.createTempSync('watcher-direct');
    final file = File('${dir.path}/player.json')
      ..writeAsStringSync('{"directToScreen": true, "zoom": 2.0, "miniOnTop": true}');
    final old = PlayerPrefs(file);
    expect(old.values.containsKey('directToScreen'), isFalse);
    expect(old.values.containsKey('zoom'), isFalse);
    expect(old.values.containsKey('miniOnTop'), isFalse);
    dir.deleteSync(recursive: true);
  });
}
