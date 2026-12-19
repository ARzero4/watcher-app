// libmpv, set up the way Watcher wants it. It plays what browsers can't: every sound format, MKV,
// any sound track, HLS and DASH alike, so a stream needs only one try.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../design/tokens.dart' show onComputer, onTv;
import '../shell/portrait.dart';
import 'audio.dart';
import 'decoders.dart';
import 'device_volume.dart';
import 'net_speed.dart' show network;
import 'prefs.dart';
import 'volume_boost.dart';

const _languages = {
  'hin': 'hin,hi',
  'eng': 'eng,en',
  'tam': 'tam,ta',
  'tel': 'tel,te',
  'mal': 'mal,ml',
  'kan': 'kan,kn',
  'ben': 'ben,bn',
  'mar': 'mar,mr',
  'guj': 'guj,gu',
  'pan': 'pan,pa',
  'urd': 'urd,ur',
  'ori': 'ori,ory,or',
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
  // The chip's decoder draws straight onto a phone's screen: chosen by itself, once the usual
  // drawing dropped many frames or failed on this phone (decoders.dart's drawDirect). Chosen as
  // the player opens, as the picture's drawing can't change mid-film.
  late final bool direct = Platform.isAndroid && !onTv && Decoders.drawDirect(prefs);
  late final NativePlayer native;
  final DeviceVolume device = DeviceVolume();

  // Set when the player closes. A late reply (a stream check, the device's volume) can still
  // ask something of it; once closed, every call does nothing.
  bool disposed = false;

  // The player's own volume, 0 to 2 (volume_boost.dart).
  double get volume => prefs.number('appVolume').clamp(0.0, boostTop);

  // Each catches anything: media_kit throws an AssertionError (not an Exception) at a player
  // closed while the call waited its turn.
  Future<void> set(String name, String value) async {
    if (disposed) return;
    try {
      await native.setProperty(name, value);
    } on Object {
      // A setting this stream or build doesn't have shouldn't stop the film.
    }
  }

  Future<String> read(String name) async {
    if (disposed) return '';
    try {
      return await native.getProperty(name);
    } on Object {
      return '';
    }
  }

  // One of mpv's commands; whether it was taken.
  Future<bool> command(List<String> args) async {
    if (disposed) return false;
    try {
      await native.command(args);
      return true;
    } on Object {
      return false;
    }
  }

  // A device with little memory (a 1 GB TV box): the player's store stays small there.
  static bool? _lowMemory;
  static Future<bool> lowMemory() async {
    if (_lowMemory != null) return _lowMemory!;
    if (!Platform.isAndroid) return _lowMemory = false;
    try {
      final info = await File('/proc/meminfo').readAsString();
      final kb = int.tryParse(RegExp(r'MemTotal:\s+(\d+)').firstMatch(info)?[1] ?? '') ?? 0;
      return _lowMemory = kb > 0 && kb < 1536 * 1024;
    } on Object {
      return _lowMemory = false;
    }
  }

  // The store's size ahead of the film and behind it, in megabytes, as mpv-android and
  // Android's own TV guidance suggest: generous on a computer, less on a phone, little on a TV,
  // and very little on a box with 1 GB. Under Android's Data Saver, only a little ahead: what's
  // fetched and never watched is data paid for.
  //
  // [rate]: the copy's bytes a second, where its size and length are known. A copy whose 30 s
  // ([aheadSeconds]) don't fit in that store gets a larger one, up to [storeMost] for the device:
  // a 4K film on a phone otherwise held under ten seconds, and stopped at the first slow moment.
  // The store is never made smaller than the device's own for a copy of few bytes.
  static (int ahead, int behind) storeFor({
    required bool android,
    required bool tv,
    required bool low,
    bool dataSaver = false,
    double? rate,
  }) {
    var (ahead, behind) = low
        ? (24, 8)
        : tv
        ? (64, 16)
        : android
        ? (96, 24)
        : (512, 128);
    if (dataSaver) return (min(ahead, 32), min(behind, 8));
    if (rate != null && rate > 0) {
      final want = (rate * aheadSeconds / (1024 * 1024)).ceil();
      ahead = max(ahead, min(want, storeMost(android: android, tv: tv, low: low)));
    }
    return (ahead, behind);
  }

  // How far ahead of the picture the store aims to hold, in seconds of the copy.
  static const aheadSeconds = 30;

  // The most a copy's bitrate may raise the store ahead to, in megabytes: a box with little
  // memory keeps its own, a TV twice its own, a phone 192 MB. A computer's own is ample already.
  static int storeMost({required bool android, required bool tv, required bool low}) => low
      ? 24
      : tv
      ? 128
      : android
      ? 192
      : 512;

  // On a phone the store fills in bursts, letting the radio rest between them: once full, it's
  // filled again only when this many seconds are left in it. A third of what it holds, between 10
  // and 60 s, so a store holding a minute of a small copy isn't run down to its last ten seconds
  // first, and one holding ten seconds of a 4K copy fills all the time. A computer keeps its store
  // full (0). [held]: seconds the store holds of the copy, when its bitrate is known.
  static int refillAt({required bool android, double? held}) {
    if (!android) return 0;
    if (held == null || held <= 0) return 10;
    return (held / 3).round().clamp(10, 60);
  }

  // mpv's store on disk only grows (its file space is never reused), so it's used only for a
  // copy read directly whose whole file fits within the limit: about 1 GB on a computer, 512 MB
  // on a phone. A copy through the fast lane is already kept on disk by the lane, so the player
  // keeps its own store in memory, and every byte isn't written twice. Never under Data Saver,
  // where it would fetch the whole film ahead.
  static bool storeOnDisk({
    required bool lane,
    required bool live,
    required int? bytes,
    bool dataSaver = false,
  }) {
    if (lane || live || dataSaver || bytes == null || bytes <= 0) return false;
    return bytes <= (Platform.isAndroid ? 512 : 1024) * 1024 * 1024;
  }

  String? _cacheDir;
  // The decoding mpv was set to at the start; a phone's emulator keeps 'no'.
  bool _chipDecodes = false;
  // Whether a phone's chip was asked to decode (not an emulator's processor).
  bool get chipAsked => _chipDecodes || direct;
  // Our own Windows, Linux and Mac engines read the web through libcurl (engine/), and can speak
  // HTTP/3. Android's own engine (engine/android) has no libcurl: it reads it through FFmpeg's
  // own. (The Mac app always carries ours: tool/package-macos.sh refuses to package without it.)
  static final _curl = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  static final _http3 = _curl;

  Future<void> start() async {
    // mpv's volume is cubic, so past 100 it clips: the boost past 100% is in the filters instead.
    await set('volume-max', '100');
    await set('cache', 'yes');
    // A skip back or ahead within what's already here is played from the store, without asking
    // the host again.
    await set('demuxer-seekable-cache', 'yes');
    // Where the store goes for a copy read directly ([storeOnDisk]). Files left by a player that
    // didn't close (it crashed, or was stopped) are cleared first.
    try {
      final folder = Directory('${(await getTemporaryDirectory()).path}/watcher-cache')
        ..createSync(recursive: true);
      for (final f in folder.listSync()) {
        try {
          f.deleteSync(recursive: true);
        } on FileSystemException {
          // In use by another player still open.
        }
      }
      _cacheDir = folder.path;
      await set('demuxer-cache-dir', folder.path);
      await set('demuxer-cache-unlink-files', 'immediate');
    } on Object {
      // No room for the folder: the store stays in memory.
    }
    await _store(lane: true, live: false, bytes: null);
    await set('cache-secs', '7200');
    // Another network (Wi-Fi to mobile data, Data Saver turned on): the store is sized again for
    // the film playing, mid-film too. Not for a player closed while this started: its dispose
    // has run already, and a listener added after it kept the engine alive for good.
    if (disposed) return;
    network.addListener(_networkMoved);
    // The film starts on its first frames; after a pause to load, a few seconds come in before it
    // goes on, so one slow moment is one short wait rather than many stops a second apart.
    await set('cache-pause-initial', 'no');
    await set('cache-pause-wait', onTv ? '4' : '3');
    // Debrid hosts and cold servers can take a while for a first byte; 5 s (media_kit's) gives
    // up on them, 60 (mpv's) waits too long on a dead one.
    await set('network-timeout', _timeout);
    // A host that doesn't answer at all is given up on sooner (curl's own wait is 30 s, past
    // the network timeout).
    if (_curl) await set('curl-connect-timeout', '10');
    // A skip lands on the nearest keyframe; only a jump to a time is exact.
    await set('hr-seek', 'default');
    // Where FFmpeg reads the web (not through curl): a dropped connection is tried again, also
    // mid-film, after network errors and after a host's passing trouble (429, 5xx), before the
    // film is given up on. Never after a 403 or 404: an expired link is asked for again instead
    // (watch_page.dart). Added to media_kit's own options rather than over them.
    if (!_curl) {
      for (final o in const [
        'reconnect=1',
        'reconnect_streamed=1',
        'reconnect_on_network_error=1',
        'reconnect_on_http_error=429,500,502,503,504',
        'reconnect_delay_max=10',
      ]) {
        await _append('stream-lavf-o', o);
      }
    }
    // HLS: a failed segment is tried again rather than skipped, and a live one starts near its
    // live edge.
    await _append('demuxer-lavf-o', 'seg_max_retry=5');
    await _append('demuxer-lavf-o', 'live_start_index=-3');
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
        // them through memory only if that can't be done (and for ten-bit copies, see [open]).
        // The codecs named, so the chip isn't asked about ones it never takes; AV1 only where
        // the chip says it decodes it.
        _chipDecodes = true;
        await set('hwdec', 'mediacodec,mediacodec-copy');
        final av1 = Decoders.here?.hardware.containsKey('AV1') ?? true;
        await set('hwdec-codecs', 'h264,hevc,mpeg4,mpeg2video,vp8,vp9${av1 ? ',av1' : ''}');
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
      await set('hwdec-codecs', 'h264,hevc,vp8,vp9,av1,vc1,mpeg2video');
    }
    // Development only: another way of decoding, to compare.
    final trying = shots.isEmpty ? null : Platform.environment['WATCHER_HWDEC'];
    if (trying != null) await set('hwdec', trying);
    // The device's volume, followed so a step past the player's own ends can move it
    // (volume_boost.dart). It's no longer the player's volume, and its mute stays its own.
    await device.start();
    await applySound();
    await _applyLanguages();
    await applyPicture();
  }

  Future<void> applySound() async {
    _followLayout();
    for (final e in audioOptions(prefs.surround).entries) {
      await set(e.key, e.value);
    }
    await _setFilters();
    // A lag of the speakers or headphones, made up for.
    await set('audio-delay', '${prefs.number('audioDelay')}');
    await applyVolume();
  }

  // The languages tracks are chosen by as a copy opens ([open]); only then, as setting them while
  // a film plays could make mpv choose its tracks again (a sound setting changed mid-film would
  // switch the sound track or put back a subtitle).
  Future<void> _applyLanguages() async {
    // Each sound language in order, each in the ways files write it ("hin,hi,eng,en").
    await set('alang', [for (final l in prefs.trackLanguages) _languages[l] ?? l].join(','));
    // The subtitle language too, so a track in the file in it is chosen as the file opens. One
    // switched to after the film started makes the player read the film again from where it is.
    // Chosen even with subtitles off: only what's drawn follows the switch (watch_page.dart), so
    // C then shows the line being spoken at once rather than reading the film again.
    final sub = prefs.get<String>('subLang');
    final language = sub.isEmpty ? 'eng' : sub;
    await set('slang', _languages[language] ?? language);
  }

  // The player's own volume, 0 to 200% of the film's loudness, whatever the device's is: up to
  // 100% through mpv's volume (volume_boost.dart's mpvVolumeFor), past it by a boost at the end
  // of the sound's filters. Muted, the player plays nothing: its mute is its own, never the
  // device's; the boost is left as it was then, so unmuting changes no filters.
  Future<void> applyVolume() async {
    if (disposed) return;
    final muted = prefs.get<bool>('muted');
    if (!muted && boostDb(volume) != _boostDb) await _setBoost();
    if (disposed) return;
    await player.setVolume(muted ? 0 : mpvVolumeFor(min(volume, 1.0) * fade * duck));
  }

  // The boost in the filters now, in dB, and whether its filter is in them (once there, it stays
  // for this engine, at 0 dB under 100%, so a step changes only its gain).
  double _boostDb = 0;
  bool _boostIn = false;

  // The boost moved to the volume now: its gain changed in place where its filter is in the
  // chain already (one command, no rebuilding the sound's filters, which can click and stall the
  // sound on a phone at every 5% step); otherwise the filters are set again with it.
  Future<void> _setBoost() async {
    final db = boostDb(volume);
    if (_boostIn && await command(['af-command', 'boost', 'volume', '${db}dB', 'volume'])) {
      _boostDb = db;
      return;
    }
    await _setFilters();
  }

  // A share of the volume, from 1 down to 0, as the sleep timer fades the sound out before it
  // pauses (watch_page.dart); back to 1 once it has.
  double fade = 1;

  // A share of the volume while another app's short sound plays over the film, on an Android
  // that doesn't lower it by itself (SystemMedia.ducked).
  double duck = 1;

  // The scaler mpv had before the picture was enhanced, put back when it isn't; whether it has
  // been, and how it is now.
  String? _scaleBefore;
  bool _enhanced = false;
  String? _enhancedAs;

  // The picture enhanced or not, for a copy [height] pixels tall (prefs 'enhance', enhanceFor).
  // Asked again as each copy plays and as the setting changes. Shaders a copy doesn't need are
  // taken off, so a sharp copy after a low-resolution one isn't worked on for nothing.
  Future<void> applyEnhance({required int? height}) async {
    if (disposed) return;
    final on = prefs.get<bool>('enhance');
    // Never turned on in this player: mpv's own picture, left as it is.
    if (!on && !_enhanced) return;
    _enhanced = true;
    final want = enhanceFor(on: on, height: height, anime: prefs.anime, direct: direct);
    final key = '${want.deband} ${want.scale} ${want.shaders.join(',')}';
    if (key == _enhancedAs) return;
    _enhancedAs = key;
    await set('deband', want.deband ? 'yes' : 'no');
    _scaleBefore ??= await read('scale');
    final before = _scaleBefore;
    final scale = want.scale ?? before;
    if (scale != null && scale.isNotEmpty) await set('scale', scale);
    final paths = <String>[];
    for (final name in want.shaders) {
      final path = await _shaderFile(name);
      if (path == null) {
        paths.clear();
        break;
      }
      paths.add(path);
    }
    try {
      if (disposed) return;
      await native.command(['change-list', 'glsl-shaders', 'clr', '']);
      for (final path in paths) {
        if (disposed) return;
        await native.command(['change-list', 'glsl-shaders', 'append', path]);
      }
    } on Object {
      // An engine that can't take shaders (the phone's direct drawing) plays as it was.
    }
  }

  // A shader from the app's own files (assets/shaders/), written to this device the first time,
  // as mpv reads shaders from files. Null when it can't be.
  static final _shaders = <String, Future<String?>>{};

  static Future<String?> _shaderFile(String name) => _shaders[name] ??= () async {
    try {
      final data = await rootBundle.load('assets/shaders/$name');
      final folder = Directory('${(await getApplicationSupportDirectory()).path}/shaders');
      await folder.create(recursive: true);
      final file = File('${folder.path}/${name.split('/').last}');
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      return file.path;
    } on Object {
      _shaders.remove(name);
      return null;
    }
  }();

  Future<void> applyPicture() async {
    await set('brightness', '${level(prefs.number('brightness'))}');
  }

  // Whether a copy needing [need] bytes a second would keep pausing at [speed]: it needs more than
  // the speed carries with a little to spare (Fit.slow in stream_info.dart).
  static bool slowFor(double? need, double? speed) =>
      need != null && speed != null && speed > 0 && need > speed * 0.85;

  // On a connection slower than the copy needs, the film waits for 3 s of it to come in before it
  // starts (6 s cost a slow line a long start for fewer pauses later); on a fast one it starts on
  // the first frames. After each pause to load, 3 s come in before it goes on (4 on a TV, as in
  // [start]).
  Future<void> firstFill({required bool slow}) async {
    await set('cache-pause-initial', slow ? 'yes' : 'no');
    await set('cache-pause-wait', onTv ? '4' : '3');
  }

  String get _timeout => Platform.isAndroid ? '30' : '20';

  // How long the player waits on [url] before giving up. RTSP breaks with one set, and keeps
  // FFmpeg's own. A torrent's film from the helper on this device waits long: a piece that's
  // slow to come from its peers would otherwise end the film, and the player's own check
  // (watch_page.dart) handles a helper that's stuck.
  String timeoutFor(String url) {
    if (url.startsWith(RegExp('rtsps?://'))) return '0';
    if (fromTorrentHelper(url)) return '120';
    return _timeout;
  }

  // Adds one item to one of mpv's key=value lists, keeping what's there; an older engine without
  // the command gets it set on its own.
  Future<void> _append(String name, String item) async {
    if (disposed) return;
    try {
      await native.command(['change-list', name, 'append', item]);
    } on Object {
      if (!item.contains(',')) await set(name, item);
    }
  }

  // How the copy playing was opened, for sizing its store again ([_networkMoved]).
  ({bool lane, bool live, int? bytes, double? seconds})? _opened;
  bool _onDisk = false;

  void _networkMoved() {
    final o = _opened;
    if (disposed || o == null) return;
    unawaited(_store(lane: o.lane, live: o.live, bytes: o.bytes, seconds: o.seconds, again: true));
  }

  // One store, sized for this device, in memory or (for a copy read directly that fits) on disk.
  // [seconds]: the copy's length, when known, for its bitrate. [again]: mid-film, for another
  // network: only its size changes, never where it's kept.
  Future<void> _store({
    required bool lane,
    required bool live,
    required int? bytes,
    double? seconds,
    bool again = false,
  }) async {
    const mb = 1024 * 1024;
    final low = await lowMemory();
    final saver = network.value.dataSaver;
    final disk = again
        ? _onDisk
        : _cacheDir != null &&
              !low &&
              storeOnDisk(lane: lane, live: live, bytes: bytes, dataSaver: saver);
    if (!again) {
      _onDisk = disk;
      await set('cache-on-disk', disk ? 'yes' : 'no');
    }
    if (disk) {
      // The whole file fits: a quarter as much behind, so going back needs nothing either.
      final most = (Platform.isAndroid ? 512 : 1024) * mb;
      await set('demuxer-max-bytes', '$most');
      await set('demuxer-max-back-bytes', '${most ~/ 4}');
      await set('demuxer-hysteresis-secs', Platform.isAndroid ? '10' : '0');
      return;
    }
    final rate = !live && bytes != null && bytes > 0 && seconds != null && seconds > 60
        ? bytes / seconds
        : null;
    final (ahead, behind) = storeFor(
      android: Platform.isAndroid,
      tv: onTv,
      low: low,
      dataSaver: saver,
      rate: rate,
    );
    await set('demuxer-max-bytes', '${ahead * mb}');
    // A live stream keeps little behind it: it grows for as long as it plays.
    await set('demuxer-max-back-bytes', '${(live ? min(behind, 16) : behind) * mb}');
    await set(
      'demuxer-hysteresis-secs',
      '${refillAt(android: Platform.isAndroid, held: rate == null ? null : ahead * mb / rate)}',
    );
  }

  // Plays from `at`, as the next open is the one that reads it. [lane]: it comes through the
  // fast lane; [live]: a live stream; [bytes]: the file's size, when known; [tenBit]: a copy in
  // ten-bit colour (HDR), which a phone's chip passes on whole only when copying its frames.
  // [exact]: from exactly [at], for another copy taking over mid-film.
  // [quickLook]: a stream with no index of its tracks (HLS, DASH, MPEG-TS, AVI), whose tracks
  // are found by reading its first second rather than FFmpeg's usual five (and up to 1 MB rather
  // than 5): a few tenths of a second sooner, up to most of a second over a slow line. MP4 and MKV
  // list their tracks and never read ahead for them.
  //
  // Opens go one at a time: each is about fifteen settings before the film itself, and two at
  // once (a quick skip to another copy) mixed one copy's headers and sound file into the other's.
  // [still]: whether this open is still wanted, asked before each part; one no longer wanted
  // stops there, before the film is opened. [handing]: called as the film itself is opened, the
  // copy before closing then.
  Future<void> open(
    String url,
    Duration at, {
    Map<String, String> headers = const {},
    String? audio,
    bool lane = false,
    bool live = false,
    int? bytes,
    bool tenBit = false,
    bool quickLook = false,
    bool exact = false,
    double? seconds,
    bool Function()? still,
    void Function()? handing,
  }) {
    final next = _opening.then(
      (_) => _open(
        url,
        at,
        headers: headers,
        audio: audio,
        lane: lane,
        live: live,
        bytes: bytes,
        seconds: seconds,
        tenBit: tenBit,
        quickLook: quickLook,
        exact: exact,
        still: still ?? () => true,
        handing: handing,
      ),
    );
    _opening = next.catchError((Object _) {});
    return next;
  }

  Future<void> _opening = Future.value();

  Future<void> _open(
    String url,
    Duration at, {
    required Map<String, String> headers,
    required String? audio,
    required bool lane,
    required bool live,
    required int? bytes,
    required double? seconds,
    required bool tenBit,
    required bool quickLook,
    required bool exact,
    required bool Function() still,
    required void Function()? handing,
  }) async {
    if (disposed || !still()) return;
    await set('demuxer-lavf-analyzeduration', quickLook ? '1' : '0');
    // FFmpeg's own 5 MB when not looking quickly: 0 isn't a size this mpv takes ("must be >= 32"),
    // and its complaint, at every copy opened, read as the copy failing (watch_page.dart).
    await set('demuxer-lavf-probesize', quickLook ? '${1024 * 1024}' : '5000000');
    lookedQuickly = quickLook;
    await _applyLanguages();
    _opened = (lane: lane, live: live, bytes: bytes, seconds: seconds);
    await _store(lane: lane, live: live, bytes: bytes, seconds: seconds);
    await set('network-timeout', timeoutFor(url));
    // A copy played straight from a secure host tries HTTP/3 first, and HTTP/2 or 1.1 when the
    // host doesn't answer it. Anything through the fast lane (plain http on this device) stays as
    // it was. Asking for it on an engine without it would stop every web copy from opening.
    if (_http3) await set('curl-http-version', url.startsWith('https://') ? '3' : 'auto');
    if (_chipDecodes && !direct) {
      // The chip's plain decoder hands the screen eight bits a colour; copying its frames keeps
      // all ten, so a ten-bit copy tries that first.
      await set('hwdec', tenBit ? 'mediacodec-copy,mediacodec' : 'mediacodec,mediacodec-copy');
    }
    // A saved HLS or DASH stream can keep its sound in a file of its own. mpv reads an empty
    // value as one file named "", which fails ("Cannot open file ''", at every copy opened, read
    // as the copy failing), so with none the list is cleared instead, everywhere.
    if (audio == null) {
      try {
        await native.command(['change-list', 'audio-files', 'clr', '']);
      } on Exception {
        // Nothing to clear.
      }
    } else {
      await set('audio-files', audio);
    }
    // An add-on's request headers, each added on its own, so a value with a comma in it stays one
    // header. (Through the fast lane there are none here: the lane sends them.)
    await set('http-header-fields', '');
    for (final e in headers.entries) {
      if (disposed) return;
      try {
        await native.command([
          'change-list',
          'http-header-fields',
          'append',
          '${e.key}: ${e.value}',
        ]);
      } on Object {
        // An older engine: the ones without commas, as one list.
        await set(
          'http-header-fields',
          [
            for (final h in headers.entries)
              if (!h.value.contains(',')) '${h.key}: ${h.value}',
          ].join(','),
        );
        break;
      }
    }
    if (disposed || !still()) return;
    // A resume lands on the nearest picture that stands on its own (a keyframe), a few seconds
    // before the saved place, rather than reading and decoding from there up to the exact second:
    // up to several seconds sooner over the web. Exact seeks again once it plays ([resumed]).
    await set('hr-seek', at == Duration.zero || exact ? 'default' : 'no');
    if (disposed || !still()) return;
    // From here what the player says (its length, an error) is this copy's.
    handing?.call();
    // Closed while the settings above were made: media_kit's open on a closed player throws.
    if (disposed) return;
    // The start goes with the film, not as a setting beforehand: opening a second stream closes
    // the first, and closing clears that setting, so a new copy started from the beginning.
    // The add-on's headers go with the film too: media_kit clears mpv's own as the copy before
    // closes (its unload hook), and puts back only those given here, so a copy opened again in
    // the same engine (a phone or a TV switching, a link asked for afresh) kept none and was
    // refused.
    try {
      await player.open(
        Media(
          url,
          start: at == Duration.zero ? null : at,
          httpHeaders: headers.isEmpty ? null : headers,
        ),
      );
      if (disposed) return;
      await player.setRate(prefs.number('speed'));
    } on Object {
      // Closed while it opened: nothing is left to play it in.
      if (!disposed) rethrow;
    }
  }

  // The sound's filters: the loudness meter subtitles are synced by (subtitle_sync.dart), which
  // passes the sound through untouched, then the sound style (prefs.dart's soundFilters), so the
  // meter hears the film as made, and last the volume's boost past 100% with its limiter. No meter when the sound goes to a receiver untouched, as no
  // filter sees it then, nor in an engine whose FFmpeg lacks it.
  //
  // The meter only while [meter] says it's wanted (a subtitle that can be synced by ear is chosen
  // and not yet synced): otherwise it would measure every film for nothing.
  Future<void> _setFilters() async {
    _boostDb = boostDb(volume);
    final keepBoost = _boostIn || _boostDb > 0;
    final boost = keepBoost ? boostFilterAt(_boostDb) : null;
    final rest = [...soundFilters(prefs.soundStyle, centre: _twoSpeakers ? _layout : null), ?boost];
    if (meter && prefs.surround != Surround.receiver) {
      await set('af', ['@listen:lavfi=[ebur128=metadata=1]', ...rest].join(','));
      final now = await read('af');
      listening = now.contains('listen');
      if (listening) {
        _boostIn = keepBoost && now.contains('boost');
        return;
      }
    }
    listening = false;
    await set('af', rest.join(','));
    _boostIn = keepBoost && (await read('af')).contains('boost');
  }

  // The loudness meter is in the sound's filters.
  bool listening = false;

  // Whether the meter is wanted (watch_page.dart's wantMeter). Changing it sets the filters
  // again, once.
  bool meter = false;

  Future<void> setMeter(bool on) async {
    if (disposed || on == meter) return;
    meter = on;
    await _setFilters();
  }

  // Whether the meter could be in the filters at all here: not with the sound going to a
  // receiver untouched. (Whether this engine's FFmpeg has it is known only once it's tried.)
  bool get meterPossible => prefs.surround != Surround.receiver;

  // The film's sound layout as decoded ("5.1(side)", "stereo"), followed so Clearer voices can mix
  // a centre channel's dialogue forward (prefs.dart's centreMix); the filters are set again when
  // it changes, as a new copy or sound track opens.
  String? _layout;
  StreamSubscription<AudioParams>? _layoutWatch;

  void _followLayout() {
    _layoutWatch ??= player.stream.audioParams.listen((p) {
      final layout = p.channels;
      if (layout == null || layout == _layout) return;
      _layout = layout;
      if (!disposed && prefs.soundStyle == 'voices') unawaited(_setFilters());
    });
  }

  // The sound ends on two speakers (or headphones): chosen so, or a phone's. Speakers set to 5.1
  // or 7.1, a receiver, or a computer left to choose keep every channel.
  bool get _twoSpeakers =>
      prefs.surround == Surround.stereo ||
      (prefs.surround == Surround.automatic && PlayerPrefs.phoneSpeakers);

  // Said as JSON ({"lavfi.r128.M": "-23.4", ...}) or as key=value pairs, by engine version.
  static final _loudness = RegExp(r'lavfi\.r128\.M"?\s*[:=]\s*"?(-?[\d.]+|-inf)');

  // How loud the film is just now (LUFS, over the last 0.4 s), from the meter; null when it
  // isn't there or hasn't said.
  Future<double?> loudness() async {
    if (!listening) return null;
    final said = await read('af-metadata/listen');
    final m = _loudness.firstMatch(said);
    if (m == null) return null;
    return m[1] == '-inf' ? -70 : double.tryParse(m[1]!);
  }

  // The copy playing was opened with [open]'s quickLook.
  bool lookedQuickly = false;

  // The film is playing: a jump to a time is exact again.
  Future<void> resumed() => set('hr-seek', 'default');

  Future<void> dispose() {
    disposed = true;
    network.removeListener(_networkMoved);
    unawaited(_layoutWatch?.cancel());
    // The device's volume stops being followed now (on Linux a pactl left running).
    device.stop();
    return player.dispose();
  }
}

// The picture's enhancement, when it's turned on (prefs 'enhance'): banding in smooth skies and
// dark scenes smoothed (mpv's deband) for every copy, and a copy shorter than 1080p made larger
// with care: an anime by Anime4K's shaders (assets/shaders/anime4k, MIT licence, beside them),
// made for drawn lines and flat colour, and anything else by mpv's own sharper scaler. Nothing
// where the phone's chip draws straight onto the screen ([direct]), which takes no shaders.
const anime4k = [
  'anime4k/Anime4K_Clamp_Highlights.glsl',
  'anime4k/Anime4K_Restore_CNN_S.glsl',
  'anime4k/Anime4K_Upscale_CNN_x2_S.glsl',
];

({bool deband, String? scale, List<String> shaders}) enhanceFor({
  required bool on,
  required int? height,
  required bool anime,
  bool direct = false,
}) {
  if (!on || direct) return (deband: false, scale: null, shaders: const []);
  final low = height != null && height > 0 && height < 1080;
  if (!low) return (deband: true, scale: null, shaders: const []);
  return anime
      ? (deband: true, scale: null, shaders: anime4k)
      : (deband: true, scale: 'ewa_lanczossharp', shaders: const []);
}

// A film from the torrent helper on this device: http://127.0.0.1:<port>/film/<torrent>/<file>
// (torrents.dart).
bool fromTorrentHelper(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.isScheme('http')) return false;
  if (u.host != '127.0.0.1' && u.host != 'localhost') return false;
  final at = u.pathSegments;
  return at.length == 3 && at[0] == 'film';
}

class OutsidePlayer {
  const OutsidePlayer(this.name, this.program);

  final String name, program;

  // Only a web address, a file: address or a file's full path is handed over: anything else
  // (an add-on's address starting with "-") could be read by the player as an option.
  static bool takes(String url) {
    if (url.isEmpty || url.startsWith('-') || url.contains('\n') || url.contains('\r')) {
      return false;
    }
    final u = Uri.tryParse(url);
    if (u != null && (u.isScheme('http') || u.isScheme('https'))) return u.host.isNotEmpty;
    if (u != null && u.isScheme('file')) return true;
    return File(url).isAbsolute;
  }

  // Whether the player started.
  Future<bool> open(String url) async {
    if (!takes(url)) return false;
    try {
      await Process.start(program, [url], mode: ProcessStartMode.detached);
      return true;
    } on ProcessException {
      return false;
    }
  }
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
  if (!onComputer) return const [];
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
