// On an Android phone or emulator: the video engine the APK carries loads and plays files made
// here. A sound file through the loudness filter the app listens with (ebur128), a raw picture
// drawn through mpv's GPU output, a small H.264 film decoded by Android's own decoder
// (MediaCodec, which needs the app's JavaVM handed to FFmpeg), then 6 s of a film over HTTPS
// (certificates checked against Android's own).
//   flutter test integration_test/engine_test.dart -d <device>
// checks the engine android/gradle.properties names (Watcher's own). For media_kit's (which has
// no ebur128, so that part fails), through flutter drive, which passes -P on to Gradle:
//   flutter drive --driver test_driver/integration_test.dart \
//     --target integration_test/engine_test.dart -d <device> -P watcherEngine=media_kit
// --dart-define=offline=true leaves out the HTTPS film.
//
// With --dart-define=samples=<address>, also every format the engine keeps: one small film in
// each video and audio codec, container and subtitle format (engine/android/samples.sh makes
// them; the engine build puts them in engine/out/android/samples), read over http as films are,
// each decoded by FFmpeg itself rather than MediaCodec. On the emulator the computer is
// 10.0.2.2, so, serving that folder first (with byte ranges, as films are):
//   python engine/android/serve-samples.py
//   flutter test integration_test/engine_test.dart -d emulator-5554 \
//     --dart-define=samples=http://10.0.2.2:8765
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

const _offline = bool.fromEnvironment('offline');
const _samples = String.fromEnvironment('samples');
const _film =
    'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/1080/Big_Buck_Bunny_1080_10s_5MB.mp4';

// Six seconds of a 440 Hz tone, 48 kHz stereo, 16-bit.
Uint8List _tone() {
  const rate = 48000, frames = rate * 6;
  final data = ByteData(44 + frames * 4);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + frames * 4, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 2, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 4, Endian.little);
  data.setUint16(32, 4, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, frames * 4, Endian.little);
  for (var i = 0; i < frames; i++) {
    final v = (12000 * math.sin(2 * math.pi * 440 * i / rate)).round();
    data.setInt16(44 + i * 4, v, Endian.little);
    data.setInt16(46 + i * 4, v, Endian.little);
  }
  return data.buffer.asUint8List();
}

// Three seconds of moving bars at 30 frames a second, 160 by 90, as uncompressed YUV (Y4M).
Uint8List _bars() {
  const w = 160, h = 90;
  final out = BytesBuilder(copy: false)
    ..add(ascii.encode('YUV4MPEG2 W$w H$h F30:1 Ip A1:1 C420jpeg\n'));
  final chroma = Uint8List(w * h ~/ 2)..fillRange(0, w * h ~/ 2, 128);
  for (var n = 0; n < 90; n++) {
    out.add(ascii.encode('FRAME\n'));
    final luma = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        luma[y * w + x] = (x * 2 + n * 4) & 255;
      }
    }
    out
      ..add(luma)
      ..add(chroma);
  }
  return out.takeBytes();
}

// A 3 s H.264 (baseline) and AAC film, 128 by 72, made with FFmpeg's libx264: a box moving on
// blue.
final _clip = base64.decode(
  [
    'AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAo0bW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAA',
    'C7gAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAA',
    'AAAAAAAAAAAAAAAAAAAAAwAABRl0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAC7gAAAAAAAAAAAAA',
    'AAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAIAAAABIAAAAAAAkZWR0cwAAABxlbHN0',
    'AAAAAAAAAAEAAAu4AAAAAAABAAAAAASRbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAwAAAAkABVxAAAAAAALWhk',
    'bHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAAEPG1pbmYAAAAUdm1oZAAAAAEAAAAAAAAA',
    'AAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAA/xzdGJsAAAAvHN0c2QAAAAAAAAAAQAAAKxh',
    'dmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAIAASABIAAAASAAAAAAAAAABFUxhdmM2MC4zMS4xMDIgbGlieDI2',
    'NAAAAAAAAAAAAAAAGP//AAAAMmF2Y0MBQsAL/+EAGWdCwAumEQgv5cBEAAADAAQAAAMAwDxQqEYBAAZoyEIESyAA',
    'AAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAAAOpQAADqUAAAAYc3R0cwAAAAAAAAABAAAASAAAAgAAAAAUc3Rz',
    'cwAAAAAAAAABAAAAAQAAAMRzdHNjAAAAAAAAAA8AAAABAAAAAQAAAAEAAAAKAAAAAgAAAAEAAAALAAAAAQAAAAEA',
    'AAATAAAAAgAAAAEAAAAUAAAAAQAAAAEAAAAcAAAAAgAAAAEAAAAdAAAAAQAAAAEAAAAkAAAAAgAAAAEAAAAlAAAA',
    'AQAAAAEAAAAtAAAAAgAAAAEAAAAuAAAAAQAAAAEAAAA2AAAAAgAAAAEAAAA3AAAAAQAAAAEAAAA/AAAAAgAAAAEA',
    'AABAAAAAAQAAAAEAAAE0c3RzegAAAAAAAAAAAAAASAAAAqoAAAAKAAAACwAAAAsAAAALAAAACwAAAAsAAAALAAAA',
    'CwAAAAsAAAALAAAACwAAAAsAAAALAAAACwAAAAsAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoA',
    'AAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAA',
    'CgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoA',
    'AAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAAAoAAAAKAAAACgAAARRzdGNvAAAA',
    'AAAAAEEAAArfAAAN+wAADksAAA6dAAAO8gAAD0QAAA+cAAAP8AAAEEcAABCWAAAQ7QAAEUAAABGOAAAR2AAAEiYA',
    'ABJyAAASvAAAEwYAABNTAAATtgAAE/wAABRVAAAUnwAAFOsAABU3AAAVgAAAFckAABYTAAAWagAAFrYAABb/AAAX',
    'TQAAF5cAABfkAAAYOgAAGIIAABjZAAAZIwAAGXMAABm/AAAaDAAAGlsAABqoAAAa9gAAG0YAABugAAAb6wAAHFYA',
    'AByfAAAc/AAAHUcAAB2XAAAd4wAAHjIAAB6GAAAe6gAAHzgAAB+FAAAf1gAAICAAACBrAAAguQAAIRkAACFsAAAh',
    'xAAABEV0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAACAAAAAAAAC7gAAAAAAAAAAAAAAAEBAAAAAAEAAAAAAAAA',
    'AAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAAu4AAAE',
    'AAABAAAAAAO9bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAABWIgABBmZVxAAAAAAALWhkbHIAAAAAAAAAAHNvdW4A',
    'AAAAAAAAAAAAAABTb3VuZEhhbmRsZXIAAAADaG1pbmYAAAAQc21oZAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAA',
    'AAAAAAABAAAADHVybCAAAAABAAADLHN0YmwAAAB+c3RzZAAAAAAAAAABAAAAbm1wNGEAAAAAAAAAAQAAAAAAAAAA',
    'AAEAEAAAAABWIgAAAAAANmVzZHMAAAAAA4CAgCUAAgAEgICAF0AVAAAAAAAvygAAL8oFgICABROIVuUABoCAgAEC',
    'AAAAFGJ0cnQAAAAAAAAvygAAL8oAAAAgc3R0cwAAAAAAAAACAAAAQQAABAAAAAABAAACZgAAABxzdHNjAAAAAAAA',
    'AAEAAAABAAAAAQAAAAEAAAEcc3RzegAAAAAAAAAAAAAAQgAAAHsAAAByAAAARgAAAEcAAABKAAAARwAAAE0AAABJ',
    'AAAATAAAAEQAAABBAAAASAAAAEMAAAA/AAAAQwAAAEEAAABAAAAAQAAAAEMAAABPAAAAPAAAAE8AAABAAAAAQgAA',
    'AEIAAAA/AAAAPwAAAEAAAABDAAAAQgAAAD8AAABEAAAAQAAAAEMAAABMAAAAPgAAAEMAAABAAAAARgAAAEIAAABD',
    'AAAARQAAAEMAAABEAAAARgAAAEYAAABBAAAAYQAAAD8AAABTAAAAQQAAAEYAAABCAAAARQAAAEAAAABaAAAARAAA',
    'AEMAAABHAAAAQAAAAEEAAABEAAAAVgAAAD8AAABOAAAARwAAARhzdGNvAAAAAAAAAEIAAApkAAANiQAADgUAAA5W',
    'AAAOqAAADv0AAA9PAAAPpwAAD/sAABBSAAAQrAAAEPgAABFLAAARmQAAEeMAABIxAAASfAAAEsYAABMQAAATZwAA',
    'E8AAABQGAAAUXwAAFKkAABT1AAAVQQAAFYoAABXTAAAWJwAAFnQAABbAAAAXCQAAF1cAABehAAAX7gAAGEQAABiW',
    'AAAY4wAAGS0AABl9AAAZyQAAGhYAABplAAAasgAAGwAAABtaAAAbqgAAG/UAABxgAAAcqQAAHQYAAB1RAAAdoQAA',
    'He0AAB5GAAAekAAAHvQAAB9CAAAfjwAAH+AAACAqAAAgdQAAIMMAACEtAAAhdgAAIc4AAAAac2dwZAEAAAByb2xs',
    'AAAAAgAAAAH//wAAABxzYmdwAAAAAHJvbGwAAAABAAAAQgAAAAEAAABidWR0YQAAAFptZXRhAAAAAAAAACFoZGxy',
    'AAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAC1pbHN0AAAAJal0b28AAAAdZGF0YQAAAAEAAAAATGF2ZjYwLjE2',
    'LjEwMAAAAAhmcmVlAAAXuW1kYXTeAgBMYXZjNjAuMzEuMTAyAAJYn1QR6Ve++dVv3/fnzLrcki4hIMVicVlOKxPH',
    'uq4rEqmJQr9Ix1ls3GePw3SdSttWFKFKMmiTRJok0ZNGStLAwMDAwMDGwYGBgZEillNmwYGRIpZZZZZZZZZZZZZZ',
    'ZZZZZZZZZZZZZeAAAAJxBgX//23cRem95tlIt5Ys2CDZI+7veDI2NCAtIGNvcmUgMTY0IHIzMTA4IDMxZTE5Zjkg',
    'LSBILjI2NC9NUEVHLTQgQVZDIGNvZGVjIC0gQ29weWxlZnQgMjAwMy0yMDIzIC0gaHR0cDovL3d3dy52aWRlb2xh',
    'bi5vcmcveDI2NC5odG1sIC0gb3B0aW9uczogY2FiYWM9MCByZWY9MTYgZGVibG9jaz0xOjA6MCBhbmFseXNlPTB4',
    'MToweDEzMSBtZT11bWggc3VibWU9MTAgcHN5PTEgcHN5X3JkPTEuMDA6MC4wMCBtaXhlZF9yZWY9MSBtZV9yYW5n',
    'ZT0yNCBjaHJvbWFfbWU9MSB0cmVsbGlzPTIgOHg4ZGN0PTAgY3FtPTAgZGVhZHpvbmU9MjEsMTEgZmFzdF9wc2tp',
    'cD0xIGNocm9tYV9xcF9vZmZzZXQ9LTIgdGhyZWFkcz0yIGxvb2thaGVhZF90aHJlYWRzPTEgc2xpY2VkX3RocmVh',
    'ZHM9MCBucj0wIGRlY2ltYXRlPTEgaW50ZXJsYWNlZD0wIGJsdXJheV9jb21wYXQ9MCBjb25zdHJhaW5lZF9pbnRy',
    'YT0wIGJmcmFtZXM9MCB3ZWlnaHRwPTAga2V5aW50PTcyIGtleWludF9taW49NyBzY2VuZWN1dD00MCBpbnRyYV9y',
    'ZWZyZXNoPTAgcmNfbG9va2FoZWFkPTYwIHJjPWNyZiBtYnRyZWU9MSBjcmY9MzAuMCBxY29tcD0wLjYwIHFwbWlu',
    'PTAgcXBtYXg9NjkgcXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAADFliIIGeIxQABDFjgACDRHA',
    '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',
    '7k/mGcn8w9yfzD3I/A==',
  ].join(),
);

// The files engine/android/samples.sh makes: name, then the video, sound and subtitle codec mpv
// should find in it (null: none). Each subtitle says "Hello" throughout.
const _formats = <(String, String?, String?, String?)>[
  ('h264-aac.mp4', 'h264', 'aac', null),
  ('hevc-eac3.mkv', 'hevc', 'eac3', null),
  ('hevc10-aac.mp4', 'hevc', 'aac', null),
  ('av1-opus.webm', 'av1', 'opus', null),
  ('vp9-vorbis.webm', 'vp9', 'vorbis', null),
  ('vp8-vorbis.webm', 'vp8', 'vorbis', null),
  ('theora-vorbis.ogv', 'theora', 'vorbis', null),
  ('mpeg2-mp2.ts', 'mpeg2video', 'mp2', null),
  ('mpeg2-ac3.vob', 'mpeg2video', 'ac3', null),
  ('mpeg1-mp2.mpg', 'mpeg1video', 'mp2', null),
  ('xvid-mp3.avi', 'mpeg4', 'mp3', null),
  ('divx3-mp3.avi', 'msmpeg4v3', 'mp3', null),
  ('wmv2-wmav2.wmv', 'wmv2', 'wmav2', null),
  ('wmv1-wmav1.asf', 'wmv1', 'wmav1', null),
  ('flv1-mp3.flv', 'flv1', 'mp3', null),
  ('h263-aac.3gp', 'h263', 'aac', null),
  ('mjpeg-pcm.avi', 'mjpeg', 'pcm_s16le', null),
  ('rv20-ac3.rm', 'rv20', 'ac3', null),
  ('h264-dts.mkv', 'h264', 'dts', null),
  ('h264-truehd.mkv', 'h264', 'truehd', null),
  ('h264-flac.mkv', 'h264', 'flac', null),
  ('h264-alac.mov', 'h264', 'alac', null),
  ('h264-pcm24.mov', 'h264', 'pcm_s24le', null),
  ('tone.mp3', null, 'mp3', null),
  ('tone.aac', null, 'aac', null),
  ('tone.m4a', null, 'aac', null),
  ('tone.ac3', null, 'ac3', null),
  ('tone.eac3', null, 'eac3', null),
  ('tone.dts', null, 'dts', null),
  ('tone.flac', null, 'flac', null),
  ('tone.opus', null, 'opus', null),
  ('tone.ogg', null, 'vorbis', null),
  ('tone.wma', null, 'wmav2', null),
  ('hls/index.m3u8', 'h264', 'aac', null),
  ('dash/index.mpd', 'h264', 'aac', null),
  ('srt.mkv', 'h264', 'aac', 'subrip'),
  ('ass.mkv', 'h264', 'aac', 'ass'),
  ('movtext.mp4', 'h264', 'aac', 'mov_text'),
  // mpv's name for WebVTT as Matroska and WebM carry it.
  ('webvtt.mkv', 'h264', 'aac', 'webvtt-webm'),
];

// Subtitle files of their own, put over the first film.
const _subtitleFiles = ['hello.srt', 'hello.vtt', 'hello.ass'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the engine plays sound, pictures and H.264, and measures loudness', (tester) async {
    MediaKit.ensureInitialized();
    final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
    final native = player.platform as NativePlayer;
    // The engine's own warnings and errors, for when a step fails.
    player.stream.log.listen((l) => debugPrint('watcher-check mpv ${l.prefix}: ${l.text.trim()}'));
    final video = VideoController(player);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Video(controller: video)),
      ),
    );
    final folder = await getTemporaryDirectory();
    Future<String> write(String name, List<int> bytes) async {
      final f = File('${folder.path}/$name');
      await f.writeAsBytes(bytes, flush: true);
      return f.path;
    }

    Future<String> read(String name) async {
      try {
        return await native.getProperty(name);
      } on Object {
        return '';
      }
    }

    // Plays [path] until it's past [past] seconds; returns what was seen on the way.
    Future<Map<String, String>> play(String path, {double past = 1.5, int seconds = 20}) async {
      await player.open(Media(path));
      final seen = <String, String>{};
      final until = DateTime.now().add(Duration(seconds: seconds));
      var at = 0.0;
      while (DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await tester.pump();
        at = double.tryParse(await read('time-pos')) ?? at;
        for (final name in const [
          'audio-codec-name',
          'video-codec',
          'hwdec-current',
          'current-vo',
          'video-params/w',
          'af-metadata/listen',
        ]) {
          final v = await read(name);
          if (v.isNotEmpty) seen[name] = v;
        }
        if (at > past) break;
      }
      seen['time-pos'] = '$at';
      debugPrint('watcher-check ${path.split('/').last}: $seen');
      return seen;
    }

    debugPrint(
      'watcher-check engine: ${await read('mpv-version')}, FFmpeg ${await read('ffmpeg-version')}',
    );

    // Sound, through the loudness filter.
    await native.setProperty('af', '@listen:lavfi=[ebur128=metadata=1]');
    final filters = await read('af');
    debugPrint('watcher-check af: $filters');
    final tone = await play(await write('tone.wav', _tone()));
    expect(double.parse(tone['time-pos']!), greaterThan(1.5));
    expect(tone['audio-codec-name'], 'pcm_s16le');
    expect(filters, contains('listen'));
    expect(tone['af-metadata/listen'] ?? '', contains('lavfi.r128.M'));
    await native.setProperty('af', '');

    // A picture, drawn through mpv's GPU output on Android's surface.
    final bars = await play(await write('bars.y4m', _bars()));
    expect(double.parse(bars['time-pos']!), greaterThan(1.5));
    expect(bars['video-params/w'], '160');

    // H.264 through MediaCodec, copied back so it works on any screen.
    await native.setProperty('hwdec', 'mediacodec-copy');
    final clip = await play(await write('clip.mp4', _clip));
    expect(double.parse(clip['time-pos']!), greaterThan(1.5));
    expect(clip['audio-codec-name'], 'aac');
    expect(clip['hwdec-current'], 'mediacodec-copy');

    if (!_offline) {
      await native.setProperty('hwdec', 'no');
      final film = await play(_film, past: 6, seconds: 90);
      expect(double.parse(film['time-pos']!), greaterThan(6));
    }
    await player.dispose();
  });

  testWidgets('the engine plays every format a film comes in', skip: _samples.isEmpty, (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final player = Player(configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn));
    final native = player.platform as NativePlayer;
    player.stream.log.listen((l) => debugPrint('watcher-check mpv ${l.prefix}: ${l.text.trim()}'));
    final video = VideoController(player);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Video(controller: video)),
      ),
    );
    Future<String> read(String name) async {
      try {
        return await native.getProperty(name);
      } on Object {
        return '';
      }
    }

    // FFmpeg's own decoders, the ones the engine's list keeps.
    await native.setProperty('hwdec', 'no');
    final base = _samples.endsWith('/') ? _samples : '$_samples/';
    final failed = <String>[];

    // Plays [name] until it's a second in and everything expected has been seen. A subtitle track
    // in the file ([sub]) is chosen before it opens (its one line comes first), and again once it
    // plays if it wasn't taken (the file is read again from there); a subtitle file of its own
    // ([subFile]) once it plays.
    Future<void> play(String name, String? v, String? a, {String? sub, String? subFile}) async {
      await native.setProperty('options/sid', sub != null ? '1' : 'no');
      await player.open(Media('$base$name'));
      final seen = <String, String>{};
      final until = DateTime.now().add(const Duration(seconds: 20));
      var at = 0.0, subOn = false;
      bool done() =>
          at > 1 &&
          (v == null || (seen['video-params/w'] ?? '').isNotEmpty) &&
          (a == null || (seen['audio-params/format'] ?? '').isNotEmpty) &&
          (sub == null && subFile == null || seen['sub-text'] == 'Hello');
      while (DateTime.now().isBefore(until) && !done()) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
        at = double.tryParse(await read('time-pos')) ?? at;
        if (!subOn && at > 0) {
          subOn = true;
          if (subFile != null) await native.command(['sub-add', '$base$subFile', 'select']);
          if (sub != null && (await read('current-tracks/sub/codec')).isEmpty) {
            await native.setProperty('sid', '1');
          }
        }
        for (final p in const [
          'current-tracks/video/codec',
          'current-tracks/audio/codec',
          'current-tracks/sub/codec',
          'video-params/w',
          'audio-params/format',
          'sub-text',
        ]) {
          final value = await read(p);
          if (value.isNotEmpty) seen[p] = value;
        }
      }
      seen['time-pos'] = '$at';
      final what = subFile ?? name;
      debugPrint('watcher-check $what: $seen');
      final videoCodec = seen['current-tracks/video/codec'];
      final soundCodec = seen['current-tracks/audio/codec'];
      final subCodec = seen['current-tracks/sub/codec'];
      final text = seen['sub-text'] ?? '';
      final wrong = [
        if (at <= 1) 'stopped at $at s',
        if (v != null && videoCodec != v) 'video $videoCodec',
        if (v != null && (seen['video-params/w'] ?? '').isEmpty) 'no picture decoded',
        if (a != null && soundCodec != a) 'sound $soundCodec',
        if (a != null && (seen['audio-params/format'] ?? '').isEmpty) 'no sound decoded',
        if (sub != null && subCodec != sub) 'subtitle $subCodec',
        if ((sub != null || subFile != null) && text != 'Hello') 'subtitle text "$text"',
      ];
      if (wrong.isNotEmpty) failed.add('$what: ${wrong.join(', ')}');
    }

    for (final (name, v, a, sub) in _formats) {
      await play(name, v, a, sub: sub);
    }
    for (final file in _subtitleFiles) {
      await play('h264-aac.mp4', 'h264', 'aac', subFile: file);
    }
    debugPrint('watcher-check formats: ${_formats.length + _subtitleFiles.length} played');
    for (final f in failed) {
      debugPrint('watcher-check failed $f');
    }
    expect(failed, isEmpty);
    await player.dispose();
  });
}
