// Planning what to save of an HLS or DASH stream: the picture this device plays, an encrypted
// start piece, and lists that don't follow their own rules. No host is asked: each list is given
// (but for how a host's refusals read, asked of one on this device).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/playlists.dart';

const _base = 'http://127.0.0.1:1';

// Answers each address from [lists], by its path.
Fetch _from(Map<String, String> lists) =>
    (url) async => (text: lists[Uri.parse(url).path] ?? (throw StateError(url)), url: url);

String _media(String name) =>
    '#EXTM3U\n#EXTINF:4,\n$name-0.ts\n#EXTINF:4,\n$name-1.ts\n#EXT-X-ENDLIST\n';

void main() {
  final lists = {
    '/master.m3u8':
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=20000000,RESOLUTION=3840x2160,CODECS="hvc1.2.4.L153.B0,mp4a.40.2"\n'
        'uhd.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"\n'
        'hd.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=854x480,CODECS="avc1.64001f,mp4a.40.2"\n'
        'sd.m3u8\n',
    '/uhd.m3u8': _media('uhd'),
    '/hd.m3u8': _media('hd'),
    '/sd.m3u8': _media('sd'),
  };

  test('the sharpest picture the device decodes is saved, not simply the sharpest', () async {
    // No decoder list (a computer): the sharpest.
    var plan = await planHls('$_base/master.m3u8', _from(lists));
    expect(plan.video.pieces.first.url, endsWith('/uhd-0.ts'));
    // A phone whose chips decode H.264 to 1080 and nothing in HEVC.
    final phone = {'H.264': (height: 1080, tenBitHeight: 0)};
    bool fits({String? codec, int? height, bool tenBit = false}) =>
        decodesSmoothly(phone, codec: codec, height: height, tenBit: tenBit);
    plan = await planHls('$_base/master.m3u8', _from(lists), fits: fits);
    expect(plan.video.pieces.first.url, endsWith('/hd-0.ts'));
    // None decodes: the lightest, which is likeliest to play.
    bool none({String? codec, int? height, bool tenBit = false}) => false;
    plan = await planHls('$_base/master.m3u8', _from(lists), fits: none);
    expect(plan.video.pieces.first.url, endsWith('/sd-0.ts'));
    // Which picture it is, the same however the host's addresses change.
    expect(plan.video.id, '1500000/854x480/avc1.64001f,mp4a.40.2');
  });

  test('DASH picks its picture the same way', () async {
    const mpd = '''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT8S"><Period>
 <AdaptationSet contentType="video" mimeType="video/mp4">
  <Representation id="uhd" bandwidth="900" height="2160" codecs="hvc1.2.4.L153"><BaseURL>uhd.mp4</BaseURL></Representation>
  <Representation id="hd" bandwidth="500" height="1080" codecs="avc1.640028"><BaseURL>hd.mp4</BaseURL></Representation>
 </AdaptationSet>
</Period></MPD>''';
    bool fits({String? codec, int? height, bool tenBit = false}) =>
        decodesSmoothly(const {}, codec: codec, height: height, tenBit: tenBit);
    final plan = await planDash('$_base/film.mpd', _from({'/film.mpd': mpd}), fits: fits);
    expect(plan.video.pieces.single.url, endsWith('/hd.mp4'));
    expect(plan.video.id, 'hd/500');
  });

  test('codecs are read from what a list says of them', () {
    expect(pictureCodec('avc1.640028,mp4a.40.2'), (codec: 'H.264', tenBit: false));
    expect(pictureCodec('avc1.6e0033'), (codec: 'H.264', tenBit: true));
    expect(pictureCodec('mp4a.40.2,hvc1.2.4.L150.B0'), (codec: 'HEVC', tenBit: true));
    expect(pictureCodec('hev1.1.6.L120.90'), (codec: 'HEVC', tenBit: false));
    expect(pictureCodec('av01.0.08M.10'), (codec: 'AV1', tenBit: true));
    expect(pictureCodec('vp09.00.40.08'), (codec: 'VP9', tenBit: false));
    expect(pictureCodec('mp4a.40.2'), (codec: null, tenBit: false));
    expect(pictureCodec(null), (codec: null, tenBit: false));
  });

  test('a start piece given after a key is decrypted with it', () async {
    final plan = await planHls(
      '$_base/list.m3u8',
      _from({
        '/list.m3u8':
            '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:3\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x0000000000000000000000000000002a\n'
            '#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\np0.m4s\n#EXT-X-ENDLIST\n',
      }),
    );
    final start = plan.video.start!;
    expect(start.key, '$_base/key.bin');
    expect(start.iv![15], 0x2a);
    // A start piece before any key stays as it is.
    final plain = await planHls(
      '$_base/plain.m3u8',
      _from({
        '/plain.m3u8':
            '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n#EXTINF:4,\np0.m4s\n#EXT-X-ENDLIST\n',
      }),
    );
    expect(plain.video.start!.key, isNull);
    expect(plain.video.pieces.single.key, '$_base/key.bin');
  });

  test('a list that breaks its own rules says it couldn’t be read', () async {
    final broken = {
      // A picture with no address after it.
      '/noaddress.m3u8': '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n',
      // A byte range that isn't a number.
      '/range.m3u8': '#EXTM3U\n#EXT-X-BYTERANGE:lots\n#EXTINF:4,\np0.ts\n#EXT-X-ENDLIST\n',
      // A start piece with no address.
      '/map.m3u8': '#EXTM3U\n#EXT-X-MAP:BYTERANGE="10@0"\n#EXTINF:4,\np0.ts\n#EXT-X-ENDLIST\n',
    };
    for (final path in broken.keys) {
      await expectLater(
        planHls('$_base$path', _from(broken)),
        throwsA(
          isA<PlaylistError>().having((e) => e.message, 'message', contains('couldn’t be read')),
        ),
        reason: path,
      );
    }
    const mpd = '''<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT8S"><Period>
 <AdaptationSet contentType="video" mimeType="video/mp4">
  <Representation id="v" bandwidth="1"><SegmentTemplate media="v-\$Time\$.m4s"><SegmentTimeline><S t="0"/></SegmentTimeline></SegmentTemplate></Representation>
 </AdaptationSet>
</Period></MPD>''';
    await expectLater(
      planDash('$_base/film.mpd', _from({'/film.mpd': mpd})),
      throwsA(isA<PlaylistError>()),
    );
  });

  test('a start piece said again changes nothing; another one part way is refused', () async {
    const piece = '#EXTINF:4,\np0.m4s\n';
    final same = await planHls(
      '$_base/same.m3u8',
      _from({
        '/same.m3u8':
            '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n$piece'
            '#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI="init.mp4"\n$piece#EXT-X-ENDLIST\n',
      }),
    );
    expect(same.video.start!.url, '$_base/init.mp4');
    expect(same.video.pieces, hasLength(2));
    for (final list in [
      '#EXTM3U\n#EXT-X-MAP:URI="a.mp4"\n$piece#EXT-X-MAP:URI="b.mp4"\n$piece#EXT-X-ENDLIST\n',
      '#EXTM3U\n$piece#EXT-X-MAP:URI="a.mp4"\n$piece#EXT-X-ENDLIST\n',
    ]) {
      await expectLater(
        planHls('$_base/two.m3u8', _from({'/two.m3u8': list})),
        throwsA(
          isA<PlaylistError>().having((e) => e.message, 'message', contains('changes format')),
        ),
      );
    }
  });

  test('DASH pieces and starts given as byte ranges of one file are asked for as such', () async {
    final plan = await planDash(
      '$_base/list.mpd',
      _from({
        '/list.mpd':
            '<MPD type="static" mediaPresentationDuration="PT8S"><Period>'
            '<AdaptationSet contentType="video"><Representation id="v" bandwidth="1">'
            '<BaseURL>film.mp4</BaseURL><SegmentList>'
            '<Initialization range="0-99"/>'
            '<SegmentURL mediaRange="100-199"/><SegmentURL mediaRange="200-299"/>'
            '</SegmentList></Representation></AdaptationSet></Period></MPD>',
      }),
    );
    final video = plan.video;
    expect([video.start!.url, video.start!.from, video.start!.to], ['$_base/film.mp4', 0, 99]);
    expect(
      [for (final p in video.pieces) (p.url, p.from, p.to)],
      [('$_base/film.mp4', 100, 199), ('$_base/film.mp4', 200, 299)],
    );
  });

  test('DASH in several periods is saved whole, or refused, never cut short', () async {
    String period(String attributes, {String init = 'init.mp4', String media = 'v'}) =>
        '<Period $attributes><AdaptationSet contentType="video" mimeType="video/mp4">'
        '<SegmentTemplate timescale="1" duration="4" initialization="$init" '
        'media="$media-\$Number\$.m4s"/><Representation id="v" bandwidth="1"/>'
        '</AdaptationSet></Period>';
    // The second period's length is until the stream ends; an empty marker period adds nothing.
    final joined = await planDash(
      '$_base/two.mpd',
      _from({
        '/two.mpd':
            '<MPD type="static" mediaPresentationDuration="PT20S">'
            '${period('id="1" duration="PT8S"')}<Period id="marker"/>'
            '${period('id="2" start="PT8S"', media: 'w')}</MPD>',
      }),
    );
    expect(
      [for (final p in joined.video.pieces) Uri.parse(p.url).pathSegments.last],
      ['v-1.m4s', 'v-2.m4s', 'w-1.m4s', 'w-2.m4s', 'w-3.m4s'],
    );
    expect(joined.video.start!.url, '$_base/init.mp4');
    // Periods of another encoding (an advert with its own start piece) can't be joined.
    await expectLater(
      planDash(
        '$_base/ad.mpd',
        _from({
          '/ad.mpd':
              '<MPD type="static" mediaPresentationDuration="PT16S">'
              '${period('duration="PT8S"')}${period('duration="PT8S"', init: 'ad.mp4')}</MPD>',
        }),
      ),
      throwsA(isA<PlaylistError>().having((e) => e.message, 'message', contains('parts'))),
    );
  });

  test('lengths with years and months read as they say', () {
    expect(isoSeconds('P0Y0M0DT1H2M3.5S'), 3723.5);
    expect(isoSeconds('PT1H30M'), 5400);
    expect(isoSeconds('P1DT1S'), 86401);
    expect(isoSeconds('P1M'), 30 * 86400, reason: 'months before the T');
    expect(isoSeconds(null), 0);
    expect(isoSeconds('soon'), 0);
  });

  test('a list refused is a refusal; busy or failing for now is tried again', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      final status = int.parse(request.uri.pathSegments.last);
      request.response.statusCode = status;
      if (status == 429) request.response.headers.set('retry-after', '7');
      request.response.close();
    });
    final at = 'http://127.0.0.1:${server.port}';
    for (final status in [401, 403, 404, 410]) {
      await expectLater(fetchText('$at/$status', const {}), throwsA(isA<PlaylistError>()));
    }
    for (final status in [429, 500, 502, 503]) {
      await expectLater(
        fetchText('$at/$status', const {}),
        throwsA(isA<PlaylistUnavailable>().having((e) => e.status, 'status', status)),
      );
    }
    await expectLater(
      fetchText('$at/429', const {}),
      throwsA(isA<PlaylistUnavailable>().having((e) => e.retryAfter, 'retryAfter', '7')),
    );
  });
}
