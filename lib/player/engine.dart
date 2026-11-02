// libmpv, set up the way Watcher wants it. It plays what browsers can't: every sound format, MKV,
// any sound track, HLS and DASH alike, so a stream needs only one try.
import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'audio.dart';
import 'prefs.dart';

const _languages = {
  'hin': 'hin,hi',
  'eng': 'eng,en',
  'tam': 'tam,ta',
  'tel': 'tel,te',
  'spa': 'spa,es',
  'fra': 'fra,fre,fr',
  'deu': 'deu,ger,de',
  'jpn': 'jpn,ja',
  'kor': 'kor,ko',
};

class Engine {
  Engine(this.prefs) {
    native = player.platform as NativePlayer;
  }

  final PlayerPrefs prefs;
  // Subtitles are drawn by the app, so its style settings need no fonts in the engine.
  final Player player = Player(
    configuration: const PlayerConfiguration(title: 'Watcher', bufferSize: 128 * 1024 * 1024),
  );
  late final VideoController video = VideoController(player);
  late final NativePlayer native;

  Future<void> set(String name, String value) async {
    try {
      await native.setProperty(name, value);
    } on Exception {
      // A setting this stream or build doesn't have shouldn't stop the film.
    }
  }

  Future<String> read(String name) async {
    try {
      return await native.getProperty(name);
    } on Exception {
      return '';
    }
  }

  Future<void> start() async {
    await set('volume-max', '200');
    await set('demuxer-max-back-bytes', '${64 * 1024 * 1024}');
    await set('cache', 'yes');
    await set('network-timeout', '30');
    // A dropped connection is tried again, also mid-film and after network errors, before the
    // film is given up on.
    await set(
      'stream-lavf-o',
      'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=30',
    );
    await set('demuxer-lavf-o', 'seg_max_retry=5');
    await set('hwdec', 'auto-safe');
    await applySound();
    await applyPicture();
  }

  Future<void> applySound() async {
    for (final e in audioOptions(prefs.surround).entries) {
      await set(e.key, e.value);
    }
    await set('af', equaliser(prefs.eq));
    await applyVolume();
    final wanted = prefs.get<String>('audioLang');
    await set('alang', _languages[wanted] ?? wanted);
  }

  Future<void> applyVolume() async {
    final level = prefs.number('volume') * prefs.number('boost') * 100;
    await player.setVolume(prefs.get<bool>('muted') ? 0 : level);
  }

  Future<void> applyPicture() async {
    await set('brightness', '${level(prefs.number('brightness'))}');
    await set('contrast', '${level(prefs.number('contrast'))}');
    await set('saturation', '${level(prefs.number('saturate'))}');
    await set('gamma', '${level(prefs.number('gamma'))}');
  }

  // Plays from `at`, as the next open is the one that reads it.
  Future<void> open(
    String url,
    Duration at, {
    Map<String, String> headers = const {},
    String? audio,
  }) async {
    // A saved HLS or DASH stream can keep its sound in a file of its own. Android's libmpv reads
    // an empty value as one file named "", which fails, so there the list is cleared instead.
    if (audio == null && Platform.isAndroid) {
      try {
        await native.command(['change-list', 'audio-files', 'clr', '']);
      } on Exception {
        // Nothing to clear.
      }
    } else {
      await set('audio-files', audio ?? '');
    }
    await set('start', at == Duration.zero ? 'none' : '${at.inMilliseconds / 1000}');
    // The service passes only single-line values without commas, as mpv reads a list.
    await set('http-header-fields', headers.entries.map((e) => '${e.key}: ${e.value}').join(','));
    await player.open(Media(url));
    await player.setRate(prefs.number('speed'));
  }

  Future<void> stepFrame(int by) async {
    await player.pause();
    await native.command([by > 0 ? 'frame-step' : 'frame-back-step']);
  }

  Future<void> loop(Duration? a, Duration? b) async {
    await set('ab-loop-a', a == null ? 'no' : '${a.inMilliseconds / 1000}');
    await set('ab-loop-b', b == null ? 'no' : '${b.inMilliseconds / 1000}');
  }

  Future<void> dispose() => player.dispose();
}

class OutsidePlayer {
  const OutsidePlayer(this.name, this.program);

  final String name, program;

  Future<void> open(String url) => Process.start(program, [url], mode: ProcessStartMode.detached);
}

const _windows = [
  ('VLC', r'C:\Program Files\VideoLAN\VLC\vlc.exe'),
  ('VLC', r'C:\Program Files (x86)\VideoLAN\VLC\vlc.exe'),
  ('MPC-HC', r'C:\Program Files\MPC-HC\mpc-hc64.exe'),
  ('PotPlayer', r'C:\Program Files\DAUM\PotPlayer\PotPlayerMini64.exe'),
];
const _mac = [
  ('VLC', '/Applications/VLC.app/Contents/MacOS/VLC'),
  ('IINA', '/Applications/IINA.app/Contents/MacOS/iina-cli'),
];
const _linux = [
  ('VLC', '/usr/bin/vlc'),
  ('mpv', '/usr/bin/mpv'),
  ('Celluloid', '/usr/bin/celluloid'),
];

// The other players on this device that can take a stream's address.
List<OutsidePlayer> findOutsidePlayers() {
  // A phone's apps can't be started by path.
  if (Platform.isAndroid || Platform.isIOS) return const [];
  final known = Platform.isWindows
      ? _windows
      : Platform.isMacOS
      ? _mac
      : _linux;
  final seen = <String>{};
  return [
    for (final (name, path) in known)
      if (File(path).existsSync() && seen.add(name)) OutsidePlayer(name, path),
  ];
}
