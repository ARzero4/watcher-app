import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';

Stream stream(String name, [String? description, String addon = 'Add-on']) =>
    Stream({'url': 'https://x/$name', 'name': name, 'description': ?description, 'addon': addon});

void main() {
  test('reads what an add-on writes about a stream', () {
    final i = StreamInfo.of(
      stream('Film 1080p', 'Film.2024.1080p.WEB-DL.DDP5.1.Atmos.HDR.x265\n💾 2.4 GB 👤 120 🇮🇳 Hindi'),
    );
    expect(i.height, 1080);
    expect(i.hdr, isTrue);
    expect(i.source, 'Web download');
    expect(i.codec, 'HEVC');
    expect(i.channels, 5.1);
    expect(i.atmos, isTrue);
    expect(i.bytes, 2400000000);
    expect(i.seeders, 120);
    expect(i.languages, {'hin'});
    expect(i.summary, '1080p, HDR, Web download, 2.4 GB, Hindi, Atmos, 120 seeding');
  });

  test('knows a cinema recording, but not a file that merely ends in .ts', () {
    expect(StreamInfo.of(stream('Film 2025 HDCAM')).camera, isTrue);
    expect(StreamInfo.of(stream('Film 2025 720p TS')).camera, isTrue);
    expect(StreamInfo.of(stream('film.ts', 'segment.ts 1080p')).camera, isFalse);
    expect(StreamInfo.of(stream('4K UHD Remux')).height, 2160);
    expect(StreamInfo.of(stream('Plain')).summary, '');
  });

  test('best match puts the viewer’s language first and cinema recordings last', () {
    final english = stream('1080p BluRay English');
    final hindi = stream('720p WEB-DL Hindi');
    final cam = stream('1080p HDCAM Hindi');
    final dv = stream('2160p DV WEB-DL Hindi');
    final sorted = sortStreams([english, cam, dv, hindi], viewing: const Viewing(language: 'hin'));
    expect(sorted, [hindi, english, dv, cam]);
    // Without a language preference, the cleaner, sharper copy leads.
    expect(sortStreams([hindi, english]).first, english);
  });

  test('sorts by quality and size, and narrows by picture, language and recordings', () {
    final sd = stream('480p DVDRip', '💾 700 MB');
    final hd = stream('1080p WEB-DL', '💾 2.1 GB');
    final uhd = stream('2160p Remux', '💾 40 GB');
    final unknown = stream('Some copy');
    final all = [sd, hd, unknown, uhd];
    expect(sortStreams(all, by: StreamSort.quality), [uhd, hd, sd, unknown]);
    expect(sortStreams(all, by: StreamSort.smallest), [sd, hd, uhd, unknown]);
    expect(sortStreams(all, by: StreamSort.largest), [uhd, hd, sd, unknown]);
    expect(sortStreams(all, band: '1080'), [hd]);
    expect(sortStreams(all, band: 'lower'), [sd]);
    final cam = stream('CAMRip');
    expect(sortStreams([cam, hd], hideCamera: true), [hd]);
    final tamil = stream('1080p Tamil');
    expect(sortStreams([hd, tamil], onlyLanguage: 'tam'), [tamil]);
    final a = stream('x', null, 'Zeta'), b = stream('y', null, 'alpha');
    expect(sortStreams([a, b], by: StreamSort.addon), [b, a]);
  });

  test('the player tries a chosen stream first, then the best for this device', () {
    final english = stream('1080p BluRay English');
    final hindi = stream('720p WEB-DL Hindi');
    const hin = Viewing(language: 'hin');
    expect(playOrder([english, hindi], null, null, viewing: hin), [hindi, english]);
    expect(playOrder([english, hindi], streamKey(english.url), null, viewing: hin), [
      english,
      hindi,
    ]);
  });

  test('the same file from two add-ons counts as one stream', () {
    final a = Stream({
      'url': 'https://one/x.mkv',
      'name': '1080p',
      'description': '💾 2.1 GB',
      'behaviorHints': {'filename': 'Film.2001.1080p.mkv'},
    });
    final b = Stream({
      'url': 'https://two/y.mkv',
      'name': '1080p',
      'behaviorHints': {'filename': 'film.2001.1080p.MKV'},
    });
    final c = Stream({'url': 'https://three/z', 'name': '1080p', 'description': '2.1 GB'});
    final d = Stream({'url': 'https://four/w', 'name': '1080p WEB', 'description': '2.1 GB'});
    final e = Stream({'url': 'https://five/v', 'name': '720p'});
    String key(Stream s) => sameStream(s, StreamInfo.of(s));
    expect(key(a), key(b));
    expect(key(c), key(d));
    expect(key(c), isNot(key(e)));
  });

  test('best for you aims at the screen and stays within the connection', () {
    final uhd = stream('2160p WEB-DL', '💾 20 GB');
    final hd = stream('1080p WEB-DL', '💾 4 GB');
    final sd = stream('720p WEB-DL', '💾 1.5 GB');
    // A 4K screen with room to spare takes the 4K copy; a 1080p one doesn't need it.
    expect(sortStreams([sd, hd, uhd], viewing: const Viewing(screen: 2160)).first, uhd);
    expect(sortStreams([sd, uhd, hd], viewing: const Viewing(screen: 1080)).first, hd);
    // At 1 MB a second, a 2-hour film can be at most about 7 GB: the 4K copy would buffer.
    const slow = Viewing(screen: 2160, speed: 1e6, minutes: 120);
    expect(sortStreams([uhd, hd, sd], viewing: slow).first, hd);
    expect(StreamInfo.of(uhd).quality, '4K');
    expect(StreamInfo.of(stream('1080p HDR')).quality, '1080p HDR');
    expect(StreamInfo.of(hd).size, '4.0 GB');
  });
}
