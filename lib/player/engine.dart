// libmpv, set up the way Watcher wants it. It plays what browsers can't: every sound format, MKV,
// any sound track, HLS and DASH alike, so a stream needs only one try.
import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../shell/portrait.dart';
import 'audio.dart';
import 'device_volume.dart';
import 'prefs.dart';
import 'volume_boost.dart';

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
  late final VideoController video = VideoController(
    player,
    configuration: direct
        ? const VideoControllerConfiguration(vo: 'mediacodec_embed', hwdec: 'mediacodec')
        : const VideoControllerConfiguration(),
  );
  // Chosen when the film opens, as the picture's drawing can't change mid-film.
  late final bool direct = Platform.isAndroid && prefs.get<bool>('directToScreen');
  late final NativePlayer native;
  final DeviceVolume device = DeviceVolume();

  // Set when the player closes. A late reply (a stream check, the device's volume) can still
  // ask something of it; once closed, every call does nothing.
  bool disposed = false;

  // The boost turned on by turning the volume up past full (volume_boost.dart). It belongs to
  // this film only, so it isn't saved: the next film starts at 100%.
  double autoBoost = 1;

  double get boost => playingBoost(prefs.number('boost'), autoBoost);

  Future<void> set(String name, String value) async {
    if (disposed) return;
    try {
      await native.setProperty(name, value);
    } on Exception {
      // A setting this stream or build doesn't have shouldn't stop the film.
    }
  }

  Future<String> read(String name) async {
    if (disposed) return '';
    try {
      return await native.getProperty(name);
    } on Exception {
      return '';
    }
  }

  Future<void> start() async {
    await set('volume-max', '${(boostTop * 100).round()}');
    await set('demuxer-max-back-bytes', '${64 * 1024 * 1024}');
    await set('cache', 'yes');
    // Reads ahead as far as the connection allows, up to the whole film, kept in a file on this
    // device rather than in memory: about 1 GB on a computer, 512 MB on a phone. Without the
    // file, the 128 MB in memory is only seconds of a sharp copy, and the player then pulls no
    // faster than the film plays.
    try {
      final folder = Directory('${(await getTemporaryDirectory()).path}/watcher-cache')
        ..createSync(recursive: true);
      await set('demuxer-cache-dir', folder.path);
      await set('cache-on-disk', 'yes');
      // A build that can't keep it in a file keeps it in memory, so then it stays small.
      final onDisk = await read('cache-on-disk') == 'yes';
      final mb = onDisk ? (Platform.isAndroid ? 512 : 1024) : (Platform.isAndroid ? 128 : 256);
      await set('demuxer-max-bytes', '${mb * 1024 * 1024}');
    } on FileSystemException {
      // No room for the file: the store in memory, as before.
    }
    await set('cache-secs', '7200');
    // After a pause to load, a few seconds come in before the film goes on, so one slow moment
    // is one short wait rather than many stops a second apart.
    await set('cache-pause-wait', '3');
    await set('network-timeout', '30');
    // A dropped connection is tried again, also mid-film and after network errors, before the
    // film is given up on.
    await set(
      'stream-lavf-o',
      'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=30',
    );
    await set('demuxer-lavf-o', 'seg_max_retry=5');
    if (Platform.isAndroid) {
      // The picture's own setup sets its choice of decoding when it's ready, so this waits for it
      // and comes after. On an emulator it chooses the processor ('no'), as an emulator's
      // graphics can't take the chip's frames; that choice stays.
      var ready = true;
      try {
        await video.platform.future.timeout(const Duration(seconds: 5));
      } on Object {
        // Not ready yet: mpv's own default says nothing, so this sets it anyway.
        ready = false;
      }
      if (direct) {
        // Only the chip's own decoder can draw straight onto the screen.
        await set('hwdec', 'mediacodec');
      } else if (!ready || await read('hwdec') != 'no') {
        // The phone's own decoder, handing frames straight to the screen's graphics; copying
        // them through memory only if that can't be done. Any codec the chip takes is tried.
        await set('hwdec', 'mediacodec,mediacodec-copy');
        await set('hwdec-codecs', 'all');
      }
      // mpv's lighter drawing (simple scaling, no HDR peak measuring), which a phone screen
      // shows no difference from and which leaves the graphics chip time for 4K.
      try {
        if (!disposed) await native.command(['apply-profile', 'fast']);
      } on Exception {
        // An older engine without it draws as before.
      }
      // A phone that falls behind skips frames to keep the picture with the sound, rather than
      // freezing it and then racing through the ones it missed.
      await set('framedrop', 'decoder+vo');
    } else {
      await set('hwdec', 'auto-safe');
    }
    // Development only: another way of decoding, to compare.
    final trying = shots.isEmpty ? null : Platform.environment['WATCHER_HWDEC'];
    if (trying != null) await set('hwdec', trying);
    final now = await device.start();
    if (now != null) prefs.set({'volume': now.level, 'muted': now.muted});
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
    // The subtitle language too, so a track in the file in it is chosen as the file opens. One
    // switched to after the film started makes the player read the film again from where it is.
    final sub = prefs.get<String>('subLang');
    await set('slang', prefs.get<bool>('subtitles') ? (_languages[sub] ?? sub) : '');
  }

  // Where the device's volume can be followed, it is the volume and the player plays at full
  // (times the boost); elsewhere the player's own volume does the job.
  Future<void> applyVolume() async {
    if (disposed) return;
    if (device.linked) {
      await player.setVolume(boost * 100);
      return;
    }
    final level = prefs.number('volume') * boost * 100;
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
    if (disposed) return;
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
    // The service passes only single-line values without commas, as mpv reads a list.
    await set('http-header-fields', headers.entries.map((e) => '${e.key}: ${e.value}').join(','));
    if (disposed) return;
    // The start goes with the film, not as a setting beforehand: opening a second stream closes
    // the first, and closing clears that setting, so a new copy started from the beginning.
    await player.open(Media(url, start: at == Duration.zero ? null : at));
    if (disposed) return;
    await player.setRate(prefs.number('speed'));
  }

  Future<void> stepFrame(int by) async {
    if (disposed) return;
    await player.pause();
    await native.command([by > 0 ? 'frame-step' : 'frame-back-step']);
  }

  Future<void> loop(Duration? a, Duration? b) async {
    await set('ab-loop-a', a == null ? 'no' : '${a.inMilliseconds / 1000}');
    await set('ab-loop-b', b == null ? 'no' : '${b.inMilliseconds / 1000}');
  }

  Future<void> dispose() {
    disposed = true;
    return player.dispose();
  }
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
