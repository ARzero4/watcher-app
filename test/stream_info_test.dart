import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';

Stream stream(String name, [String? description, String addon = 'Add-on']) =>
    Stream({'url': 'https://x/$name', 'name': name, 'description': ?description, 'addon': addon});

void main() {
  test('reads what an add-on writes about a stream', () {
    final i = StreamInfo.of(
      stream(
        'Film 1080p',
        'Film.2024.1080p.WEB-DL.DDP5.1.Atmos.HDR.x265\n💾 2.4 GB 👤 120 🇮🇳 Hindi',
      ),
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
    final sorted = sortStreams([
      english,
      cam,
      dv,
      hindi,
    ], viewing: const Viewing(languages: ['hin', 'eng']));
    expect(sorted, [hindi, english, dv, cam]);
    // Without a language preference, the cleaner, sharper copy leads.
    expect(sortStreams([hindi, english]).first, english);
  });

  test('quality lists go by bitrate, not by the resolution a name gives', () {
    final big1080 = StreamInfo.of(stream('1080p Remux', '💾 30 GB'));
    final small4k = StreamInfo.of(stream('2160p WEB', '💾 8 GB'));
    final unknown720 = StreamInfo.of(stream('720p'));
    final unknown4k = StreamInfo.of(stream('2160p'));
    final sorted = [unknown720, small4k, unknown4k, big1080]..sort(byBitrate);
    expect(sorted, [big1080, small4k, unknown4k, unknown720]);
  });

  test('Auto moves down when the film keeps pausing and up only for a clear gain', () {
    // A 100-minute film: 6 GB needs 1 MB a second, 3 GB half that, 1.5 GB a quarter.
    final big = stream('2160p', '💾 6 GB'), mid = stream('1080p', '💾 3 GB');
    final small = stream('720p', '💾 1.5 GB'), unknown = stream('480p');
    final copies = [
      for (final s in [big, mid, small, unknown]) (s, StreamInfo.of(s)),
    ];
    (Stream, StreamInfo) at(Stream s) => copies.firstWhere((c) => c.$1 == s);
    expect(bestFor(copies, 2e6, 100), big);
    expect(bestFor(copies, 0.7e6, 100), mid);
    // Too slow for every copy: the lightest.
    expect(bestFor(copies, 0.1e6, 100), small);
    expect(autoStep(copies, at(big), speed: 0.7e6, minutes: 100, struggling: true), mid);
    // Pausing, but nothing lighter fits better: stays.
    expect(autoStep(copies, at(small), speed: 0.1e6, minutes: 100, struggling: true), isNull);
    // Room for more: up, but not while struggling and not to the copy already playing.
    expect(autoStep(copies, at(mid), speed: 2e6, minutes: 100, struggling: false), big);
    expect(autoStep(copies, at(big), speed: 2e6, minutes: 100, struggling: false), isNull);
    expect(autoStep(copies, at(mid), speed: 2e6, minutes: 100, struggling: true), isNull);
    // From a copy of unknown size, up only to a sharper one that fits.
    expect(autoStep(copies, at(unknown), speed: 2e6, minutes: 100, struggling: false), big);
    final unknown4k = stream('2160p plain');
    final withIt = [...copies, (unknown4k, StreamInfo.of(unknown4k))];
    expect(autoStep(withIt, withIt.last, speed: 2e6, minutes: 100, struggling: false), isNull);
  });

  test('a season keeps the quality chosen for its first episode', () {
    final chosen = Stream({
      'url': 'https://x/e1',
      'name': '1080p WEB-DL',
      'description': '💾 1.2 GB 🇮🇳 Hindi',
      'addon': 'A',
      'behaviorHints': {'bingeGroup': 'a|1080p|web'},
    });
    final release = Stream({
      'url': 'https://x/e2-release',
      'name': '1080p WEB-DL',
      'description': '💾 1.4 GB',
      'addon': 'B',
      'behaviorHints': {'bingeGroup': 'a|1080p|web'},
    });
    final sameAddon = Stream({
      'url': 'https://x/e2-a',
      'name': '1080p WEB',
      'description': '💾 1.1 GB 🇮🇳 Hindi',
      'addon': 'A',
    });
    final other = stream('1080p BluRay', '💾 1.3 GB', 'C');
    final sharper = stream('2160p WEB-DL', '💾 4 GB', 'A');
    final softer = stream('720p WEB-DL', '💾 600 MB', 'A');
    expect(sameQuality(chosen, [other, softer, sameAddon, sharper, release]), [
      release,
      sameAddon,
      other,
    ]);
    // No copy in that quality: none, rather than another quality.
    expect(sameQuality(chosen, [sharper, softer]), isEmpty);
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
    const hin = Viewing(languages: ['hin', 'eng']);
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

  test('on a phone, Auto and best for you go no sharper than the screen', () {
    final uhd = stream('2160p Remux', '💾 40 GB');
    final hd = stream('1080p WEB-DL', '💾 4 GB');
    final copies = [
      for (final s in [uhd, hd]) (s, StreamInfo.of(s)),
    ];
    // Room for either: a computer takes the 4K copy, a 1080p phone the 1080p one.
    expect(bestFor(copies, 50e6, 100), uhd);
    expect(bestFor(copies, 50e6, 100, most: 1080), hd);
    // Only copies sharper than the screen: still one of them, rather than nothing.
    expect(bestFor([copies.first], 50e6, 100, most: 1080), uhd);
    expect(
      autoStep(copies, copies.last, speed: 50e6, minutes: 100, struggling: false, most: 1080),
      isNull,
    );
    // A cleaner source beats the screen's match on a computer, not on a phone.
    const pc = Viewing(screen: 1080);
    final phone = Viewing(screen: 1080, decodes: (_) => true);
    expect(sortStreams([hd, uhd], viewing: pc).first, uhd);
    expect(sortStreams([uhd, hd], viewing: phone).first, hd);
  });

  test('a stuck film moves to another host when the line has room, else to a lighter copy', () {
    (Stream, StreamInfo) copy(String name, String description) {
      final x = stream(name, description);
      return (x, StreamInfo.of(x));
    }

    // 100 minutes: 6 GB needs about 1 MB/s, 3 GB about 0.5 MB/s, 1 GB about 0.17 MB/s.
    final playing = copy('Film 1080p', '💾 6 GB');
    final other = copy('Film 1080p other', '💾 6 GB');
    final light = copy('Film 720p', '💾 3 GB');
    final small = copy('Film 480p', '💾 1 GB');
    final others = [other, light, small];
    // The line carries 10 MB/s: the host was slow, so the same picture from elsewhere.
    expect(rescueFrom(others, playing.$2, line: 10e6, arriving: 0.1e6, minutes: 100), other.$1);
    // The line itself manages 0.7 MB/s: the sharpest copy that carries.
    expect(rescueFrom(others, playing.$2, line: 0.7e6, arriving: 0.7e6, minutes: 100), light.$1);
    // Nothing known about the speed or the length: the lightest.
    expect(rescueFrom(others, playing.$2, line: 0, arriving: 0), small.$1);
    // Never sharper than what was stuck, unless nothing else is left.
    final sharp = copy('Film 2160p', '💾 20 GB');
    expect(rescueFrom([sharp, small], playing.$2, line: 50e6, arriving: 0, minutes: 100), small.$1);
    expect(rescueFrom([sharp], playing.$2, line: 50e6, arriving: 0, minutes: 100), sharp.$1);
    expect(rescueFrom(const [], playing.$2, line: 50e6, arriving: 0), isNull);
  });
}
