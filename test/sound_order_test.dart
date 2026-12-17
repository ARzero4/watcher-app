import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/playlists.dart';
import 'package:watcher/player/best_copies.dart' show describe;
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/sound_order.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';

Stream stream(String name) => Stream({'url': 'https://x/$name', 'name': name, 'addon': 'Add-on'});

List<String> order(List<String> names, Viewing v) => [
  for (final s in playOrder([for (final n in names) stream(n)], null, null, viewing: v)) s.name,
];

void main() {
  test('Hindi then English; an anime Japanese, then Hindi, then English', () {
    expect(soundOrder(), ['hin', 'eng']);
    expect(soundOrder(anime: true), ['jpn', 'hin', 'eng']);
    // A language chosen to come first, then Hindi and English as before.
    final dir = Directory.systemTemp.createTempSync('first');
    final p = PlayerPrefs(File('${dir.path}/player.json'));
    p.set({'soundFirst': 'tam'});
    expect(soundOrder(), ['tam', 'hin', 'eng']);
    expect(soundOrder(anime: true), ['jpn', 'tam', 'hin', 'eng']);
    p.set({'soundFirst': 'eng'});
    expect(soundOrder(), ['eng', 'hin']);
    p.set({'soundFirst': 'hin'});
    expect(soundOrder(), ['hin', 'eng']);
    p.flush();
    dir.deleteSync(recursive: true);
    expect(soundCode('Malayalam'), 'mal');
    expect(soundCode('or'), 'ori');
  });

  test('a language written any way is one language', () {
    for (final l in ['hi', 'hin', 'Hindi', 'hi-IN']) {
      expect(soundCode(l), 'hin');
    }
    expect(sameSound('ja', 'jpn'), isTrue);
    expect(sameSound('en-US', 'eng'), isTrue);
    expect(sameSound('', 'eng'), isFalse);
    expect(placeIn(['hin', 'eng'], {'eng', 'tam'}), 1);
    expect(placeIn(['hin', 'eng'], {'tam'}), isNull);
  });

  test('copies in Hindi come first, then English, then the rest', () {
    final v = Viewing(languages: soundOrder());
    expect(order(['1080p Tamil', '1080p English', '1080p Hindi'], v), [
      '1080p Hindi',
      '1080p English',
      '1080p Tamil',
    ]);
  });

  test('an anime: Japanese first (or no language said), then Hindi, then English', () {
    final v = Viewing(languages: soundOrder(anime: true), anime: true);
    expect(order(['1080p English', '1080p Hindi', '1080p Japanese'], v), [
      '1080p Japanese',
      '1080p Hindi',
      '1080p English',
    ]);
    // An anime's copy that says no language is nearly always in Japanese.
    expect(order(['1080p English', '1080p Hindi', '1080p WEB'], v), [
      '1080p WEB',
      '1080p Hindi',
      '1080p English',
    ]);
  });

  test('the Play button names the first language wanted that the copy has', () {
    StreamInfo info(String name) => StreamInfo.of(stream(name));
    expect(describe(info('1080p Hindi English'), soundOrder()), '1080p, Hindi');
    expect(describe(info('1080p English Tamil'), soundOrder()), '1080p, English');
    expect(describe(info('1080p Hindi Japanese'), soundOrder(anime: true)), '1080p, Japanese');
  });

  test('the track in a film: the one picked for this series, then the order', () {
    final dir = Directory.systemTemp.createTempSync('sound');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = PlayerPrefs(File('${dir.path}/player.json'));
    // A track picked in a film no longer moves Hindi off the top.
    prefs.set({'audioLang': 'en'});
    expect(prefs.trackLanguages, ['hin', 'eng']);
    prefs.series = 'show';
    prefs.set({'audioLang': 'en'});
    expect(prefs.trackLanguages, ['eng', 'hin']);
    expect(prefs.soundLanguages, ['hin', 'eng']);
    prefs
      ..series = null
      ..anime = true;
    expect(prefs.trackLanguages, ['jpn', 'hin', 'eng']);
  });

  test('a saved stream keeps the first language wanted that it offers', () async {
    String master(List<String> langs) => [
      '#EXTM3U',
      for (final l in langs) '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",LANGUAGE="$l",URI="$l.m3u8"',
      '#EXT-X-STREAM-INF:BANDWIDTH=1000,AUDIO="a"',
      'v.m3u8',
    ].join('\n');
    const media = '#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST\n';
    Future<String?> sound(List<String> langs, String wanted) async {
      String? heard;
      await planHls('http://x/m.m3u8', (url) async {
        if (url.endsWith('/m.m3u8')) return (text: master(langs), url: url);
        if (!url.endsWith('/v.m3u8')) heard = url.split('/').last.split('.').first;
        return (text: media, url: url);
      }, language: wanted);
      return heard;
    }

    expect(await sound(['en', 'hi'], 'hin,eng'), 'hi');
    expect(await sound(['en', 'ta'], 'hin,eng'), 'en');
    expect(await sound(['en', 'hi', 'ja'], 'jpn,hin,eng'), 'ja');
  });
}
