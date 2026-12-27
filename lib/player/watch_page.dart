// The player, as src/pages/WatchStream.jsx. The address holds only the title, episode and
// choice, so opening it again asks the add-ons again.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'dart:convert';
import 'dart:ui' as ui show Image;
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../android/back.dart';
import '../android/background_sound.dart';
import '../android/host.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart';
import '../input/controller.dart';
import '../main.dart' show tvOverscan;
import '../shell/note.dart' show showNoteWith;
import '../shell/controls_page.dart';
import '../shell/portrait.dart';
import '../shell/router.dart';
import '../shell/window_bar.dart';
import '../title/title_page.dart' show NotFoundPage, formatClock;
import 'audio.dart';
import 'best_copies.dart'
    show GoodCopies, Weighing, fasterStart, lighterTorrents, slowStart;
import 'bottom_tools.dart';
import 'decoders.dart';
import 'engine.dart';
import 'fast_lane.dart' show FastLane;
import 'health.dart';
import 'hosts.dart' show Hosts;
import 'intro_finder.dart';
import 'intro_prints.dart';
import 'lane_worker.dart';
import 'menu_parts.dart' show MenuHead, offsetText;
import 'mini_player.dart';
import 'net_speed.dart' show aimFor, dataSaverOn, network, saverHeight;
import 'opened_file.dart';
import 'player_menu.dart';
import 'prefs.dart';
import 'probe.dart';
import 'seek_preview.dart';
import 'screen_hdr.dart';
import 'segments.dart';
import 'skip_store.dart' show airingOf;
import 'sound_sampler.dart';
import 'stream_info.dart';
import 'streams.dart' as s;
import 'streams_ahead.dart';
import 'subtitle_sync.dart';
import 'subtitles_apart.dart';
import 'room_sync.dart';
import 'together.dart';
import 'start_log.dart';
import 'still_frame.dart';
import 'system_media.dart';
import 'tester.dart';
import 'torrents.dart';
import 'volume_boost.dart';

const _stalled = Duration(
  seconds: 20,
); // the check found the host, so this is a slow start
// The same, with other copies still to try: 8 s to the first picture, as players that walk a list
// give a source (Umbrella waits 8 s for a link), rather than a long wait on one.
const _stalledWithOthers = Duration(seconds: 8);
// How long a copy's check is waited for before the film opens anyway. A clear no that comes
// later, before the film has started, still moves on to the next copy.
const _quickLook = Duration(milliseconds: 1500);
const _torrentStalled = Duration(seconds: 60); // peers take a while to find
// How long a torrent may take to open while a web copy that answered is still left to try.
const _torrentOpensIn = Duration(seconds: 15);
// A copy taking over mid-film: the old one keeps playing during this bounded startup wait. Past
// this, the film goes back to the one before (nextCopyAfter), and this one isn't tried again.
const _switchStalled = Duration(seconds: 8);
// Torrent switches and standby engines that must prove a rendered frame have a 12-second cap.
const _switchStalledSlow = Duration(seconds: 12);
// A torrent opening with another torrent after it to try (and being asked after meanwhile:
// peekTorrentsAhead): given this long, not the helper's 40 s for a description and more.
const _torrentOpensBeside = Duration(seconds: 20);
// After a failure, the next web copies asked at once (screenNext), and how long the copy next in
// line waits on its own read before opening anyway.
const _screenMost = 4;
const _zoomLeast = 0.5, _zoomMost = 3.0;

// The zoom a pinch comes to: the zoom it began at times how far the fingers spread, from half to
// three times, in whole percents, near 100% caught at 100%.
double pinchZoom(double from, double scale) {
  final z = (from * scale).clamp(_zoomLeast, _zoomMost);
  return (z - 1).abs() < 0.05 ? 1.0 : (z * 100).round() / 100;
}

// How long the copy opening has to show a picture before other hosts are asked (raceSlowHost).
const _slowHostAfter = Duration(seconds: 8);
const _screenWait = Duration(seconds: 3);

// What mpv writes as an error that says nothing of whether the film opens: a setting it didn't
// take, or an extra file (a sound or subtitle file beside the film) it couldn't open. Until
// 1.0.29 two of these, written at every copy opened, read as the copy failing, and nearly every
// web copy was left after 1.5 s (the start log: 17 in a row in one play).
bool harmlessError(String message) {
  final m = message.toLowerCase();
  return m.contains('option') ||
      m.contains('external file') ||
      m.contains("cannot open file ''") ||
      m.trim() == 'failed to open .';
}

// The controls go this long after the last move: longer on a TV, read from across the room.
const _hideAfter = Duration(seconds: 3);
const _hideAfterTv = Duration(milliseconds: 4500);
const _upNextSeconds = 10;
const _noticeFor = Duration(seconds: 5);
const _osdFor = Duration(milliseconds: 1200);
const _subtitleBacks = {
  'none': null,
  'soft': Color.fromRGBO(0, 0, 0, 0.55),
  'solid': Tone.screen,
};
const _subtitleTints = {
  'white': Color(0xFFFFFFFF),
  'yellow': Color(0xFFFFE14D),
};

// A hard black edge all round a subtitle's letters, as thick as a fifteenth of their size (at
// least 1.5 px): eight shadows, one each way.
List<Shadow> subtitleOutline(double fontSize) {
  final w = max(1.5, fontSize / 15);
  return [
    for (final (x, y) in const [
      (-1, -1),
      (0, -1),
      (1, -1),
      (-1, 0),
      (1, 0),
      (-1, 1),
      (0, 1),
      (1, 1),
    ])
      Shadow(offset: Offset(x * w, y * w), color: Tone.screen),
  ];
}

const _swipeSeconds = 90; // a swipe across the whole picture
const _dragStart = 16.0; // how far a finger moves before a drag counts

class WatchPage extends StatefulWidget {
  const WatchPage({
    super.key,
    required this.address,
    required this.router,
    this.mini = false,
  });

  // The player's own address (/watch/ with the title, episode and choice). In the mini player
  // the app's address is the page being looked at instead.
  final Uri address;
  final AppRouter router;
  // Shrunk into the mini player (mini_player.dart), over the pages.
  final bool mini;

  String get slug {
    final parts = address.path.split('/');
    return parts.length > 2 ? parts[2] : '';
  }

  @override
  State<WatchPage> createState() => WatchPageState();
}

// The copy to try after [failed] (an address in [order], at [at]) wouldn't play: mid-film, the
// copy that was playing ([played]) when it isn't the one that failed and hasn't failed itself;
// otherwise the next one down the list not found [broken]. Past the end when none is left.
int nextCopyAfter(
  List<String> order, {
  required int at,
  required String failed,
  String? played,
  required Set<String> broken,
}) {
  if (played != null && played != failed && !broken.contains(played)) {
    final i = order.indexOf(played);
    if (i >= 0) return i;
  }
  var i = at + 1;
  while (i < order.length && broken.contains(order[i])) {
    i++;
  }
  return i;
}

// What an up-and-down swipe on the picture changes, by where it starts ([x] of [width]): the
// volume on the right, and the brightness on the left where it can be set (Android); a
// computer's touch screen has the volume on both sides.
String swipeChanges(double x, double width, {required bool android}) =>
    x > width / 2 || !android ? 'volume' : 'light';

class WatchPageState extends State<WatchPage> {
  late final Map<String, String> params = widget.address.queryParameters;
  // A video file another app opened Watcher with (opened_file.dart), rather than a title from
  // the catalogue: it plays alone, as a copy on this device.
  late final OpenedFile? opened = widget.slug == OpenedFiles.slug
      ? OpenedFiles.byId(int.tryParse(params['f'] ?? ''))
      : null;
  late final data.Title? movie = opened != null
      ? null
      : app.catalogue.title(widget.slug);
  late final PlayerPrefs prefs = app.playerPrefs;
  // The engine the film plays in. Mid-film, a copy taking over opens in a second one, unseen and
  // silent, and becomes this one only once it plays (swapTo).
  late Engine engine = Engine(prefs);
  // "season:episode"; anything else in the address counts as no episode.
  late final String? ep = switch (params['ep']) {
    final e? when RegExp(r'^\d+:\d+$').hasMatch(e) => e,
    _ => null,
  };
  late final String saveAs = opened != null
      ? 'file:${opened!.key}'
      : ep == null
      ? widget.slug
      : '${widget.slug}/$ep';
  // An opened file goes back Home: it has no page of its own.
  late final String back = opened != null ? '/' : '/title/${widget.slug}';
  // What the top bar and the system's media controls call it.
  String get heading => movie?.title ?? opened?.title ?? '';
  late final List<data.Season> seasons = ep == null
      ? const []
      : app.catalogue.seasons(widget.slug);
  late final String? following = ep == null
      ? null
      : s.nextEpisode(seasons, ep!);
  late final String? before = ep == null
      ? null
      : s.previousEpisode(seasons, ep!);

  final focus = FocusNode();
  final checks = <String, Future<bool?>>{};
  // What each stream's check said once it came back: false for one that didn't answer.
  final answered = <String, bool?>{};
  // What each copy's host said to its check, handed to the fast lane so it needn't ask again.
  final heardFrom = <String, HostAnswer>{};
  // Hosts and copies the film got stuck on, so Auto doesn't go back to them for this film.
  final stuckHosts = <String>{};
  final stuckCopies = <String>{};
  // When the add-ons were last asked for copies; they're asked again now and then for new ones.
  DateTime lastAsked = DateTime(2000);
  bool asking = false;

  // What "Best for you" weighs for this device: its screen (no more than 720p under Data Saver),
  // its connection so far, the sound language, and how long this film or episode runs.
  Viewing get viewing {
    final display = View.of(context).display.size;
    return Viewing(
      languages: prefs.soundLanguages,
      anime: prefs.anime,
      screen: aimFor(display.shortestSide.round(), dataSaver: dataSaverNow()),
      speed: app.netSpeed.value,
      minutes: episodeMinutes ?? movie?.runtime,
      decodes: decodes,
    );
  }

  // Null on a computer, where every copy plays smoothly.
  bool Function(StreamInfo)? get decodes {
    final chip = Decoders.here;
    return chip == null ? null : (i) => chip.decodes(i, prefs);
  }

  // On a phone, the sharpest Auto moves to: the screen's own height (720p under Data Saver). A
  // computer may go sharper.
  int? get sharpest {
    if (maximumQuality && !dataSaverNow()) return null;
    if (Decoders.here == null) return dataSaverNow() ? saverHeight : null;
    final screen = viewing.screen;
    return screen == null ? null : max(720, screen);
  }

  int? get episodeMinutes {
    if (ep == null) return null;
    final [season, number] = ep!.split(':');
    final episodes = seasons
        .where((x) => '${x.number}' == season)
        .firstOrNull
        ?.episodes;
    return episodes?.where((e) => '${e.number}' == number).firstOrNull?.runtime;
  }

  // While a stream from the internet plays, notes how fast it arrives; torrents and copies on
  // this device say nothing about the connection.
  Future<void> sampleSpeed() async {
    final current = stream;
    if (current == null ||
        current.kind == 'torrent' ||
        !current.url.startsWith('http'))
      return;
    final double seen;
    if (throughLane) {
      // Read through the fast lane, the player's own speed is how fast it reads from this
      // device; what the lane brought in from the hosts is what the connection did.
      final now = DateTime.now(), total = Lane.shared.received;
      final seconds = now.difference(laneSince).inMicroseconds / 1e6;
      seen = seconds > 0 ? (total - laneBefore) / seconds : 0;
      laneBefore = total;
      laneSince = now;
    } else {
      seen = double.tryParse(await engine.read('cache-speed')) ?? 0;
    }
    // A 0 while stopped to load is a real reading (the copy isn't coming); otherwise a 0 is the
    // player's store being full, and the last reading stands.
    if (seen > 0 || waitingSince != null) arriving = seen;
    // Saturating one origin's allowed connections is not saturating the network.
    // Playback throughput is only a lower bound on available internet capacity.
    app.netSpeed.saw(seen);
  }

  // Whether the copy playing comes through the fast lane, and its count of bytes when the speed
  // was last read.
  bool throughLane = false;
  int laneBefore = 0;
  DateTime laneSince = DateTime.now();

  // Auto quality. How fast the copy playing arrived at the last reading, in bytes a second, the
  // pauses to load that lasted, and when Auto last moved, so it doesn't swing back and forth.
  double arriving = 0;
  // How many seconds are loaded ahead of the picture, and the speed this copy needs (bytes a
  // second), as last read; shown as the health line over the timeline.
  double loadedAhead = 0;
  double? neededSpeed;
  // Stills for the timeline under the pointer (seek_preview.dart); none on a phone or TV.
  SeekPreview? preview;
  DateTime? waitingSince;
  final waits = <DateTime>[];
  DateTime lastMove = DateTime(2000);
  DateTime lastDown = DateTime(2000);

  // Auto quality, on for every film: a copy chosen by hand is for this film only.
  bool autoQuality = true;
  bool maximumQuality = false;

  // How the film is doing (health.dart): the time to its first picture, its stops to load, and
  // the light by the health line.
  final health = PlayHealth();

  // Whether the film is held up, waiting for more of it: meant to be playing, under way, its
  // time hasn't moved for 0.6 s, and mpv says it's waiting to fill its store or its sound hasn't
  // moved either (health.dart's StallWatch). This, not media_kit's "buffering", shows the
  // loading circle once a film plays: media_kit's follows mpv's core-idle, which is also on while
  // a track or a copy starts, after a seek, and in moments the picture goes on moving. Hidden
  // the moment the time moves again.
  final stalled = ValueNotifier<bool>(false);
  late final stallWatch = StallWatch(
    ask: () async => (
      cachePaused: await engine.read('paused-for-cache') == 'yes',
      sound: double.tryParse(await engine.read('audio-pts')),
    ),
  );
  Timer? stallTimer;

  void checkStall() {
    if (!mounted) return;
    final meant = playing && !player.state.completed && (started || oldPlaying);
    unawaited(stallWatch.check(playing: meant).then(showHeld));
  }

  // The film's time moved: the circle goes at once. The first time after a copy started, its
  // picture is up: the lane hears so, and the checks held back until then go.
  void timeMoved() {
    if (!mounted) return;
    if (stallWatch.moved()) showHeld(false);
    // The film's time moving at all means it isn't held up: neither circle stays over it,
    // whatever else said so (filmMoving).
    final now = player.state.position;
    if (now != _lastTime) {
      final wasShown = loadingShown || stalled.value;
      _lastTime = now;
      _timeMovedAt = DateTime.now();
      if (stalled.value) {
        stalled.value = false;
        onBuffering(false);
      }
      if (wasShown) setState(() {});
    }
    // A copy is under way once its time moves, even when its length never said so: the length can
    // come before the copy was handed to the engine (and is ignored then), and a copy of the same
    // film taking over mid-film has the same length, so it may not come again. Without this the
    // loading circle stayed over a film that was playing.
    if (!started && !failed && handedOver == loads && answer != null) {
      final at = player.state.position;
      // The first time heard from this copy is where it opened (a copy opened mid-film says so
      // before it plays): it has to move on from there.
      if (_heardLoad != loads) {
        _heardLoad = loads;
        _heardAt = at;
      } else if (at != _heardAt) {
        unawaited(onStarted());
      }
      return;
    }
    if (!started) return;
    // Each copy's first picture: its lane hears so, after a switch too, and its health.
    if (picturedLoad != loads) {
      picturedLoad = loads;
      // The still held over a switch goes: this copy's own picture is moving now.
      setFrozen(null);
      health.pictured();
      final address = handedAddress;
      if (address != null) Lane.shared.pictured(address);
    }
    if (pictureShown) return;
    pictureShown = true;
    _nextChecks();
    // The tests of other copies wait for the first picture (testAhead).
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (mounted && started) unawaited(testAhead());
    });
  }

  // The picture held still over a switch between copies (load), until the next copy's moves.
  final frozen = ValueNotifier<ui.Image?>(null);

  // Development only: the switch WATCHER_SWITCH asks for, made once.
  bool _switchTried = false;

  // When the film's time last moved, and to where (timeMoved).
  DateTime _timeMovedAt = DateTime(2000);
  Duration? _lastTime;

  // The film's time moved within the last moment while it plays: no loading circle then.
  bool get filmMoving =>
      playing &&
      DateTime.now().difference(_timeMovedAt) <
          const Duration(milliseconds: 1200);

  // Two engines at once, for a switch with no break (load): not on a TV or a box short of memory,
  // whose decoders may not run two films, nor on a phone drawing straight to the screen.
  // On an Android phone, not for a copy known to be sharper than 1080p: few phones' chips decode
  // two 4K films at once. One whose height isn't known is tried, and a chip that can't take it
  // shows as its decoding handed to the processor (decodedByProcessor).
  Future<bool> twoPlayers({int? height}) async =>
      !onTv &&
      !engine.direct &&
      !Decoders.drawDirect(prefs) &&
      !(Platform.isAndroid && height != null && height > 1080) &&
      !await Engine.lowMemory();

  // The copy opened beside the film in [e] is decoded by the processor where the film's own is
  // by the phone's chip: the chip had no room for a second film.
  Future<bool> decodedByProcessor(Engine e) async {
    if (!Platform.isAndroid || !engine.chipAsked) return false;
    final now = await e.read('hwdec-current');
    return now.isEmpty || now == 'no';
  }

  // The picture playing now, held still over the player while the next copy opens in its place
  // (frozen). Read raw and shrunk to the screen's size off this thread (still_frame.dart), never
  // waited on: the copy opens meanwhile, and a still that's late or too big is done without.
  void holdStill(int run) {
    final w = player.state.width ?? 0, h = player.state.height ?? 0;
    // A 4K picture is 33 MB raw: too much to copy on a phone, TV or box short of memory.
    if (lowPower && h > 1080) return;
    final screen = View.of(context).physicalSize;
    final most = max(
      screen.width,
      screen.height,
    ).round().clamp(640, lowPower ? 1280 : 1920);
    // Asked for at once, before the next copy's open: the player takes them in turn.
    final shot = player.screenshot(format: null).catchError((Object _) => null);
    unawaited(() async {
      try {
        final sizes = <(int, int)>[
          for (final (a, b) in [
            ('video-out-params/dw', 'video-out-params/dh'),
            ('video-params/w', 'video-params/h'),
          ])
            (
              int.tryParse(await engine.read(a)) ?? 0,
              int.tryParse(await engine.read(b)) ?? 0,
            ),
          (w, h),
        ];
        final raw = await shot.timeout(const Duration(milliseconds: 1500));
        if (raw == null || run != loads || !mounted || started) return;
        final image = await stillImage(raw, sizes, most: most);
        if (image == null) return;
        if (run != loads || !mounted || started) return image.dispose();
        setFrozen(image);
      } on Object {
        // No still to hold (a picture drawn straight to the screen, a player closed): the
        // switch goes on without one.
      }
    }());
  }

  // The still held over a switch: the one before let go (the picture shows its own copy).
  void setFrozen(ui.Image? image) {
    final was = frozen.value;
    frozen.value = image;
    was?.dispose();
  }

  // Whether the copy opened in [e] (unseen, silent) plays: its picture drawn and its time moving,
  // within the bounded standby wait, unless the attempt becomes stale.

  // How far ahead of the film the copy taking over waits for it (swapTo).
  static const _swapLead = Duration(seconds: 2);

  Future<bool> playsOn(
    Engine e,
    int run, {
    Duration timeout = _switchStalledSlow,
  }) async {
    final clock = Stopwatch()..start();
    try {
      await e.player.play().timeout(timeout);
    } on TimeoutException {
      return false;
    }
    var drawn = false;
    unawaited(e.video.waitUntilFirstFrameRendered.then((_) => drawn = true));
    Duration? first;
    while (clock.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (run != loads || !mounted || e.disposed) return false;
      final at = e.player.state.position;
      if (at <= Duration.zero) continue;
      first ??= at;
      if (drawn && at - first >= const Duration(milliseconds: 400)) return true;
    }
    return false;
  }

  // [next] plays: it takes over. Lined up with where the film is now, given its sound, volume and
  // speed, then shown in place of the engine before, which is stopped and let go a moment later,
  // once the new picture is on the screen.
  Future<bool> swapTo(Engine next, int run) async {
    final before = engine;
    bool stale() {
      if (run == loads &&
          mounted &&
          !next.disposed &&
          identical(engine, before)) {
        return false;
      }
      if (!next.disposed) unawaited(next.dispose());
      return true;
    }

    // Lined up ahead of the film: [next] goes, paused, to a moment [_swapLead] on and waits there
    // with that picture ready, and takes over as the film reaches it, so there's no wait for it
    // to find its place after the swap (which held the picture still for over a second).
    await next.player.pause();
    if (stale()) return false;
    await next.set('hr-seek', 'yes');
    if (stale()) return false;
    // Paused, the film is met where it stands, not a moment on.
    final meet =
        before.player.state.position +
        (before.player.state.playing ? _swapLead : Duration.zero);
    await next.player.seek(meet);
    if (stale()) return false;
    final ready = Stopwatch()..start();
    while (!stale() &&
        ready.elapsed < const Duration(seconds: 3) &&
        (next.player.state.position - meet).abs() >
            const Duration(milliseconds: 300)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (stale()) return false;
    // The film comes up to it (or, paused, is lined up with it at once).
    final waiting = Stopwatch()..start();
    while (!stale() &&
        before.player.state.playing &&
        before.player.state.position <
            meet - const Duration(milliseconds: 40) &&
        waiting.elapsed < _swapLead + const Duration(seconds: 1)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    if (stale()) return false;
    final was = before.player.state;
    // The one before goes quiet first: the two are never heard together.
    await before.set('mute', 'yes');
    if (stale()) return false;
    await next.player.setRate(was.rate);
    if (stale()) return false;
    await next.set('mute', 'no');
    if (stale()) return false;
    await next.applyVolume();
    if (stale()) return false;
    if (was.playing) {
      await next.player.play();
      if (stale()) return false;
    }
    if (!mounted) {
      unawaited(next.dispose());
      return false;
    }
    setState(() => engine = next);
    listenTo(next);
    stall?.cancel();
    unawaited(next.resumed());
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(before.dispose()),
    );
    return true;
  }

  // The copy opened beside the film didn't play: the film goes on as it was, on the copy that was
  // playing, and the other isn't tried again.
  void stayOn(s.Stream failed) {
    stall?.cancel();
    // Invalidate any async open from the failed switch before restoring the old copy.
    loads++;
    opening = false;
    unawaited(engine.set('mute', 'no'));
    retryLater(failed.url);
    // Nothing of the failed copy goes on: its torrent's watch (which would judge the copy playing
    // by the failed torrent's speed, and later leave it as "too slow"), its torrent, and what the
    // copy playing had before the load is put back.
    torrentTimer?.cancel();
    torrentWatch = null;
    final back = order.indexWhere((x) => x.url == playedUrl);
    if (failed.kind == 'torrent' && (back < 0 || order[back].kind != 'torrent'))
      stopTorrent();
    final was = _before;
    final pending = pendingLane;
    pendingLane = null;
    if (pending != null && pending != was?.address) {
      Lane.shared.discard(pending);
    }
    if (was != null) {
      handedAddress = was.address;
      handedHeaders = was.headers ?? const {};
      throughLane = was.lane;
      laneBefore = was.laneBefore;
      laneSince = was.laneSince;
    }
    handedOver = loads;
    setState(() {
      if (back >= 0) at = back;
      started = true;
      switchingCopy = false;
    });
    restoreSubtitles();
  }

  ({
    String? address,
    Map<String, String>? headers,
    bool lane,
    int laneBefore,
    DateTime laneSince,
  })?
  _before;

  // The load whose time [timeMoved] first heard before it started, and that time.
  int _heardLoad = -1;
  Duration _heardAt = Duration.zero;

  // The film's first picture has shown (see [timeMoved]), and the load whose copy's has.
  bool pictureShown = false;
  int picturedLoad = 0;

  void showHeld(bool held) {
    if (!mounted) return;
    // The copy before, still playing while another opens, stopped too: the viewer is waiting
    // now, so the circle shows (loadingShown). Not counted as a wait of the copy opening.
    final waitingOnOld = oldPlaying && held;
    if (waitingOnOld != oldHeld) setState(() => oldHeld = waitingOnOld);
    final now = started && held && !filmMoving;
    if (now == stalled.value) return;
    stalled.value = now;
    onBuffering(now);
  }

  Timer? _downloadPressureTimer;
  bool _downloadPressure = false;

  void _prioritizePlayback(bool waiting) {
    _downloadPressureTimer?.cancel();
    if (waiting == _downloadPressure) return;
    _downloadPressureTimer = Timer(Duration(seconds: waiting ? 3 : 5), () {
      if (!mounted) return;
      _downloadPressure = waiting;
      app.downloads.setPlaybackPressure(this, waiting);
    });
  }

  void onBuffering(bool waiting) {
    health.waiting(waiting);
    _prioritizePlayback(waiting && stream?.addon != 'This device' && opened == null);
    if (!started) return;
    final now = DateTime.now();
    if (waiting) {
      waitingSince ??= now;
      return;
    }
    // A short wait is a skip ahead settling; a long one is the connection falling behind.
    final since = waitingSince;
    waitingSince = null;
    if (since != null && now.difference(since) >= const Duration(seconds: 3))
      waits.add(now);
  }

  // The copies Auto may move between: web copies that answered, in the sound language of the one
  // playing. Torrents depend on their peers and can't be judged by this connection's speed.
  List<(s.Stream, StreamInfo)> get autoCopies {
    final playing = stream == null ? null : StreamInfo.of(stream!);
    final language = playing?.languages ?? const <String>{};
    return [
      for (final (i, x) in order.indexed)
        if (x.kind != 'torrent' &&
            x.addon != 'This device' &&
            (i == at ||
                (!broken.contains(x.url) &&
                    answered.containsKey(x.url) &&
                    answered[x.url] != false)))
          if (StreamInfo.of(x) case final info
              when (i == at || (decodes?.call(info) ?? true)) &&
                  (language.isEmpty ||
                      info.languages.isEmpty ||
                      info.multiAudio ||
                      info.languages.intersection(language).isNotEmpty))
            (x, info),
    ];
  }

  // Every few seconds while Auto is on: a lighter copy after the film keeps pausing to load, or a
  // sharper one when the speed has room and a good stretch is already loaded.
  Future<void> adapt() async {
    // The speed reading it follows can come back after the player closed.
    if (!mounted) return;
    // The copies worth checking change with the speed and the copy playing (stepUpCopies).
    _nextChecks();
    final current = stream, minutes = viewing.minutes;
    final now = DateTime.now();
    if (started &&
        playing &&
        current != null &&
        current.addon != 'This device') {
      final since = waitingSince;
      if (since != null &&
          now.difference(since) >= const Duration(seconds: 12)) {
        return rescue(current);
      }
      // New copies now and then (an add-on that was slow at the start, a new upload), but only
      // while the film is having trouble: one playing well needs none.
      if (autoQuality &&
          (since != null || waits.isNotEmpty) &&
          now.difference(lastAsked) >= const Duration(minutes: 15)) {
        unawaited(lookAgain());
      }
    }
    if (!autoQuality ||
        !started ||
        current == null ||
        minutes == null ||
        minutes <= 0)
      return;
    if (current.kind == 'torrent' || current.addon == 'This device') return;
    waits.removeWhere((t) => now.difference(t) > const Duration(minutes: 2));
    // Waits since the last move are the copy playing now's (load clears them): two of them go
    // down at once, however soon after that move.
    if (now.difference(lastMove) < Duration(seconds: maximumQuality ? 20 : 45) &&
        waits.length < Moves.badStart) {
      return;
    }
    final stuck =
        waitingSince != null &&
        now.difference(waitingSince!) >= const Duration(seconds: 8);
    final struggling = stuck || waits.length >= 2;
    // Moving copy stays rare (tester.dart's Moves): not with plenty loaded, not soon after the
    // copy started or after the last move. A film stopped to load is the exception.
    // Two stops in a copy's first minute and a half: down at once (Moves.badStart).
    if (struggling && !stuck &&
        !keepingUp.moves.may(
          ahead: loadedAhead,
          forSpeed: struggling,
          stalls: waits.length,
        )) {
      return;
    }
    final copies = autoCopies;
    final here = copies.where((c) => c.$1 == current).firstOrNull;
    if (here == null) return;
    // Auto never settles: a faster connection later on is noticed and a sharper copy follows.
    // Through the fast lane, what it brings in already shows the speed. Read directly, the film
    // brings in only what it needs, so the speed is tested again every few minutes; that test
    // shares the line with the film, so it only ever raises the speed.
    if (playing && !throughLane) {
      unawaited(
        app.netSpeed.test(
          [for (final c in copies) c.$1],
          fresh: const Duration(minutes: 3),
          alongside: true,
        ),
      );
    }
    s.Stream? target;
    if (struggling) {
      // What actually arrived lately, not the best the line has ever done.
      final known = app.netSpeed.value ?? 0;
      final speed = arriving > 0
          ? (known > 0 ? min(arriving, known) : arriving)
          : known / 2;
      if (speed <= 0) return;
      target = autoStep(
        copies,
        here,
        speed: speed,
        minutes: minutes,
        struggling: true,
        most: sharpest,
        hostOf: hostSpeedOf,
        measuredNeed: (x) => app.tester.of(x.url)?.need,
      );
    } else {
      // Up on the faster of what this film brings in and the line's speed (climbSpeed): with
      // what's ahead full, the film brings in only its own bitrate. A host that's slower than the
      // line is caught by the sharper copy's own test before the film moves (startsWell below).
      final climb = climbSpeed(arriving: arriving, line: app.netSpeed.value);
      final speed = climb > 0 ? climb : null;
      final left = player.state.duration - player.state.position;
      if (speed == null ||
          !playing ||
          now.difference(lastMove) < Duration(seconds: maximumQuality ? 25 : 60) ||
          now.difference(lastDown) < Duration(seconds: maximumQuality ? 90 : 180) ||
          left < const Duration(seconds: 60)) {
        return;
      }
      final loaded = await readAhead() ?? 0;
      if (loaded < (maximumQuality ? 15 : 25) || !mounted) return;
      // Straight to the sharpest copy this speed carries, not a size at a time; only to one that
      // can be proven before the film moves (moveWhenReady): a web file fetched ahead, or a
      // torrent the helper found working. Until its own test says it plays, the copies Auto could
      // move up to are tested (testAhead), and the film stays where it is.
      final (move, testFirst) = climbTarget(
        [
          for (final c in copies)
            if (c == here ||
                (fetchableAhead(c.$1) && !notReadyNow(c.$1.url)))
              c,
          ...torrentCopies(),
        ],
        here,
        speed: speed,
        minutes: minutes,
        most: sharpest,
        hostOf: hostSpeedOf,
        measuredNeed: (x) => app.tester.of(x.url)?.need,
        preferHeight: maximumQuality && !dataSaverNow(),
        proven: (x) =>
            x.kind == 'torrent' ||
            startsWell(
              app.tester.of(x.url),
              needOf(x, minutes, app.tester.of(x.url)),
            ),
      );
      if (testFirst) unawaited(testAhead());
      target = move;
    }
    if (target == null || !mounted) {
      if (struggling) unawaited(lookAgain());
      return;
    }
    lastMove = now;
    if (struggling) lastDown = now;
    waits.clear();
    keepingUp.moved();
    // Down from a film that keeps stopping needn't be proven first: what's playing isn't working.
    unawaited(moveWhenReady(target, down: struggling));
  }

  static String hostOf(s.Stream x) {
    final host = Uri.tryParse(x.url)?.host ?? '';
    return host.isEmpty ? x.url : host;
  }

  // The film has stopped loading for a while. Auto moves at once, to a copy on another host or a
  // lighter one, without fetching ahead first: the film is stopped anyway, and on a stuck line
  // that fetch is what wouldn't arrive. A copy chosen by hand is left as it is, with nothing
  // said: quality never puts a message over the film.
  // The stall [rescue] last counted against its host.
  DateTime? _stuckFor;

  Future<void> rescue(s.Stream current) async {
    if (!autoQuality) return;
    stuckHosts.add(hostOf(current));
    stuckCopies.add(current.url);
    // Counted against the host once a stall, not at each of the checks a long one sees.
    final since = waitingSince;
    if (since == null || since != _stuckFor) app.hosts.stuck(current.url);
    _stuckFor = since;
    final all = [
      for (final c in autoCopies)
        if (c.$1 != current && !stuckCopies.contains(c.$1.url)) c,
    ];
    final elsewhere = all
        .where((c) => !stuckHosts.contains(hostOf(c.$1)))
        .toList();
    final target = rescueFrom(
      elsewhere.isNotEmpty ? elsewhere : all,
      StreamInfo.of(current),
      line: app.netSpeed.value ?? 0,
      arriving: arriving,
      minutes: viewing.minutes,
      most: sharpest,
      viewing: viewing,
    );
    if (target == null) {
      unawaited(lookAgain());
      return;
    }
    lastMove = lastDown = DateTime.now();
    waits.clear();
    keepingUp.moved();
    moveTo(order.indexOf(target));
  }

  // Asks the add-ons again: new copies join the end of the list and are checked, and copies
  // that didn't answer before are checked again, as a host can come back. At most every 5 minutes.
  Future<void> lookAgain() async {
    final m = movie;
    if (m == null ||
        asking ||
        DateTime.now().difference(lastAsked) < const Duration(minutes: 5)) {
      return;
    }
    asking = true;
    lastAsked = DateTime.now();
    try {
      final found = await s.findStreams(app.api, m, ep, again: true);
      if (!mounted || found.error) return;
      final known = {for (final x in order) x.url};
      final fresh = [
        for (final x in s.playOrder(
          found.streams,
          null,
          null,
          viewing: viewing,
        ))
          if (!known.contains(x.url)) x,
      ];
      for (final x in order) {
        if (answered[x.url] == false && !broken.contains(x.url)) {
          checks.remove(x.url);
          answered.remove(x.url);
          app.tester.forget([x.url]);
        }
      }
      setState(() => order = [...order, ...fresh]);
      checkAll();
    } finally {
      asking = false;
    }
  }

  // The list comes back a second after the first add-on answers, while slower ones go on asking
  // on the service (server/src/addons.js). So the film starts on what came, and the list is asked
  // for again each second for [_moreFor]: what the slower ones found joins the copies as it comes
  // (after those there, in its own best order). The opening goes on as it was; a copy that won't
  // start moves on to them, and once the film plays Auto can move up to a better one, proven
  // first (stepUpCopies). Not offline, or for a copy picked by hand or on this device.
  static const _moreFor = 15;

  Future<void> askMore() async {
    final m = movie;
    if (m == null || app.offline.value || answer?.pending == 0) return;
    for (var i = 0; i < _moreFor; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!mounted || movie != m) return;
      final found = await s.findStreams(app.api, m, ep);
      if (!mounted || movie != m) return;
      if (found.error) continue;
      final known = {for (final x in order) x.url};
      final fresh = [
        for (final x in s.playOrder(
          found.streams,
          null,
          params['binge'],
          viewing: viewing,
        ))
          if (!known.contains(x.url)) x,
      ];
      if (fresh.isNotEmpty) {
        setState(() => order = [...order, ...fresh]);
        checkAll();
      }
      if (found.pending == 0) break;
    }
  }

  // On a phone: frames dropped because it couldn't decode them in time, as last counted, and how
  // many readings in a row dropped many. That's the picture freezing while the sound goes on.
  int dropsBefore = -1;
  int heavyReadings = 0;

  Future<void> watchDrops() async {
    final current = stream;
    if (Decoders.here == null ||
        current == null ||
        current.addon == 'This device' ||
        !started ||
        !playing ||
        waitingSince != null ||
        // Fast, chosen or held down for 2x: frames dropped then say nothing of the copy.
        prefs.number('speed') > 1.25 ||
        holdingFast ||
        player.state.rate > 1.25) {
      dropsBefore = -1;
      heavyReadings = 0;
      return;
    }
    final drops =
        (int.tryParse(await engine.read('decoder-frame-drop-count')) ?? 0) +
        (int.tryParse(await engine.read('frame-drop-count')) ?? 0);
    if (!mounted || stream != current) return;
    // Over a fifth of the frames in five seconds, twice running.
    final many = dropsBefore >= 0 && drops - dropsBefore > 24;
    dropsBefore = drops;
    heavyReadings = many ? heavyReadings + 1 : 0;
    if (heavyReadings < 2) return;
    heavyReadings = 0;
    // What the player is decoding, rather than what the copy's name says.
    final codec = Decoders.codecNamed(await engine.read('video-format'));
    final height = int.tryParse(await engine.read('video-params/h'));
    final format = await engine.read('video-params/pixelformat');
    final gamma = await engine.read('video-params/gamma');
    if (!mounted || stream != current) return;
    final info = StreamInfo.of(current);
    final tenBit =
        info.tenBit || format.contains('10') || gamma == 'pq' || gamma == 'hlg';
    if (codec != null && height != null && height > 0) {
      Decoders.tooHeavy(codec, height, tenBit, prefs);
    }
    // The chip decoding it and the frames dropped all the same: the usual drawing can't keep up
    // on this phone, so the next film draws straight to the screen (decoders.dart's drawDirect).
    if (!engine.direct &&
        !onTv &&
        (await engine.read('hwdec-current')).startsWith('mediacodec')) {
      Decoders.needDirect(prefs);
    }
    if (!mounted || stream != current) return;
    // A copy chosen by hand stays, with nothing said; the Quality list marks it as one that may
    // stutter on this phone.
    if (!autoQuality) return;
    // Only copies plainly lighter: shorter pictures, or the same height in a much smaller file.
    final tall = height ?? info.height ?? 1080, size = info.bytes;
    final lighter = [
      for (final c in autoCopies)
        if (c.$1 != current && c.$2.height != null)
          if (c.$2.height! < tall ||
              (c.$2.height == tall &&
                  size != null &&
                  (c.$2.bytes ?? size) < size * 0.6))
            c,
    ];
    if (lighter.isEmpty) return;
    final minutes = viewing.minutes ?? 0, speed = app.netSpeed.value;
    final s.Stream? target;
    if (minutes > 0 && speed != null) {
      target = bestFor(
        lighter,
        speed,
        minutes,
        most: sharpest,
        hostOf: hostSpeedOf,
      );
    } else {
      // The sharpest of them, in its smallest file.
      lighter.sort(
        (a, b) => a.$2.height != b.$2.height
            ? b.$2.height! - a.$2.height!
            : (a.$2.bytes ?? 0).compareTo(b.$2.bytes ?? 0),
      );
      target = lighter.first.$1;
    }
    if (target == null) return;
    lastMove = lastDown = DateTime.now();
    keepingUp.moved();
    unawaited(moveWhenReady(target, down: true));
  }

  // Auto doesn't switch straight away: the new copy is fetched in the background first (its
  // header, its index and the stretch from where the film is), and the switch happens once
  // that's here, so the new copy plays at once instead of stopping to load. If it doesn't
  // arrive in time, the film stays on the copy it has, and Auto tries again later.
  s.Stream? warming;

  // Auto moves quietly: the Quality list shows what's playing, and nothing pops up over the film.
  // [why], when given, is said as the move is made.
  // A web file that isn't live: the fast lane can fetch its stretch ahead before the film moves to
  // it ([moveWhenReady]).
  // The torrents Auto may move up to, in the sound language of the copy playing, that this device
  // decodes; proven by the helper before the film moves (torrentWorks). None where data costs.
  List<(s.Stream, StreamInfo)> torrentCopies() {
    final current = stream;
    if (current == null || meteredNow()) return [];
    final language = StreamInfo.of(current).languages;
    return [
      for (final x in order)
        if (x.kind == 'torrent' &&
            x.playsHere &&
            !broken.contains(x.url) &&
            !notReadyNow(x.url))
          if (StreamInfo.of(x) case final info
              when (decodes?.call(info) ?? true) &&
                  (language.isEmpty ||
                      info.languages.isEmpty ||
                      info.multiAudio ||
                      info.languages.intersection(language).isNotEmpty))
            (x, info),
    ];
  }

  // Temporary warm/switch failures cool down, then can be tried again.
  final notReady = <String, DateTime>{};

  bool notReadyNow(String url) {
    final until = notReady[url];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    notReady.remove(url);
    return false;
  }

  void retryLater(String url) =>
      notReady[url] = DateTime.now().add(const Duration(seconds: 90));

  static bool fetchableAhead(s.Stream x) =>
      (x.kind == 'file' || x.kind == 'hls' || x.kind == 'dash') &&
      x.url.startsWith('http') &&
      !x.live &&
      x.addon != 'This device';

  // [down]: the copy playing isn't keeping up (it keeps stopping, or falls behind). Then a copy
  // that can't be fetched ahead (a playlist) is moved to as it is, as before 1.0.26: waiting for
  // a proof the struggling line can't give left the film stuck.
  Future<void> moveWhenReady(
    s.Stream target, {
    String? why,
    bool down = false,
  }) async {
    if (warming != null) return;
    warming = target;
    // The copy it moves from: another switch meanwhile (a rescue, a copy chosen by hand) has
    // decided already.
    final from = stream;
    try {
      // Only a copy whose start, end and the stretch from here have already arrived (the fast
      // lane's warm) is switched to: one that wouldn't play is never handed the film, and the one
      // playing goes on. A copy that can't be fetched ahead (a playlist, a torrent, a live
      // stream) isn't switched to mid-film at all.
      if (notReadyNow(target.url)) return;
      if (target.kind == 'torrent') {
        if (!await torrentWorks(target)) {
          retryLater(target.url);
          return;
        }
      } else if (!fetchableAhead(target)) {
        if (!down) return;
      } else if (!await laneReady(target)) {
        retryLater(target.url);
        return;
      }
      // Something else may have changed while it got ready; then what was fetched is let go.
      // A copy the phone has since found too heavy isn't moved to either.
      if (!mounted ||
          !autoQuality ||
          stream != from ||
          stream == target ||
          !order.contains(target) ||
          !(decodes?.call(StreamInfo.of(target)) ?? true)) {
        if (stream != target && target.kind != 'torrent')
          Lane.shared.unwarm(target.url);
        return;
      }
      moveTo(order.indexOf(target));
      if (why != null) say(why);
    } finally {
      warming = null;
    }
  }

  // A web copy's start, end and the stretch from a few seconds on, fetched by the fast lane
  // before the film moves to it: true once they've arrived (see [moveWhenReady]).
  Future<bool> laneReady(s.Stream target) async {
    final duration = player.state.duration.inMilliseconds;
    // A few seconds on from now, as getting ready takes a moment.
    final ahead = player.state.position.inMilliseconds + 8000;
    final minutes = viewing.minutes ?? 0;
    final bytes = StreamInfo.of(target).bytes;
    if (target.kind == 'hls' || target.kind == 'dash') {
      final speed = app.netSpeed.value;
      final ready = await Lane.shared.warmHls(
        target.url, target.headers,
        hint: StreamHint(
          bitsPerSecond: speed == null ? null : (speed * 8).round(),
          height: maximumQuality && !dataSaverNow() ? null : viewing.screen,
          languages: prefs.trackLanguages,
          start: player.state.position,
        ),
      );
      if (!ready) Lane.shared.unwarm(target.url);
      return ready;
    }
    final ready = await Lane.shared.warm(
      target.url,
      target.headers,
      fraction: duration > 0 ? ahead / duration : 0,
      bytesPerSecond: bytes != null && minutes > 0
          ? bytes ~/ (minutes * 60)
          : 1024 * 1024,
    );
    if (!ready) Lane.shared.unwarm(target.url);
    return ready;
  }

  // A torrent proven before the film moves to it: the helper joins its swarm, fetches the film's
  // start and end and the stretch from a few seconds on, and keeps its peers for the open just
  // after. It works when people share it and it came at [hostMargin] times what the film needs.
  // Never where data costs.
  Future<bool> torrentWorks(s.Stream target) async {
    if (meteredNow()) return false;
    final helper = await Torrents.shared;
    final minutes = viewing.minutes;
    if (helper == null || minutes == null || minutes <= 0) return false;
    final health = await helper.peek(
      target.url,
      wait: 15,
      warm: true,
      file: target.fileIdx,
      minutes: minutes,
      // As far on as the film will be once the peek is done (it waits 15 s): a stretch the film
      // has passed by then proves nothing.
      at: player.state.position + const Duration(seconds: 25),
    );
    final need = needFor(StreamInfo.of(target), minutes);
    if (health == null || health.peers <= 0 || need == null) return false;
    return health.speed >= need * hostMargin;
  }

  // What the copies are like, tested beside the film (tester.dart): this one and the next few,
  // within what one film may spend on tests. The film never waits on them, and nothing is tested
  // while a copy opens: they share its line. Each test reads what its copy's need calls for.
  // Where data costs (mobile data, a phone's hotspot, Data Saver), a sixth of that.
  int testBudget = (meteredNow() ? 4 : (Platform.isAndroid ? 24 : 48)) * 1024 * 1024;

  // One round of tests at a time: each spends what's left of the budget before the one before
  // has taken off its own.
  bool testingAhead = false;

  // Not before the first picture: until then the copy's start has the line, and its debrid
  // account's few connections, to itself.
  Future<void> testAhead() async {
    if (testingAhead || !started || !pictureShown || hiddenNow) return;
    if (testBudget < 256 * 1024 || app.offline.value) return;
    testingAhead = true;
    try {
      await _testAhead();
    } finally {
      testingAhead = false;
    }
  }

  Future<void> _testAhead() async {
    final minutes = viewing.minutes;
    // Only what Auto could step up to: the rest would share the line with the film for nothing.
    final next = stepUpCopies();
    if (next.isEmpty) return;
    final spent = await app.tester.ahead(
      next,
      budget: testBudget,
      need: (x) => needOf(x, minutes, app.tester.of(x.url)),
      viewing: viewing,
      // Beside the film: speeds are floors, and the copy playing is judged by how it arrives.
      alongside: true,
      playing: stream?.url,
      playingSpeed: arriving,
      metered: meteredNow(),
    );
    testBudget -= spent;
    // Even a probe sharing the active film is evidence of at least this much capacity.
    for (final x in next) {
      final speed = app.tester.of(x.url)?.speed;
      if (speed != null) app.netSpeed.saw(speed);
    }
  }

  // While a film plays under Auto: when what's loaded ahead keeps shrinking and the copy arrives
  // slower than it needs, the film is falling behind. It moves, at the same moment, to a copy
  // its test found 1.3 times as fast, fetched ahead first, and says so. Not with 25 s loaded,
  // not in a copy's first minute and a half, and waiting longer after each move (Moves).
  final keepingUp = KeepingUp();

  // The health line's reading, every second (the ticker): how much is loaded ahead and the speed
  // the copy needs. Whatever the film is doing: paused, stopped to load, a torrent or not. Auto's
  // own check (keepUp) runs every 5 s and skips those, so the line used to show only now and then.
  // A copy on this device has nothing to load, and says nothing.
  final healthRead = ValueNotifier<int>(0);

  Future<void> readHealth() async {
    final current = stream;
    if (!started || current == null) return;
    // A torrent's address is a magnet or a .torrent link; it still loads ahead from its peers.
    if (current.addon == 'This device' ||
        (current.kind != 'torrent' && !current.url.startsWith('http'))) {
      loadedAhead = 0;
      return;
    }
    final ahead = await readAhead();
    if (!mounted || stream != current || ahead == null) return;
    loadedAhead = ahead;
    neededSpeed = needOf(current, viewing.minutes, app.tester.of(current.url));
    healthRead.value++;
  }

  // Seconds loaded ahead of the picture. mpv's own figure (demuxer-cache-duration) is often
  // missing even with plenty loaded (its manual says so), as with some HLS and MKV copies; then
  // it's the end of what's loaded less where the picture is. Null when neither can be told.
  Future<double?> readAhead() async {
    final duration = double.tryParse(
      await engine.read('demuxer-cache-duration'),
    );
    if (duration != null) return duration;
    final end = double.tryParse(await engine.read('demuxer-cache-time'));
    final at = double.tryParse(await engine.read('time-pos'));
    if (end == null || at == null) return null;
    return max(0.0, end - at);
  }

  Future<void> keepUp() async {
    final current = stream;
    // The light hears a reading every 5 s, whatever the film is doing.
    if (started && current != null) {
      health.reading(ahead: loadedAhead, arriving: arriving, need: neededSpeed);
    }
    if (!mounted ||
        !started ||
        !playing ||
        waitingSince != null ||
        current == null ||
        current.kind == 'torrent' ||
        current.addon == 'This device') {
      keepingUp.pause();
      return;
    }
    final ahead = await readAhead() ?? 0;
    if (!mounted || stream != current) return;
    final minutes = viewing.minutes;
    final need = needOf(current, minutes, app.tester.of(current.url));
    if (!keepingUp.behind(arriving: arriving, ahead: ahead, need: need)) return;
    // A copy chosen by hand stays, as it does for Auto; and one move at a time.
    if (!autoQuality || warming != null) return;
    final others = [
      for (final c in autoCopies)
        if (c.$1 != current && !stuckCopies.contains(c.$1.url)) c,
    ];
    final target = keepUpWith(
      others,
      StreamInfo.of(current),
      verdictOf: app.tester.of,
      minutes: minutes,
      viewing: viewing,
      arriving: arriving,
    );
    if (target == null) {
      // Nothing known to be good yet: the others are tested, for the next time.
      unawaited(testAhead());
      return;
    }
    keepingUp.moved();
    lastMove = DateTime.now();
    unawaited(
      moveWhenReady(
        target,
        why: 'This copy couldn’t keep up. Carrying on from a faster one…',
        down: true,
      ),
    );
  }

  // The next copy, picking up at the same moment.
  void moveTo(int i) {
    keepPlace();
    save();
    arriving = 0;
    waitingSince = null;
    _prioritizePlayback(false);
    dropsBefore = -1;
    heavyReadings = 0;
    setState(() => at = i);
    unawaited(load());
  }

  int loads = 0;
  // The load whose copy the engine was last given.
  int handedOver = 0;
  final subs = <StreamSubscription<Object?>>[];
  s.StreamAnswer? answer;
  List<s.Stream> order = const [];
  int at = 0;
  String notice = '';
  String osd = '';
  String tab = '';
  int? countdown;
  // Skip intro, Skip recap and Next episode: the parts named by the copy playing's chapters, those
  // the catalogue knows for this episode, and which buttons show.
  SkipTimes chapters = SkipTimes.none;
  // The episode's skip times from the catalogue or this device's own; found when missing.
  late SkipTimes? listed = listedTimes();
  final skips = SkipButtons();
  bool noSeek = false;
  bool started = false;
  bool playing = false;
  bool shown = true;
  // The window's own state (window_bar.dart), so the next episode carries on as the last one
  // was, fullscreen or in the small window, and the system's own fullscreen is followed.
  bool get fullscreen => inFullscreen;
  bool get pip => inPip;
  // A phone (an Android device that stays upright outside the player): its player is always
  // sideways and fills the screen, with no fullscreen button. A tablet or TV isn't one.
  bool get phoneHeld =>
      Platform.isAndroid && !onTv && AndroidHost.restingOrientations.isNotEmpty;
  // Players open now: the next episode's opens before the last one closes. And of those, the
  // ones in the full window rather than the mini player.
  static int _open = 0;
  static int _full = 0;
  Duration startAt = Duration.zero;
  double wheel = 0;
  final clicks = DoubleClick();
  Timer? hide,
      stall,
      noticeTimer,
      osdTimer,
      ticker,
      saver,
      sleepTimer,
      nextTimer;
  int sleep = 0;
  s.Subtitle? chosen;
  // The subtitle the player has now, which may stay after subtitles are turned off: off only
  // stops drawing them, as giving the player another subtitle track (one in the file) makes it
  // read the film again from where it is. Turned back on, the same one costs nothing.
  s.Subtitle? inPlayer;
  // The copy a track inside the file was chosen in.
  String? chosenIn;
  final own = <s.Subtitle>[];
  Map<String, String> details = const {};
  final outside = findOutsidePlayers();
  // Android: the film alone, in the system's small window. The next episode opens in it too.
  bool androidPip = AndroidHost.pip.value;
  AppLifecycleListener? life;
  // A finger dragging across the picture: what it changes, from where, and to what.
  Offset? dragFrom;
  String dragging = '';
  double dragBase = 0;
  Duration? dragTo;
  double tapAt = 0;
  double light = 0.5;
  // Whether the brightness was set by a swipe, so it comes back after the mini player.
  bool lightSet = false;
  // A brightness swiped to, kept for the next episode until the player is closed.
  static double? _carriedLight;
  // The title the last player opened was for, so the next episode of a series keeps its shape.
  static String? _lastSlug;
  // The screen's changes for the mini player and back, one after another.
  Future<void> _screenSteps = Future.value();

  // For the parts of the page that live in their own widgets.
  void refresh(VoidCallback change) => setState(change);

  s.Stream? get stream => at < order.length ? order[at] : null;
  bool get failed =>
      answer != null &&
      (answer!.error || (at >= order.length && answer != null));
  Player get player => engine.player;
  // Streams that answered their check but then wouldn't play; the Quality page leaves them out.
  final broken = <String>{};
  bool gaveUp = false;

  // Nothing would play: rather than a page of errors, go back where the viewer came from and
  // say so in a line.
  void giveUp() {
    if (gaveUp || !mounted) return;
    gaveUp = true;
    keepStart('nothing played');
    setFrozen(null);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final offline = answer?.error ?? false;
    // Nothing plays here, but an add-on offered it as a link (a web page, a YouTube video): that
    // opens in the browser.
    final link = answer?.streams
        .where((x) => x.kind == 'link' && x.externalUrl != null)
        .firstOrNull
        ?.externalUrl;
    leave();
    showNoteWith(
      messenger,
      opened != null
          ? 'This file wouldn’t play.'
          : offline
          ? 'Couldn’t reach Watcher to find this. Check your connection and try again.'
          : link != null
          ? 'This plays only on its own site.'
          : 'This isn’t available to watch right now. Try again later.',
      action: offline || link == null ? null : 'Open in browser',
      onAction: link == null ? null : () => unawaited(openLink(link)),
    );
  }

  // The subtitle tracks in the film's own file. mpv lists the subtitles added beside it (an
  // add-on's, a synced file) among them, and media_kit doesn't tell them
  // apart, so those are left out by mpv's own word ([addedTracks]).
  Iterable<SubtitleTrack> get fileTracks => player.state.tracks.subtitle.where(
    (t) =>
        t.id != 'auto' &&
        t.id != 'no' &&
        !t.uri &&
        !t.data &&
        !addedTracks.contains(t.id),
  );

  // mpv's ids of the subtitle tracks added beside the film, read from its track list whenever
  // the tracks change.
  Set<String> addedTracks = const {};

  Future<void> readAddedTracks() async {
    final Object? list;
    try {
      list = jsonDecode(await engine.read('track-list'));
    } on FormatException {
      return;
    }
    if (list is! List || !mounted) return;
    final added = {
      for (final t in list)
        if (t is Map && t['type'] == 'sub' && t['external'] == true)
          '${t['id']}',
    };
    if (added.length == addedTracks.length && added.containsAll(addedTracks))
      return;
    setState(() => addedTracks = added);
  }

  // A picture track can't show where the phone's chip draws the film straight onto the screen
  // (engine.direct): it's named so in the menu, and choosing it takes a text one instead ([pick]).
  List<s.Subtitle> get embedded => [
    for (final t in fileTracks)
      if (engine.direct && pictureTrack(t))
        s.Subtitle(
          id: 'track:${t.id}',
          url: '',
          lang: 'file',
          label:
              '${t.title ?? t.language ?? 'Track ${t.id}'} (can’t show here)',
          release:
              '${t.title ?? t.language ?? 'Track ${t.id}'} (can’t show here)',
        )
      else
        s.Subtitle(
          id: 'track:${t.id}',
          url: '',
          lang: 'file',
          label: t.title ?? t.language ?? 'Track ${t.id}',
          release: t.title,
        ),
  ];
  List<s.Subtitle> get allSubtitles => [
    ...own,
    ...embedded,
    ...(answer?.subtitles ?? const []),
    ...(stream?.subtitles ?? const []),
  ];
  List<s.SubtitleGroup> get groups => s.subtitleGroups(allSubtitles, stream);

  List<AudioTrack> get audioTracks => player.state.tracks.audio
      .where((t) => t.id != 'auto' && t.id != 'no')
      .toList();
  List<VideoTrack> get videoTracks => player.state.tracks.video
      .where((t) => t.id != 'auto' && t.id != 'no')
      .toList();

  String? get previousHref =>
      before == null ? null : s.watchHref(widget.slug, before);

  // An episode's address, with the copy's release so it plays the same one, as Next does.
  String episodeHref(String episode) => s.watchHref(widget.slug, episode, {
    if (stream?.bingeGroup != null) 'binge': stream!.bingeGroup!,
  });

  // The next or the previous episode, from a remote, headphones or the lock screen.
  void toEpisode(bool next) {
    final href = next ? nextHref : previousHref;
    if (href != null) goEpisode(href);
  }

  // Another episode. In the mini player it plays in the box, and the page being looked at stays.
  void goEpisode(String href) =>
      MiniPlayer.shared.toEpisode(widget.router, href, mini: widget.mini);

  // Tells the system's own media controls what's playing (system_media.dart).
  void tellSystem() {
    final m = movie;
    if ((m == null && opened == null) || !started) return;
    unawaited(
      SystemMedia.shared.show(
        NowPlaying(
          title: heading,
          subtitle: ep != null
              ? s.episodeLabel(ep!)
              : (m?.year != null ? '${m!.year}' : ''),
          duration: player.state.duration,
          position: player.state.position,
          playing: playing,
          hasNext: nextHref != null,
          hasPrevious: previousHref != null,
          rate: prefs.number('speed'),
        ),
      ),
    );
  }

  // A press from headphones, the lock screen, a watch, a car, a remote or Windows' media keys.
  void onSystemCommand(MediaCommand c) {
    if (!mounted) return;
    noteViewer();
    switch (c.key) {
      case MediaKey.play:
        if (countdown != null && nextHref != null) return playNextNow();
        unawaited(player.play());
        tellRoom(playing: true);
      case MediaKey.pause:
        unawaited(player.pause());
        tellRoom(playing: false);
      case MediaKey.toggle:
        unawaited(togglePlay());
      case MediaKey.next:
        toEpisode(true);
      case MediaKey.previous:
        toEpisode(false);
      case MediaKey.forward:
        skipBy(prefs.skipSeconds);
      case MediaKey.rewind:
        skipBy(-prefs.skipSeconds);
      case MediaKey.seek:
        if (c.position != null) seekTo(c.position!);
    }
  }

  // The newest player open answers the system; the one closing behind it doesn't. Kept as a list,
  // so when the newest closes first (a full player that failed, over one in the mini player), the
  // one left answers again.
  static final _players = <WatchPageState>[];
  bool get newest => _players.isNotEmpty && identical(_players.last, this);

  // The engine's own news (playing or not, its length, errors, the end, the picture's height, its
  // tracks, loading, its time), heard from [e]: the engine the film plays in, again after a swap
  // (swapTo), when the last one's are let go.
  final _engineSubs = <StreamSubscription<Object?>>[];

  void listenTo(Engine e) {
    for (final s in _engineSubs) {
      unawaited(s.cancel());
    }
    _engineSubs
      ..clear()
      ..addAll([
        e.player.stream.playing.listen((v) {
          if (!mounted) return;
          // Going on from a pause: the time is given a moment to move before it counts as held.
          if (v) stallWatch.restart();
          setState(() => playing = v);
          tellSystem();
          if (Platform.isAndroid) followPlaying(v);
          if (v) {
            countdown = null;
            askStill = false;
            nextTimer?.cancel();
          } else {
            // Paused during "Next episode starts in" at the credits (a headset, the lock screen,
            // the sleep timer): the next one waits, rather than opening on a paused film. Not the
            // film's own end, which pauses it as the countdown there begins.
            if (nextTimer?.isActive == true && !player.state.completed)
              holdCountdown();
            keepPlace();
            save();
            // A pause is a good moment to send the place to the account at once.
            unawaited(app.flushSync());
            reveal();
          }
        }),
        // Only once this copy is the engine's: until then a length is the copy before's, still
        // playing during a switch (a live or HLS one, whose length grows).
        e.player.stream.duration.listen((d) {
          if (d > Duration.zero &&
              !started &&
              handedOver == loads &&
              answer != null)
            onStarted();
        }),
        // An error can be recoverable while the stream is still opening; the bounded start timer
        // decides whether to fall back, rather than treating the first error as a failed stream.
        e.player.stream.error.listen((message) {
          // Kept for the start log: what mpv said of the copy opening, so a copy passed over says
          // why (an expired link, a web page in the film's place, a format it can't read).
          if (!started && handedOver == loads && !harmlessError(message))
            noteError(message);
        }),
        e.player.stream.completed.listen((done) {
          if (!done || !started) return;
          // Ending well before the credits means the connection dropped: carry on from here.
          final left = player.state.duration - player.state.position;
          if (player.state.duration > Duration.zero &&
              left > const Duration(minutes: 3)) {
            return reconnect();
          }
          save(finished: true);
          // The sleep timer set for the end of this episode: it stops here, with no next one.
          if (sleepAtEnd) return sleptAtEnd();
          // The countdown may have begun at the credits already.
          if (nextHref != null) {
            if (countdown == null) beginCountdown();
          } else {
            setState(() => ended = true);
          }
        }),
        // The picture's enhancement suits its height, known once the picture is.
        e.player.stream.height.listen((_) {
          if (!mounted) return;
          unawaited(applyEnhance());
          fitPhone();
        }),
        e.player.stream.tracks.listen((_) async {
          if (!mounted) return;
          setState(() {});
          await readAddedTracks();
          if (!mounted) return;
          // The file's own subtitles are known now: C pressed before there were any goes on.
          if (started && chosen == null && subtitlesAsked && subtitlesOnOffer)
            toggleSubtitles();
        }),
        // Before the film starts, media_kit's own word on it; once it plays, [checkStall]'s.
        e.player.stream.buffering.listen((b) {
          if (!started) onBuffering(b);
        }),
        e.player.stream.position.listen((_) => timeMoved()),
      ]);
  }

  String? get nextHref => following == null
      ? null
      : s.watchHref(widget.slug, following, {
          if (stream?.bingeGroup != null) 'binge': stream!.bingeGroup!,
        });

  @override
  void initState() {
    super.initState();
    appClosing.addListener(closingApp);
    // A series keeps its own sound and subtitle language (prefs.dart).
    prefs.series = ep == null ? null : widget.slug;
    // An anime is looked for in Japanese first (sound_order.dart).
    prefs.anime = movie?.type == 'anime';
    // An opened file's place is kept on this device only, never with the account's.
    final file = opened;
    // A place in the address comes first: another of the person's devices opened it here at
    // that place (together.dart). Then a room this title is playing in, where the room is now.
    final room = Live.shared.room.value;
    final place = file != null
        ? OpenedFiles.placeOf(prefs, file)
        : double.tryParse(params['t'] ?? '') ??
              (room != null && room.plays(widget.slug, ep)
                  ? room.placeAt(Live.shared.clock.now())
                  : null) ??
              (app.store.resumeOf(saveAs)?['time'] as num?)?.toDouble();
    startAt = Duration(milliseconds: ((place ?? 0) * 1000).round());
    savedLength = file != null
        ? null
        : (app.store.resumeOf(saveAs)?['duration'] as num?)?.toDouble();
    listenTo(engine);
    subs.addAll([
      SystemMedia.shared.commands.listen((c) {
        if (newest) onSystemCommand(c);
      }),
      // Headphones out, or the speakers changed: pause, and stay paused.
      SystemMedia.shared.headphonesOut.listen((_) {
        if (mounted && newest && playing) {
          unawaited(player.pause());
          flash('Paused: the headphones were taken out');
        }
      }),
    ]);
    // Development only: what the engine complained about, as a picture can't show it.
    if (shots.isNotEmpty) {
      subs.add(
        player.stream.error.listen((e) => debugPrint('watcher-player $e')),
      );
    }
    saver = Timer.periodic(const Duration(seconds: 5), (_) {
      if (playing) save();
      tellSystem();
      // Out of sight (the sound playing on with the screen off, or a computer's window
      // minimised): the place is still saved, but nothing moves to another copy unseen, and the
      // frames dropped then say nothing of the copy.
      if (hiddenNow) return;
      unawaited(watchDrops());
      unawaited(sampleSpeed().then((_) => adapt()).then((_) => keepUp()));
    });
    var stallTicks = 0;
    stallTimer = Timer.periodic(StallWatch.every, (_) {
      // Five times a second on screen; once a second out of sight, where no circle shows.
      if (hiddenNow && ++stallTicks % 5 != 0) return;
      checkStall();
    });
    var ticks = 0;
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (hiddenNow) {
        // Only what goes on with nothing on screen: the room, skipping the opening and the
        // sleep timer; the rest waits until Watcher is seen again.
        keepWithRoom();
        followSkips();
        followSleepEnd();
        health.tick(playing: playing);
        return;
      }
      followMeter();
      syncTick();
      printTick();
      unawaited(readDetails());
      // What's loaded ahead and the sound track playing show only with the controls or the menu
      // up: read each second then, and every 5 s otherwise (in time for keepUp's own reading).
      // Each read of mpv waits on it on the screen's thread, which a busy mpv makes a dropped
      // frame.
      final seen = shown || tab.isNotEmpty || !playing;
      if (seen || ticks % 5 == 0) {
        unawaited(readHealth());
        unawaited(readAudio());
      }
      ticks++;
      keepWithRoom();
      unawaited(followDevice());
      followSkips();
      followSleepEnd();
      health.tick(playing: playing);
      // The speed keeps being measured only while the quality list shows it.
      if (tab != 'stream') app.netSpeed.stopTesting(this);
    });
    BackSteps.add(onBack);
    // Each film starts on the shape that suits this screen; a fit or ratio chosen by hand
    // is for one film, and the episodes played on from it, as the brightness swiped to is: the
    // next episode opens while the one before is still open.
    final binge = ep != null && _open > 0 && _lastSlug == widget.slug;
    _lastSlug = widget.slug;
    // The speed too: chosen for this title.
    if (!binge &&
        (prefs.get<String>('fit') != 'auto' ||
            prefs.get<String>('aspect').isNotEmpty ||
            prefs.number('speed') != 1)) {
      prefs.set({'fit': 'auto', 'aspect': '', 'speed': 1.0});
    }
    // A boost past 100% is for the film it was turned up for (a quiet one): the next starts at
    // 100%, not at a blast.
    if (!binge && prefs.number('appVolume') > 1) prefs.set({'appVolume': 1.0});
    // The first player in the full window: one in the mini player doesn't count, so a film
    // started while another is in the box opens as any film does.
    final first = _full == 0;
    // Muting is for a sitting, as it stays in the player (toggleMute): the first film opened
    // starts with its sound.
    if (_open == 0 && prefs.get<bool>('muted')) prefs.set({'muted': false});
    _open++;
    _players.add(this);
    if (!widget.mini) _full++;
    app.playersOpen.value = _open;
    windowModes.addListener(onWindowMode);
    LastInput.watch();
    // A brightness swiped to during the episode before carries on here (after the one before
    // has gone, which gives the screen back as it closes).
    // Not if it was let go of meanwhile: the film in the mini player it was swiped in closed as
    // this one opened.
    final carried = _carriedLight;
    if (Platform.isAndroid && !widget.mini && carried != null) {
      Future<void>.delayed(const Duration(milliseconds: 500), () {
        if (!mounted || _carriedLight != carried) return;
        light = carried;
        lightSet = true;
        unawaited(AndroidHost.setBrightness(carried));
      });
    }
    // A sleep timer set during the episode before carries on here.
    // Also one set for a film closed before this one opened: it says it's still running.
    if (_sleepAt != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        followSleep();
        if (mounted && _sleepAt != null) flash('Sleep timer: $sleepLeft');
      });
    }
    HardwareKeyboard.instance.addHandler(onMiniKey);
    HardwareKeyboard.instance.addHandler(onLostKey);
    // A controller on a phone: its right stick sets the volume.
    Controllers.shared.rightStick.addListener(onStick);
    // A computer set to open films in fullscreen (Settings > Watching).
    if (onComputer &&
        !widget.mini &&
        first &&
        !fullscreen &&
        prefs.get<bool>('openFullscreen')) {
      unawaited(setFullscreen(true));
    }
    if (Platform.isAndroid) {
      // A phone plays every film sideways and filling the screen, as the streaming apps do,
      // whatever its rotation lock says, and is upright again only once the player closes or
      // shrinks to the mini player. A tablet turns freely. The next episode in the mini player
      // leaves the screen as the box has it.
      if (!widget.mini && phoneHeld) {
        if (first || !fullscreen) unawaited(setFullscreen(true));
      } else if (!widget.mini && !fullscreen) {
        unawaited(SystemChrome.setPreferredOrientations(const []));
      }
      AndroidHost.pip.addListener(onAndroidPip);
      // The phone's volume buttons step as every other way of setting the volume does: the
      // player's own first, the phone's only past its ends (onVolumeKey). A TV's volume stays
      // the TV's.
      if (!onTv) {
        AndroidHost.onVolumeKey = onVolumeKey;
        unawaited(AndroidHost.volumeKeys(open: true, boosted: true));
      }
      life = AppLifecycleListener(onHide: onHidden, onShow: onShown);
      // The sound may carry on with the screen off, when that's chosen (background_sound.dart).
      unawaited(BackgroundSound.allow(prefs.get<bool>('keepSound')));
      unawaited(AndroidHost.brightness().then((v) => light = v));
    } else {
      // A computer's window minimised: the meter's readings wait (the timers check hiddenNow).
      life = AppLifecycleListener(onHide: stopListening, onShow: onShown);
    }
    // Android 7 and before: quieter while another app's short sound plays (a notification,
    // directions), as Android 8 on does by itself.
    SystemMedia.shared.ducked.addListener(onDucked);
    // The newest player follows the room.
    if (opened == null) {
      Live.shared.player = this;
      Live.shared.room.addListener(onRoom);
      WidgetsBinding.instance.addPostFrameCallback((_) => joinedHere());
    }
    unawaited(begin());
  }

  // Android's back: out of "Next episode starts in" (staying, as Esc does), the menu steps back,
  // then the player closes. A tablet leaves fullscreen before closing; a phone, which plays
  // fullscreen to begin with, closes straight away, to the film's page as the arrow on screen
  // does.
  bool onBack() {
    // In the mini player, Back belongs to the pages.
    if (widget.mini) return false;
    if (cancelSeekRun()) return true;
    if (countdown != null) {
      stayHere();
      return true;
    }
    if (tab.isNotEmpty) {
      setState(() => tab = menuParent[tab] ?? '');
      return true;
    }
    if (fullscreen && !phoneHeld) {
      unawaited(toggleFullscreen());
      return true;
    }
    // A TV's Back hides the controls first; the next leaves.
    if (onTv && shown && playing) {
      hide?.cancel();
      setState(() => shown = false);
      return true;
    }
    leave();
    return true;
  }

  // While a film plays the screen stays on, and leaving the app shrinks it into a small window.
  // Not from the mini player: leaving the app there pauses the film instead (onHidden).
  // The Wi-Fi kept quick (its low-latency lock) only for a copy that comes over the network: a
  // download on this device doesn't need it. Through the lane or the torrent helper counts as
  // the network.
  void followPlaying(bool on) {
    final state = player.state;
    unawaited(
      AndroidHost.keepScreenOn(on, network: stream?.addon != 'This device'),
    );
    unawaited(
      AndroidHost.setPip(
        // A TV has no small window to shrink into.
        auto: on && !widget.mini && !onTv,
        width: state.width ?? 16,
        height: state.height ?? 9,
      ),
    );
  }

  void onAndroidPip() {
    if (!mounted) return;
    setState(() {
      androidPip = AndroidHost.pip.value;
      if (androidPip) tab = '';
    });
    if (androidPip) resetZoom();
  }

  // The window went in or out of fullscreen or the small window, asked here or by the system.
  void onWindowMode() {
    if (!mounted) return;
    if (pip) resetZoom();
    setState(() {});
  }

  // How tall the bars are as drawn (each with its shade, Space.s16, on the picture's side), so
  // the 2× pill, the messages over the picture and the toast sit clear of them on any screen: a
  // phone held sideways has a short top bar whose title can take two lines. Read at each layout;
  // the overlays follow at the next frame.
  double? topBarHeight, bottomBarHeight;

  void barHeights({double? top, double? bottom}) {
    if (!mounted) return;
    if ((top ?? topBarHeight) == topBarHeight &&
        (bottom ?? bottomBarHeight) == bottomBarHeight) {
      return;
    }
    setState(() {
      topBarHeight = top ?? topBarHeight;
      bottomBarHeight = bottom ?? bottomBarHeight;
    });
  }

  // Just under the top bar's buttons and title while it shows; near the top when it doesn't.
  double get belowTopBar {
    final clear =
        MediaQuery.paddingOf(context).top + (onTv ? tvOverscan.top : 0);
    final bar = topBarHeight;
    if ((shown || !playing) && bar != null) return bar - Space.s16 + Space.s2;
    return clear + Space.s8;
  }

  // Just over the bottom bar while it shows; near the bottom when it doesn't.
  double get aboveBottomBar {
    final clear =
        MediaQuery.paddingOf(context).bottom + (onTv ? tvOverscan.bottom : 0);
    final bar = bottomBarHeight;
    if ((shown || !playing) && bar != null) return bar - Space.s16 + Space.s4;
    return clear + Space.s12;
  }

  // Gone from view without the small window, or the small window was closed: the film waits.
  // With "Keep playing sound with the screen off", the sound carries on and only the picture is
  // let go, until Watcher is back on screen (onShown).
  void onHidden() {
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      final now = WidgetsBinding.instance.lifecycleState;
      if (!mounted || androidPip || now == AppLifecycleState.resumed) return;
      stopListening();
      if (BackgroundSound.offered && prefs.get<bool>('keepSound') && playing) {
        unawaited(hiddenPicture.hide());
      } else {
        unawaited(player.pause());
      }
    });
  }

  // Through closures, so it reaches the engine playing now, after a swap too (swapTo).
  late final hiddenPicture = HiddenPicture(
    (n) => engine.read(n),
    (n, v) => engine.set(n, v),
  );

  void onShown() {
    unawaited(hiddenPicture.show());
    // The meter's readings, stopped while out of sight, go on.
    followMeter();
  }

  // Out of sight: gone from the screen (the sound playing on with it off, or a computer's
  // window minimised), and not in the small window, which is still seen. The timers do less
  // then (initState), and nothing moves to another copy or is tested or fingerprinted unseen.
  bool get hiddenNow {
    if (androidPip) return false;
    final now = WidgetsBinding.instance.lifecycleState;
    return now == AppLifecycleState.hidden || now == AppLifecycleState.paused;
  }

  // Touch, as on the site: a tap shows or hides the controls, a double tap on either side skips,
  // a sideways swipe seeks, and an upright one sets the volume (right) or brightness (left).
  void onTouchTap() {
    if (tab.isNotEmpty) return setState(() => tab = '');
    // A tap on the same side soon after a double tap there skips on, adding up.
    final run = tapRun, width = context.size?.width ?? 0;
    if (run != null && width > 0) {
      final part = tapAt / width;
      if (run.forward ? part > 2 / 3 : part < 1 / 3)
        return tapSkip(run.forward);
    }
    if (shown && playing) {
      hide?.cancel();
      setState(() => shown = false);
    } else {
      reveal();
    }
  }

  void onTouchDoubleTap() {
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    final part = tapAt / width;
    if (part < 1 / 3) {
      tapSkip(false);
    } else if (part > 2 / 3) {
      tapSkip(true);
    } else {
      unawaited(togglePlay());
    }
  }

  // Double taps on a side that add up, as long as they come within a moment of each other: each
  // one skips 10 s more on from where the first began ("+30 s"), shown on that side
  // with a ripple. Taps that follow on the same side count too.
  ({bool forward, int total, Duration from})? tapRun;
  int taps = 0;
  Timer? tapRunTimer;
  static const _tapRunFor = Duration(milliseconds: 900);

  void tapSkip(bool forward) {
    if (noSeek) return flash('This stream can’t skip ahead');
    final run = tapRun;
    final going = run != null && run.forward == forward;
    final from = going ? run.from : player.state.position;
    final total = (going ? run.total : 0) + prefs.skipSeconds;
    setState(() {
      tapRun = (forward: forward, total: total, from: from);
      taps++;
    });
    seekTo(from + Duration(seconds: forward ? total : -total), say: false);
    tapRunTimer?.cancel();
    tapRunTimer = Timer(_tapRunFor, () {
      if (mounted) setState(() => tapRun = null);
    });
  }

  // Held on the picture: twice as fast while the finger stays, the speed chosen once it lifts.
  bool holdingFast = false;

  void onHoldStart() {
    // In a room, everyone plays at the room's pace.
    if (inRoom) return flash('In a room, everyone plays at the same speed');
    if (prefs.number('speed') >= 2 && started && playing)
      return flash('Already at 2× or faster');
    final current = stream;
    if (!started || !playing || noSeek || current == null || current.live)
      return;
    if (prefs.number('speed') >= 2) return;
    setState(() => holdingFast = true);
    unawaited(player.setRate(2));
  }

  void onHoldEnd() {
    if (!holdingFast) return;
    setState(() => holdingFast = false);
    unawaited(player.setRate(prefs.number('speed')));
  }

  // One finger seeks, or sets the volume or brightness; two fingers pinch the picture larger or
  // smaller (zoom). A second finger landing starts a new gesture, so each kind starts afresh.
  void onDragStart(ScaleStartDetails e) {
    // From the screen's edges, a swipe is the system's (the notification shade, going back), not
    // brightness or volume.
    // A phone's Back swipe comes in from either side, wider than many phones say (their gesture
    // insets), so its sides keep 32 clear.
    final size = context.size;
    final edges = MediaQuery.systemGestureInsetsOf(context);
    final at = e.localFocalPoint;
    final side = Platform.isAndroid && !onTv ? 32.0 : 16.0;
    if (size != null &&
        (at.dy < max(24.0, edges.top) ||
            at.dy > size.height - max(24.0, edges.bottom) ||
            at.dx < max(side, edges.left) ||
            at.dx > size.width - max(side, edges.right))) {
      dragFrom = null;
      return;
    }
    dragFrom = e.localFocalPoint;
    // The finger left after two stays still until it's lifted too.
    if (dragging != 'pinch') dragging = '';
    dragTo = null;
    zoomBase = zoom.value;
  }

  void onScaleEnd(ScaleEndDetails e) {
    final pinching = dragging == 'pinch' && e.pointerCount > 0;
    onDragEnd();
    if (pinching) dragging = 'pinch';
  }

  void onScaleUpdate(ScaleUpdateDetails e) {
    if (e.pointerCount >= 2) return pinch(e.scale);
    if (dragging != 'pinch') onDragUpdate(e.localFocalPoint);
  }

  // The picture's zoom, pinched: from half its size to three times it, about its middle, near
  // 100% caught at 100%. For this film only: the next one opens at its own size.
  final zoom = ValueNotifier<double>(1);
  double zoomBase = 1;

  void pinch(double scale) {
    dragging = 'pinch';
    final next = pinchZoom(zoomBase, scale);
    if (next == zoom.value) return;
    final was = zoom.value;
    zoom.value = next;
    if (mpvDrawsChosen && (was * 20).round() != (next * 20).round())
      unawaited(scaleMpvSubtitles());
    flash('Zoom ${(next * 100).round()}%');
  }

  // Back to the film's own size: in the mini player and the small window (Android's or a
  // computer's) a zoom pinched in the full player cut off most of a picture that small, with no
  // room to pinch it back.
  void resetZoom() {
    if (zoom.value == 1) return;
    zoom.value = 1;
    zoomBase = 1;
    if (mpvDrawsChosen) unawaited(scaleMpvSubtitles());
  }

  void onDragUpdate(Offset at) {
    final from = dragFrom;
    final size = context.size;
    if (from == null || size == null || size.isEmpty) return;
    final moved = at - from;
    if (dragging.isEmpty) {
      if (moved.distance < _dragStart) return;
      if (moved.dx.abs() > moved.dy.abs()) {
        dragging = 'seek';
        dragBase = player.state.position.inMilliseconds / 1000;
      } else if (swipeChanges(
            from.dx,
            size.width,
            android: Platform.isAndroid,
          ) ==
          'volume') {
        dragging = 'volume';
        volumeSteps = 0;
      } else {
        dragging = 'light';
        dragBase = light;
      }
    }
    final upright = -moved.dy / (size.height * 0.75);
    switch (dragging) {
      case 'seek':
        if (noSeek) return flash('This stream can’t skip ahead');
        final end = player.state.duration.inMilliseconds / 1000;
        var to = dragBase + moved.dx / size.width * _swipeSeconds;
        to = to < 0 ? 0 : (end > 0 && to > end ? end : to);
        dragTo = Duration(milliseconds: (to * 1000).round());
        showGhost(
          dragTo!,
          Duration(milliseconds: ((to - dragBase) * 1000).round()),
        );
      case 'volume':
        // A step for each twentieth of the way, as the keys step: the player's own volume up
        // to 200% first, then the device's (volume_boost.dart).
        final want = (upright / volumeStep).truncate();
        while (volumeSteps < want) {
          nudgeVolume(volumeStep);
          volumeSteps++;
        }
        while (volumeSteps > want) {
          nudgeVolume(-volumeStep);
          volumeSteps--;
        }
      case 'light':
        final level =
            ((dragBase + upright).clamp(0.01, 1.0) * 100).round() / 100;
        if (level == light) return;
        light = level;
        lightSet = true;
        _carriedLight = level;
        sendLight();
        flash('Brightness ${(level * 100).round()}%');
    }
  }

  // A swipe's brightness goes to the phone at most ten times a second (each is a call to Android
  // and a window update), the last one always.
  DateTime _lightSent = DateTime(2000);
  Timer? _lightLater;

  void sendLight() {
    final wait =
        const Duration(milliseconds: 100) -
        DateTime.now().difference(_lightSent);
    if (wait <= Duration.zero) {
      _lightLater?.cancel();
      _lightLater = null;
      _lightSent = DateTime.now();
      unawaited(AndroidHost.setBrightness(light));
      return;
    }
    _lightLater ??= Timer(wait, () {
      _lightLater = null;
      if (mounted && lightSet) sendLight();
    });
  }

  void onDragEnd() {
    final to = dragTo;
    if (dragging == 'seek' && to != null) {
      seekTo(to, say: false);
      hideGhost();
    }
    dragFrom = null;
    dragging = '';
    dragTo = null;
  }

  // The list is asked for while the engine starts, so neither waits on the other: one asked for
  // ahead (streams_ahead.dart) when there's one still fresh, or a new one now.
  Future<void> begin() async {
    // Play: the wait to the first frame counts from here (startClock, health's steps).
    startClock
      ..reset()
      ..start();
    health.begin();
    final m = movie;
    final ahead = m == null ? null : StreamsAhead.take(m.slug, ep);
    final early = ahead ?? (m == null ? null : s.findStreams(app.api, m, ep));
    // The window may be on another monitor since the last film: HDR or not, for the ranking
    // (awaited there). The engine's settings and, on Android, its picture are set up alongside
    // the asking and ranking, and awaited only as a copy is handed to it (load): they took up to
    // half a second before anything else began.
    screenChecked = ScreenHdr.check();
    engineReady = engine.start();
    // A failure is met where it's awaited; one never awaited (nothing to play) isn't an error.
    unawaited(engineReady.catchError((Object _) {}));
    unawaited(screenChecked.catchError((Object _) {}));
    if (opened != null) {
      await engineReady;
      return playOpened();
    }
    await ask(early: early, earlyAhead: ahead != null);
  }

  Future<void> engineReady = Future.value();
  Future<void> screenChecked = Future.value();

  // An opened file: the one copy, played as a copy on this device is, with no add-ons asked.
  void playOpened() {
    final file = opened;
    if (file == null || !mounted) return;
    setState(() {
      answer = s.StreamAnswer(streams: [s.Stream(file.stream)]);
      order = answer!.streams;
      at = 0;
    });
    unawaited(load());
  }

  // Opening a stream clears its subtitles, so they go on once it's playing: the one in use, or
  // the last language chosen.
  // A track inside the file belongs to its copy: another copy numbers its tracks its own way, so
  // after a switch the same language is looked for instead.
  // English until another language is chosen, and nothing after Off. A track inside the file in
  // that language comes first, as it's made for this copy and stays in sync.
  //
  // Only a track in the file with every line as text is taken before an add-on's: a picture
  // subtitle (Blu-ray's PGS, a DVD's) has no text for the player to draw, and a "forced" one
  // only a few lines (signs, songs, another language), so either showed nothing at the start
  // until subtitles were turned off and on again, which took the add-on's. They come last, and
  // a picture one is drawn by mpv itself ([pick]).
  // Subtitles start off with every film, whatever was chosen before (asked 16 Dec): only one
  // chosen in this film is put back, in its language, after a move to another copy.
  void restoreSubtitles() {
    final current = chosen;
    final language = current == null ? '' : current.lang;
    var wanted = chosen;
    if (wanted != null &&
        wanted.id.startsWith('track:') &&
        chosenIn != stream?.url) {
      wanted = fileTrackIn(language, full: true);
      setState(() => chosen = null);
    }
    var standing = false;
    if (wanted == null && language.isNotEmpty) {
      wanted =
          fileTrackIn(language, full: true) ??
          groups
              .where((g) => sameLanguage(g.lang, language))
              .firstOrNull
              ?.items
              .firstOrNull;
      if (wanted == null) {
        wanted = fileTrackIn(language, full: false);
        standing = wanted != null;
      }
    }
    standIn = standing ? wanted?.id : null;
    if (wanted != null) unawaited(pick(wanted));
  }

  // A picture or forced track in the file, taken at the start only for want of anything better
  // in the language: once the add-ons' subtitles arrive, the choice is made again.
  String? standIn;

  // The file's own track in [language], as one of [embedded]: with every line as text when
  // [full], or any.
  s.Subtitle? fileTrackIn(String language, {required bool full}) {
    if (language.isEmpty) return null;
    final same = fileTracks
        .where(
          (t) =>
              sameLanguage(t.language ?? '', language) &&
              (!full || wholeTextTrack(t)),
        )
        .firstOrNull;
    return same == null
        ? null
        : embedded.where((e) => e.id == 'track:${same.id}').firstOrNull;
  }

  // The subtitle C turns on, as the film's start would put it back: a track in the file in the
  // language last chosen with every line as text first, as it's made for this copy, then
  // streams.dart's choice.
  s.Subtitle? get toTurnOn {
    final language = prefs.get<String>('subLang');
    return fileTrackIn(language, full: true) ??
        s.subtitlesToTurnOn(groups, language);
  }

  // Subtitle formats that are pictures, not text: mpv's names for them.
  static const _pictureCodecs = {
    'hdmv_pgs_subtitle',
    'dvd_subtitle',
    'dvb_subtitle',
    'xsub',
    'pgssub',
    'dvdsub',
    'dvbsub',
  };

  static bool pictureTrack(SubtitleTrack t) =>
      _pictureCodecs.contains((t.codec ?? '').toLowerCase());

  // A track in the file with every line as text: not pictures, and not named as forced, signs or
  // songs.
  static bool wholeTextTrack(SubtitleTrack t) =>
      !pictureTrack(t) &&
      !RegExp(
        r'\b(forced|signs?|songs?)\b',
        caseSensitive: false,
      ).hasMatch(t.title ?? '');

  // A styled text track (ASS or SSA, as most anime's are): its fonts, colours, signs and placing
  // are lost as plain text, so on a computer mpv draws it itself (libass, with the computer's
  // fonts). Not yet on a phone or TV, whose mpv has no fonts of its own to find.
  static bool styledTrack(SubtitleTrack t) =>
      onComputer &&
      const {'ass', 'ssa'}.contains((t.codec ?? '').toLowerCase());

  // Whether mpv draws the subtitle chosen (a picture track, or a styled one on a computer), and
  // the player's own text is left out.
  bool get mpvDrawsChosen {
    final id = chosen?.id;
    if (id == null || !id.startsWith('track:')) return false;
    final track = player.state.tracks.subtitle
        .where((t) => t.id == id.substring(6))
        .firstOrNull;
    return track != null && (pictureTrack(track) || styledTrack(track));
  }

  // The player draws subtitles from their text; mpv draws them itself only for a picture
  // subtitle, which has none, and a styled one on a computer (styledTrack), at the size chosen.
  Future<void> mpvDrawsSubtitles(bool on) async {
    if (on) await scaleMpvSubtitles();
    await engine.set('sub-visibility', on ? 'yes' : 'no');
  }

  // The size of the subtitles mpv draws, and where. They're drawn on the picture, so a pinch
  // that zooms in (to [zoom]) made them larger and cut them off below the screen: they're drawn
  // smaller and higher by as much, to show at their size, just inside the screen's bottom.
  Future<void> scaleMpvSubtitles() async {
    final z = max(1.0, zoom.value);
    await engine.set('sub-scale', '${prefs.number('subSize') / 100 / z}');
    await engine.set('sub-pos', '${(50 + 50 / z).round()}');
  }

  // Subtitles' "Show subtitles" switch. On brings back the language last chosen (English at
  // first), or the first language there is when that one isn't offered.
  void setSubtitles(bool on) {
    if (!on) {
      unawaited(pick(null));
      return;
    }
    setSubtitlesOn(true);
    restoreSubtitles();
    if (chosen != null) return;
    final first = groups.firstOrNull?.items.firstOrNull;
    if (first == null) return flash('No subtitles were found for this stream');
    unawaited(pick(first));
  }

  // "en", "eng" and "English" are one language; files and add-ons write it in any of these.
  static bool sameLanguage(String a, String b) {
    final x = a.trim().toLowerCase(), y = b.trim().toLowerCase();
    if (x.isEmpty ||
        y.isEmpty ||
        x == 'file' ||
        x == 'own' ||
        y == 'file' ||
        y == 'own') {
      return false;
    }
    return x == y || x.startsWith(y) || y.startsWith(x);
  }

  // [early]: the list already asked for (begin); [earlyAhead], whether it was asked ahead, so a
  // failure there is asked again.
  Future<void> ask({
    Future<s.StreamAnswer>? early,
    bool earlyAhead = false,
  }) async {
    final m = movie;
    if (m == null) return;
    // The add-ons' subtitles are asked for beside the list, which doesn't wait for them.
    final subtitles = findSubtitles(app.api, m, ep);
    // A list asked for ahead (streams_ahead.dart), when there's one still fresh.
    final ahead = early ?? StreamsAhead.take(m.slug, ep);
    final wasAhead = early != null ? earlyAhead : ahead != null;
    var found = ahead == null
        ? await s.findStreams(app.api, m, ep)
        : await ahead;
    if (wasAhead && found.error) found = await s.findStreams(app.api, m, ep);
    if (!mounted) return;
    // A copy on this device plays first, and plays without the internet.
    final local = app.downloads.copyOf(saveAs);
    if (local != null) {
      found = s.StreamAnswer(
        streams: [
          s.Stream({
            'url': local.file,
            'audio': ?local.audio,
            'kind': 'file',
            'addon': 'This device',
            'name': 'Downloaded',
          }),
          ...found.streams,
        ],
        // The subtitles saved with the download come first, so it plays with them offline.
        subtitles: [...local.savedSubtitles, ...found.subtitles],
        pending: found.pending,
      );
    }
    await Decoders.load();
    await screenChecked;
    if (!mounted) return;
    // In order by each copy's whole score (best_copies.dart): its name, its test, its host.
    final weighing = Weighing.here(widget.slug, ep, viewing: viewing);
    var ranked = s.playOrder(
      found.streams,
      params['pick'],
      params['binge'],
      viewing: viewing,
      weigh: weighing.score,
    );
    // Unless a copy was picked, the film starts on the copy that played this title through
    // lately, or the best one tested and found good; failing those, the one Auto would choose:
    // the sharpest the measured speed carries (autoStart, as 1.0.18). With no speed known yet,
    // a light copy (720p where there's one: Weighing.lightStart), which starts quickly on any
    // line; Auto then moves up as it plays (adapt). The ranking above orders the rest.
    health.step('list');
    listIn ??= startClock.elapsed;
    if (params['pick'] == null) {
      final start =
          weighing.startOn(ranked, binge: params['binge']) ??
          autoStart(ranked, weighing);
      if (start != null) {
        ranked = [start, ...ranked.where((x) => x != start)];
      } else {
        final light = weighing
            .lightStart(ranked, binge: params['binge'])
            .where((x) => decodes?.call(StreamInfo.of(x)) ?? true)
            .toList();
        ranked = [...light, ...ranked.where((x) => !light.contains(x))];
      }
      // Copies on hosts that failed twice in a row lately go after the rest.
      ranked = app.hosts.order(ranked, (x) => x.url);
      // Torrents lightest first, after a copy chosen to start on (lighterTorrents).
      final keep = start == null ? 0 : 1;
      ranked = [
        ...ranked.take(keep),
        ...lighterTorrents(
          ranked.skip(keep).toList(),
          speed: viewing.speed,
          minutes: viewing.minutes,
        ),
      ];
    }
    // The downloaded copy stays first whatever the ranking thinks of it, unless another stream
    // was picked by hand.
    if (local != null && params['pick'] == null) {
      final mine = ranked.where((x) => x.url == local.file).toList();
      ranked = [...mine, ...ranked.where((x) => x.url != local.file)];
    }
    // Nothing known yet of the copies Play would start on: the best few race (raceStart).
    if (params['pick'] == null && local == null) {
      ranked = await raceStart(ranked, weighing: weighing);
    }
    if (!mounted) return;
    listIn ??= startClock.elapsed;
    setState(() {
      answer = found;
      order = ranked;
      at = 0;
    });
    lastAsked = DateTime.now();
    checkAll();
    unawaited(load());
    unawaited(askMore());
    // Copies not tested before Play are tested once the film is under way (onStarted): a test
    // beside the opening would share its line.
    // The subtitles join the list when they come; once the film is playing with none chosen,
    // the language last chosen goes on as it would have at the start.
    final listed = found;
    unawaited(
      subtitles.then((more) {
        if (!mounted || more.isEmpty || !identical(answer, listed)) return;
        setState(() => answer = withSubtitles(listed, more));
        fetchSubtitlesAhead();
        if (!started) return;
        // A picture or forced track taken at the start for want of better: chosen again now.
        final stood = chosen != null && chosen!.id == standIn;
        if (chosen != null && !stood) return;
        if (!stood && subtitlesAsked) return toggleSubtitles();
        if (stood) setState(() => chosen = null);
        restoreSubtitles();
        unawaited(primeSubtitles());
      }),
    );
  }

  // Play pressed with nothing known of the copies it would start on (none tested before Play):
  // the best two or three (two where data costs) are asked, a quarter second apart, and the first
  // to answer well plays (tester.dart's race). Their answers count as their checks. The best-ranked
  // web file is asked through the fast lane, as it would open: when it wins, its connection and
  // first part are the ones it plays from; when it doesn't, it's let go. The others are asked for
  // a small read (64 KB). Gives the order with the winner first, or as it was. As
  // 1.0.18 did: few copies, no reads beyond the host's answer, and no waiting on a better one.
  Future<List<s.Stream>> raceStart(
    List<s.Stream> ranked, {
    Weighing? weighing,
  }) async {
    final first = ranked.firstOrNull;
    if (first == null || app.offline.value || !Tester.testable(first))
      return ranked;
    if (app.tester.of(first.url)?.alive == true) return ranked;
    // Never two from one source (raceTop). One an add-on marks as not on its debrid service yet
    // is only opened when it's chosen: a read would have the service fetch it into the account.
    final top = raceTop(
      ranked,
      meteredNow() ? 2 : 3,
      (x) =>
          Tester.testable(x) &&
          !app.tester.knownDead(x.url) &&
          (x == first || !Tester.uncached(x)),
    );
    if (top.length < 2) return ranked;
    // The lane's addresses of the files raced, and, once the race is over, the copy kept.
    final opened = <String, String>{};
    var over = false;
    String? kept;
    final resume = resumeFraction;
    Future<Verdict> look(s.Stream x) async {
      // Only the best-ranked web file through the lane, as it would open; the others, and lists,
      // a small read of their own. Opened through the lane, each would start fetching the film
      // and hold back the winner's start (a fast host's first picture at 3.5 s rather than 0.7 s
      // in lane_start_test).
      if (x != first ||
          x.kind != 'file' ||
          !x.url.startsWith('http') ||
          x.live) {
        // On a debrid account, counted with the lane's connections (roomFor), so the race never
        // takes the account past its most.
        final got = await roomFor(x.url, 1, wait: const Duration(seconds: 4));
        if (got == null) return Verdict(at: DateTime.now());
        try {
          return await quickRead(x, bytes: 64 * 1024);
        } finally {
          roomBack(x.url, got);
        }
      }
      // [need] only for an address whose landing isn't known yet (a resolver, which may land on
      // a debrid account): it then opens in order, within the account's few connections. A host
      // known to be a plain one opens in parallel, as in 1.0.18: in order, a fast host's first
      // picture came at 3.5 s rather than 0.7 s in lane_start_test.
      final unknown = checkKey(x.url)?.startsWith('?') ?? false;
      final lane = await Lane.shared.open(
        x.url,
        x.headers,
        // Only a check from a moment ago: with a size known the lane asks the host nothing, and
        // an older one (kept up to 10 minutes) let a link dead since win the race unasked.
        known: s.laneKnows(freshAnswer(x)),
        resume: resume,
        need: unknown
            ? needFor(StreamInfo.of(x), viewing.minutes)?.round()
            : null,
      );
      final tookIt = lane.address != x.url;
      if (tookIt) {
        // Over already, and not the copy playing: let go at once.
        if (over && kept != x.url) {
          Lane.shared.discard(lane.address);
        } else {
          opened[x.url] = lane.address;
        }
      }
      final heard = lane.heard;
      if (heard != null) return Verdict.fromAnswer(heard, at: DateTime.now());
      return Verdict(at: DateTime.now(), alive: tookIt ? true : null);
    }

    // A short clip in the film's place (placeholder) never wins: it's an add-on saying no.
    Future<Verdict> sized(s.Stream x) async {
      final v = await look(x);
      if (!placeholder(v.bytes, StreamInfo.of(x).bytes)) return v;
      return Verdict(at: DateTime.now(), alive: false, answer: v.answer);
    }

    final winner = await race(
      top,
      sized,
      found: (x, v) {
        if (!identical(v, app.tester.of(x.url))) app.tester.raced(x, v);
        final a = v.answer;
        if (a != null) heardFrom[x.url] = a;
        final alive = v.alive;
        if (alive == null || !mounted) return;
        checks[x.url] ??= Future<bool?>.value(alive);
        if (answer == null) {
          answered[x.url] = alive;
        } else {
          setState(() => answered[x.url] = alive);
        }
      },
    );
    over = true;
    kept = (winner ?? ranked.first).url;
    for (final e in opened.entries) {
      if (e.key != kept) Lane.shared.discard(e.value);
    }
    health.step('race');
    raceIn ??= startClock.elapsed;
    if (winner == null) return ranked;
    return [winner, ...ranked.where((x) => x != winner)];
  }

  // Every copy is queued for a check as soon as the list arrives (a first byte each); only those
  // that matter run ([_nextChecks]).

  final _checkQueue = <(s.Stream, Completer<bool?>)>[];
  int _checking = 0;

  void checkAll() {
    for (final stream in order) {
      if (checks.containsKey(stream.url)) continue;
      final done = Completer<bool?>();
      final check = checks[stream.url] = done.future;
      _checkQueue.add((stream, done));
      unawaited(
        check.then((alive) {
          if (!mounted) return;
          setState(() => answered[stream.url] = alive);
          // The film opened without waiting for this check, and the host turned out not to be
          // there: on to the next copy now, rather than after the stall's wait.
          if (alive == false &&
              !started &&
              this.stream?.url == stream.url &&
              opening) {
            skipStream('The host isn’t answering');
          }
        }),
      );
    }
    _nextChecks();
  }

  // Only the checks that matter run: once the film shows, the copies Auto could step up to
  // ([stepUpCopies]), [_upAtOnce] at a time. None before: a check of the copy opening, or of
  // another on its host or debrid account, takes the connections its start needs (a first
  // picture 3 s later in lane_start_test). A copy that won't open shows itself by not starting. Every other copy waits, unchecked, and can still be chosen from the Quality list: on a
  // slower line, checking them all would share it with the film. Asked again every few seconds
  // ([adapt]), as the speed and the copy playing change. One check at a time on a debrid account
  // (tester.dart's nextCheck): the service counts every connection to it, the film's own too, and
  // bans an account that opens too many. The checks go through the fast lane, which counts them
  // with the films' connections (FastLane.check).
  void _nextChecks() {
    final up = {for (final x in stepUpCopies()) x.url};
    bool wanted(s.Stream x) => up.contains(x.url);
    while (_checking < _upAtOnce) {
      final jobs = [
        for (final (k, j) in _checkQueue.indexed)
          if (wanted(j.$1)) k,
      ];
      if (jobs.isEmpty) return;
      final i = nextCheck([
        for (final k in jobs) _checkQueue[k].$1.url,
      ], _checkingOn);
      if (i == null) return;
      _runCheck(_checkQueue.removeAt(jobs[i]));
    }
  }

  static const _upAtOnce = 3;

  // Copies being checked now (the Quality list leaves them out until they answer).
  final checkingNow = <String>{};

  // The copies Auto could move up to from the one playing (stream_info.dart's upCopies): sharper,
  // in its sound language, that this device decodes, and whose bitrate the speed this film
  // actually comes at (else the connection's measured speed) carries without pausing, sharpest
  // first. None before the first picture, with Auto off, a torrent playing, or no speed known.
  List<s.Stream> stepUpCopies() {
    final current = stream, minutes = viewing.minutes;
    if (!pictureShown ||
        !autoQuality ||
        current == null ||
        current.kind == 'torrent')
      return [];
    final speed = climbSpeed(arriving: arriving, line: app.netSpeed.value);
    if (speed <= 0 || minutes == null || minutes <= 0) return [];
    final playing = StreamInfo.of(current);
    final language = playing.languages;
    final web = [
      for (final x in order)
        if (x.kind != 'torrent' &&
            x.addon != 'This device' &&
            !broken.contains(x.url))
          if (StreamInfo.of(x) case final info
              when (decodes?.call(info) ?? true) &&
                  (language.isEmpty ||
                      info.languages.isEmpty ||
                      info.multiAudio ||
                      info.languages.intersection(language).isNotEmpty))
            (x, info),
    ];
    final available = [for (final c in web)
      if (fetchableAhead(c.$1) && !notReadyNow(c.$1.url)) c];
    final fitting = upCopies(available, playing, speed: speed, minutes: minutes,
      most: sharpest, measuredNeed: (x) => app.tester.of(x.url)?.need);
    // Explore at most two unknown sharper candidates when playback has spare buffer.
    // This breaks the loop where an unmeasured source cannot be tested because the current
    // source is slow. Metered links and Data Saver keep the original bounded behavior.
    if (loadedAhead < 15 || meteredNow() || dataSaverNow()) return fitting;
    final explore = available.where((c) =>
      (c.$2.height ?? 0) > (playing.height ?? 0) &&
      (sharpest == null || c.$2.height! <= sharpest!) &&
      app.tester.of(c.$1.url)?.speed == null && !fitting.contains(c.$1)).toList()
      ..sort((a,b) => (b.$2.height ?? 0).compareTo(a.$2.height ?? 0));
    return [...fitting, ...explore.take(maximumQuality ? 2 : 1).map((c) => c.$1)];
  }

  // Checks under way on each debrid account, or address whose links' landing isn't known yet.
  final _checkingOn = <String, int>{};

  void _runCheck((s.Stream, Completer<bool?>) job) {
    _checking++;
    checkingNow.add(job.$1.url);
    final account = checkKey(job.$1.url);
    if (account != null) _checkingOn[account] = (_checkingOn[account] ?? 0) + 1;
    unawaited(
      checkOne(job.$1)
          .then(job.$2.complete, onError: (Object _) => job.$2.complete(null))
          .whenComplete(() {
            _checking--;
            checkingNow.remove(job.$1.url);
            if (account != null)
              _checkingOn[account] = _checkingOn[account]! - 1;
            if (mounted) _nextChecks();
          }),
    );
  }

  // The check of [x], started now if it's waiting its turn, or started if there's none.
  Future<bool?> checkNow(s.Stream x) {
    final waiting = _checkQueue.indexWhere((j) => j.$1.url == x.url);
    if (waiting >= 0) _runCheck(_checkQueue.removeAt(waiting));
    return checks[x.url] ??= checkOne(x);
  }

  // A copy's check, its host's answer kept and remembered for the host.
  Future<bool?> checkOne(s.Stream x) => s.checkStream(
    x,
    ask: (uri, headers, limit) =>
        Lane.shared.check(uri.toString(), headers, limit: limit),
    heard: (a) {
      heardFrom[x.url] = a;
      app.hosts.heard(x.url, a);
      app.tester.answered(x.url, a, kind: x.kind);
    },
  );

  // A copy is opening, not yet playing.
  bool opening = false;
  // The lane's address of the copy opening, until the engine is given it.
  String? pendingLane;

  Future<void> load() async {
    stall?.cancel();
    torrentTimer?.cancel();
    torrentWatch = null;
    final run = ++loads;
    Engine? standbyEngine;
    void armStall(Duration wait) {
      stall?.cancel();
      stall = Timer(wait, () {
        if (run != loads || !mounted || started) return;
        final pending = standbyEngine;
        if (pending != null) {
          standbyEngine = null;
          unawaited(pending.dispose());
        }
        skipStream('It took too long to start');
      });
    }

    _errors.clear();
    _torrentWhy = null;
    // What the copy playing had, put back if the one opened beside it doesn't play (stayOn).
    _before = (
      address: handedAddress,
      headers: handedHeaders,
      lane: throughLane,
      laneBefore: laneBefore,
      laneSince: laneSince,
    );
    // A copy taking over from one that played: that one plays on while this one opens.
    final switching = playedOnce, wasNoSeek = noSeek;
    switchingCopy = switching;
    // Waiting on the copy before says nothing about this one; how it played goes to its host.
    waitingSince = null;
    _prioritizePlayback(false);
    waits.clear();
    throughLane = false;
    feedHealth();
    health.opening();
    // The line over the timeline speaks of this copy only: from when it takes over, as the one
    // before plays on while it opens.
    if (!switching) {
      loadedAhead = 0;
      neededSpeed = null;
    }
    setState(() {
      started = false;
      noSeek = false;
    });
    opening = false;
    while (stream != null) {
      final current = stream!;
      // A copy found to be one the player can't show (a protected stream) isn't tried, nor one
      // that already failed in this player.
      if (!current.playsHere || broken.contains(current.url)) {
        passOver(current);
        continue;
      }
      // After a copy failed to start, the next web copies are asked at once (screenNext), and
      // this one opens only once its own read says the host is there.
      if (screenAhead && !switching) {
        screenNext();
        final screen = _screens[current.url];
        if (screen != null) {
          final v = await screen.timeout(
            _screenWait,
            onTimeout: () => Verdict(at: DateTime.now()),
          );
          if (run != loads || !mounted) return;
          if (v.alive == false) {
            notePassedOver(current, 'The host isn’t answering');
            passOver(current);
            continue;
          }
        }
      }
      // A copy found dead in the last few minutes (by its check, a test, or a torrent no one
      // shares) is passed over at once; one found to answer opens at once, with no check of its
      // own (the fast lane's opening request is its check).
      final known = app.tester.of(current.url);
      if (known?.dead ?? false) {
        notePassedOver(current, 'A check found it gone');
        passOver(current);
        continue;
      }
      // A torrent asked after while the one before opened, and no one shares it.
      if (current.kind == 'torrent' && nobodyShares(current)) {
        notePassedOver(current, 'No one is sharing the torrent');
        passOver(current);
        continue;
      }
      if (known?.alive == true) break;
      // A web file goes to the fast lane, whose first request is its check (load() below):
      // nothing waits on a separate one.
      if (current.kind == 'file' &&
          current.url.startsWith('http') &&
          !current.live)
        break;
      final check = checkNow(current);
      // A host in trouble lately is heard out; any other opens after a quick look, the check
      // going on beside it, so a slow answer doesn't hold the film up.
      final alive = app.hosts.troubled(current.url)
          ? await check
          : await check.timeout(_quickLook, onTimeout: () => null);
      if (run != loads || !mounted) return;
      if (alive != false) break;
      passOver(current);
    }
    final current = stream;
    if (current == null) return;
    final switchClock = Stopwatch()..start();
    final info = StreamInfo.of(current);
    final standby =
        switching &&
        await twoPlayers(height: info.height)
            .timeout(_switchStalledSlow, onTimeout: () => false);
    if (run != loads || !mounted) return;
    final switchLimit = current.kind == 'torrent' || standby
        ? _switchStalledSlow
        : _switchStalled;
    Duration remainingSwitchWait() {
      final remaining = switchLimit - switchClock.elapsed;
      return remaining > Duration.zero ? remaining : Duration.zero;
    }

    if (switching) {
      armStall(remainingSwitchWait());
    }
    var address = current.url;
    // Moving off a torrent to another kind of copy: the helper stops fetching and sharing the
    // one before (opening another torrent lets it go by itself). Mid-film, once this one has
    // taken over: the one before plays on until then.
    if (current.kind != 'torrent' && !switching) stopTorrent();
    if (current.kind == 'torrent') {
      final helper = await Torrents.shared;
      // The film's length lets the helper size how far ahead it reads.
      final minutes = viewing.minutes;
      final Future<TorrentOpen?>? opening = helper?.tryOpen(
        current.url,
        file: current.fileIdx,
        minutes: minutes,
        // Where it resumes comes with its start and end. Mid-film, where the film is now, the
        // copy before having played on since the switch began.
        at: switching ? player.state.position : startAt,
      );
      // The next torrents in line are asked after meanwhile, so one no one shares is passed
      // over at once, and the helper has the next one's description ready (peekTorrentsAhead).
      if (helper != null && !switching) peekTorrentsAhead(current, helper);
      // With a web copy that answered still to try, a torrent gets [_torrentOpensIn] to open,
      // not the helper's own minute and more (40 s and more a torrent in the start log, one
      // after another); with another torrent still to try, [_torrentOpensBeside]. One that
      // opens later all the same is let go.
      final webLeft = order
          .skip(at + 1)
          .any(
            (x) =>
                x.kind != 'torrent' &&
                !broken.contains(x.url) &&
                answered[x.url] != false,
          );
      final torrentLeft = order
          .skip(at + 1)
          .any(
            (x) =>
                x.kind == 'torrent' &&
                !broken.contains(x.url) &&
                !nobodyShares(x),
          );
      final limit = webLeft
          ? _torrentOpensIn
          : torrentLeft
          ? _torrentOpensBeside
          : null;
      final result = opening == null
          ? null
          : limit == null
          ? await opening
          : await opening.timeout(
              limit,
              onTimeout: () {
                _torrentWhy = 'not open after ${limit.inSeconds} s';
                unawaited(
                  opening
                      .then((late) {
                        final address = late?.address;
                        if (address != null && helper != null)
                          return helper.stopPlaying(address);
                      })
                      .catchError((Object _) {}),
                );
                return null;
              },
            );
      final opened = result?.address;
      if (result != null && opened == null) {
        _torrentWhy = result.lasting
            ? 'gone, or not from an approved source'
            : result.tooSlow
            ? 'too slow to describe or start'
            : 'the helper didn’t open it';
      } else if (opening == null) {
        _torrentWhy = 'the torrent helper isn’t running';
      }
      if (run != loads || !mounted) {
        // Opened for a load no longer wanted: the helper stops fetching and sharing it, unless
        // the copy wanted now is this same torrent (its own load has it).
        if (opened != null &&
            helper != null &&
            (!mounted || stream?.url != current.url)) {
          unawaited(helper.stopPlaying(opened).catchError((Object _) {}));
        }
        return;
      }
      if (opened == null) return skipStream('The torrent wouldn’t open');
      address = opened;
      torrentPlaying = opened;
      watchTorrent(helper!, opened, run);
      // The player starts once the film's start and end are here and it arrives fast enough
      // to keep up, or after 20 s whatever it's like (TorrentWatch.untilReady).
      await torrentWatch?.untilReady(
        () => helper.health(opened, minutes: minutes),
        still: () => run == loads && mounted,
      );
      if (run != loads || !mounted) return;
    } else if (current.kind == 'archive') {
      // A stored RAR or ZIP plays through mpv's archive://, when this engine has it; one whose
      // film is compressed can't be read from any point, so it needs downloading first.
      final head = await s.readHead(address, current.headers);
      final hasArchive = (await engine.read('protocol-list'))
          .split(',')
          .contains('archive');
      if (run != loads || !mounted) return;
      if (!hasArchive || head == null || s.storedArchive(head) != true) {
        return skipStream('It needs downloading before it can play');
      }
      address = s.archiveAddress(address, current.filename);
    }
    // A web file comes through the fast lane, several parts at once, when its host allows. At
    // full speed on Wi-Fi; on a phone's mobile data only when chosen in Settings; never under
    // Data Saver, which also stops it loading ahead while paused.
    // A Wi-Fi that costs data (a phone's hotspot, one Android calls metered) counts as mobile data.
    Lane.shared.follow(
      Listenable.merge([app.downloads, prefs, dataSaverOn, network]),
      () => laneRules(
        wifi: app.downloads.onWifi && !meteredNow(),
        mobileFull: prefs.get<bool>('mobileFull') && !dataSaverNow(),
      ),
    );
    var headers = current.headers;
    // A live stream plays directly: there's nothing to fetch ahead of its live edge.
    if (current.kind == 'file' && address.startsWith('http') && !current.live) {
      // Other add-ons offering the same file lend their hosts: parts come from all of them.
      final same = sameStream(current, StreamInfo.of(current));
      final mirrors = [
        for (final x in order)
          if (x != current &&
              x.kind == 'file' &&
              x.url.startsWith('http') &&
              !broken.contains(x.url) &&
              answered[x.url] != false &&
              sameStream(x, StreamInfo.of(x)) == same)
            (url: x.url, headers: x.headers),
      ];
      opening = true;
      // Not mid-film: a copy left before this one (it wouldn't start) stops fetching now, rather
      // than sharing the line, and a host's few connections, with this one's opening.
      if (!switching) {
        for (final left in {handedAddress, pendingLane}) {
          if (left != null && left != current.url) Lane.shared.discard(left);
        }
      }
      // One request opens the copy and checks it: the lane asks for its first part, and the
      // answer says whether it's there, its size and whether it sends parts.
      final lane = await Lane.shared.open(
        address,
        headers,
        mirrors: mirrors,
        known: s.laneKnows(freshAnswer(current)),
        // Where the film resumes, so that stretch comes with the start.
        resume: resumeFraction,
        // What the copy needs a second: a host too slow for it opens in order (FastLane).
        need: needFor(StreamInfo.of(current), viewing.minutes)?.round(),
      );
      final fast = lane.address;
      final heard = lane.heard;
      if (run == loads) {
        health.step('lane');
        laneIn ??= startClock.elapsed;
      }
      if (heard != null) {
        heardFrom[current.url] = heard;
        app.hosts.heard(current.url, heard);
        app.tester.answered(current.url, heard);
      }
      if (run != loads || !mounted) {
        // Another copy, or none, is wanted now: this one's parts are let go.
        Lane.shared.discard(fast);
        return;
      }
      // Clearly not there (gone, a web page instead of a film, or no answer at all in the lane's
      // time): the next copy, rather than the player waiting out the same silence again.
      if (fast == address &&
          heard != null &&
          (heard.gone || heard.html || heard.timedOut)) {
        answered[current.url] = false;
        return skipStream('The host isn’t answering');
      }
      // A short clip where the film should be: the add-on's way of saying the link won't play.
      if (heard != null &&
          placeholder(heard.total, StreamInfo.of(current).bytes)) {
        answered[current.url] = false;
        if (fast != address) Lane.shared.discard(fast);
        return skipStream('It sent a short clip, not the film');
      }
      if (fast != address) {
        address = fast;
        headers = const {};
        throughLane = true;
        laneBefore = Lane.shared.received;
        laneSince = DateTime.now();
      }
    } else if ((current.kind == 'hls' || current.kind == 'dash') &&
        address.startsWith('http')) {
      // An HLS stream too, and a DASH one made into HLS: one picture (for this connection and
      // screen) and one sound track offered, segments several at once and well ahead (a live
      // stream from its live edge, only a segment or two ahead). One the lane can't vouch for
      // plays directly.
      opening = true;
      final speed = app.netSpeed.value;
      final fast = await Lane.shared.wrapHls(
        address,
        headers,
        hint: StreamHint(
          bitsPerSecond: speed == null ? null : (speed * 8).round(),
          // Maximum quality can exceed the screen; Data Saver still wins.
          height: maximumQuality && !dataSaverNow() ? null : viewing.screen,
          languages: prefs.trackLanguages,
          start: startAt,
        ),
      );
      if (run != loads || !mounted) {
        Lane.shared.discard(fast);
        return;
      }
      if (fast != address) {
        address = fast;
        headers = const {};
        throughLane = true;
        laneBefore = Lane.shared.received;
        laneSince = DateTime.now();
      }
    }
    opening = true;
    // One film at a time: parts kept for any other copy are let go; mid-film, once this one has
    // taken over, as the one before plays on from its own until then.
    if (throughLane) pendingLane = address;
    if (!switching) Lane.shared.keepOnly(address);
    if (!switching) {
      armStall(
        current.kind == 'torrent'
            ? _torrentStalled
            : elsewhereToGo
            ? _stalledWithOthers
            : _stalled,
      );
    }
    // A slow start isn't waited out when a tested copy is faster (switchIfSlow). Not mid-film:
    // the copy before plays on meanwhile, and the one taking over has been proven already.
    if (!switching) Timer(slowStart, () => switchIfSlow(run));
    // Still no picture a few seconds on, and slower than the film needs: other hosts are asked
    // (raceSlowHost).
    if (!switching) Timer(_slowHostAfter, () => unawaited(raceSlowHost(run)));
    // A new copy opens with no subtitle of ours in the player, and mpv draws none of its own
    // until a picture subtitle is chosen in it ([pick]): left on after one, mpv drew the next
    // copy's default track while the menu said Off.
    inPlayer = null;
    addedTracks = const {};
    // What was heard belongs to the copy it came from: another may be another cut.
    heardSound.clear();
    // A sync the viewer asked for (meterAsked) stays asked: the new copy is listened to afresh
    // as it starts (followMeter), and the menu says so. Dropping it here, as an automatic switch
    // to another copy did, left the viewer waiting for a sync that never came.
    syncedId = null;
    beforeSync = null;
    nextSyncAt = _firstSync;
    syncNote = meterAsked
        ? 'Another copy took over. Listening again: ready after a minute'
        : '';
    // A bigger first fill when the copy comes slower than it needs: by its host's speed, or
    // mid-film what arrived of the copy before from the same host; the line's only when neither
    // is known.
    final need = needOf(current, viewing.minutes, app.tester.of(current.url));
    final comes =
        hostSpeedOf(current) ??
        (switching && arriving > 0 && sameHost(current.url, playedUrl)
            ? arriving
            : null) ??
        app.netSpeed.value;
    await engineReady;
    if (run != loads || !mounted) return;
    await engine.firstFill(slow: Engine.slowFor(need, comes));
    // The store sized for how it comes (engine.dart): in memory through the lane, which keeps
    // parts on disk itself. A live stream starts at its live edge, not a saved place.
    if (openIn == null) {
      openIn = startClock.elapsed;
      // The first frame drawn (once a player's), the moment a viewer feels the film start.
      unawaited(
        engine.video.waitUntilFirstFrameRendered.then((_) {
          if (!mounted || pictureIn != null) return;
          if (run == loads) health.pictured();
          setState(() => pictureIn = startClock.elapsed);
          logStart();
          keepStart('played');
        }),
      );
    }
    // Mid-film, the place is read again now, as the copy before played on (and may have been
    // skipped about) while this one opened, rather than the place it had as the switch began.
    // One that couldn't skip ahead keeps the later place.
    if (switching && !current.live) {
      final now = player.state.position;
      if (now > Duration.zero && (!wasNoSeek || now > startAt)) startAt = now;
    }
    // Mid-film, where two engines fit (twoPlayers), the copy taking over opens in a second one,
    // unseen and silent, while the film plays on in this one; it takes over only once it plays
    // (swapTo). Where they don't, the picture playing now is held, still, over the player while
    // the next copy opens in its place (frozen): never a black screen between them. It goes once
    // that copy's own picture moves (timeMoved).
    final into = standby ? Engine(prefs) : engine;
    if (standby) {
      standbyEngine = into;
    }
    // The copy's length, for its bitrate and so the store it gets (engine.dart's storeFor): the
    // film's as playing, as saved, or as the catalogue says.
    final playingFor = player.state.duration.inMilliseconds / 1000;
    final length = playingFor > 0
        ? playingFor
        : savedLength ??
              (viewing.minutes == null ? null : viewing.minutes! * 60.0);
    Future<void> openCopy(Engine e, {required bool beside}) => e.open(
      address,
      current.live ? Duration.zero : startAt,
      // Mid-film, to the exact moment: the keyframe before it would show seconds again.
      exact: switching,
      headers: headers,
      audio: current.audio,
      lane: throughLane,
      live: current.live,
      bytes: info.bytes,
      seconds: length,
      tenBit: info.tenBit,
      quickLook: !lookFully.contains(current.url) && quickLookFits(current),
      // Another copy asked for meanwhile (a quick skip): this one isn't opened after all.
      still: () => run == loads && mounted,
      handing: beside ? null : () => handedOver = run,
    );
    // The engine the copy opens in draws none of mpv's own subtitles until one is chosen in it
    // ([pick]): left on, mpv drew a copy's default track while the menu said Off. Opened beside
    // the film, the film's own (a picture track chosen in it) stay as they are meanwhile.
    if (standby) {
      await into.set('sub-visibility', 'no');
    } else {
      unawaited(mpvDrawsSubtitles(false));
    }
    if (standby) {
      // The switch watchdog covers setup and opening until playsOn proves a frame.
      await into.start();
      if (run != loads || !mounted) {
        unawaited(into.dispose());
        return;
      }
      await into.firstFill(slow: Engine.slowFor(need, comes));
      if (run != loads || !mounted) {
        unawaited(into.dispose());
        return;
      }
      await into.set('mute', 'yes');
      if (run != loads || !mounted) {
        unawaited(into.dispose());
        return;
      }
    }
    if (!standby && switching && run == loads) holdStill(run);
    handedAddress = address;
    handedHeaders = headers;
    await openCopy(into, beside: standby);
    var swapped = false;
    if (standby) {
      if (run != loads || !mounted) {
        unawaited(into.dispose());
        return;
      }
      final plays = await playsOn(into, run, timeout: remainingSwitchWait());
      if (!plays || run != loads || !mounted) {
        unawaited(into.dispose());
        if (address != current.url) Lane.shared.discard(address);
        if (run == loads && mounted) stayOn(current);
        return;
      }
      final processor = await decodedByProcessor(into);
      if (run != loads || !mounted) {
        unawaited(into.dispose());
        return;
      }
      // A phone whose chip wouldn't take a second film decodes it on the processor, which can't
      // keep up with it: it opens in the film's own engine instead, as on a TV, with the picture
      // held still over the switch.
      if (processor) {
        stall?.cancel();
        standbyEngine = null;
        unawaited(into.dispose());
        unawaited(mpvDrawsSubtitles(false));
        if (!current.live) {
          final now = player.state.position;
          if (now > Duration.zero) startAt = now;
        }
        armStall(_switchStalledSlow);
        holdStill(run);
        await openCopy(engine, beside: false);
      } else {
        swapped = await swapTo(into, run);
        if (swapped) standbyEngine = null;
      }
    }
    if (run != loads || !mounted) return;
    handedOver = run;
    if (swapped) unawaited(onStarted());
    health.step('mpv');
    mpvIn ??= startClock.elapsed;
    if (pendingLane == address) pendingLane = null;
    if (switching) {
      Lane.shared.keepOnly(address);
      if (current.kind != 'torrent') stopTorrent();
    }
    // The copy before has stopped now: the circle shows while this one starts (loadingShown),
    // and the health line and skip buttons that were the old copy's go until it plays.
    loadedAhead = 0;
    neededSpeed = null;
    healthRead.value++;
    if (mounted) setState(() {});
    // Stills for the timeline, on a computer, from what's already on this device. None under
    // Data Saver.
    unawaited(preview?.dispose());
    preview =
        onComputer &&
            !onTv &&
            !dataSaverNow() &&
            // A live stream has no stills to show.
            !current.live &&
            SeekPreview.fits(address)
        ? SeekPreview(address, headers)
        : null;
    await setSubtitleDelay(prefs.delayOf(delayKey));
  }

  // Development only: records what the engine is really doing, as a picture can't show it.
  Future<void> report() async {
    final wanted = Platform.environment['WATCHER_TAB'];
    if (wanted != null) setState(() => tab = wanted);
    await Future<void>.delayed(const Duration(seconds: 4));
    await readDetails(always: true);
    final state = player.state;
    await File('$shots/$portraitName-player.json').writeAsString(
      jsonEncode({
        ...details,
        'playing': state.playing,
        'position': state.position.inMilliseconds,
        'duration': state.duration.inMilliseconds,
        'width': state.width,
        'height': state.height,
        'audioTracks': audioTracks.length,
        'subtitle': state.subtitle,
        'audio-channels': await engine.read('audio-channels'),
        'audio-spdif': await engine.read('audio-spdif'),
        'volume-max': await engine.read('volume-max'),
        'af': await engine.read('af'),
        'subtitleTracks': embedded.length,
      }),
    );
    final seconds =
        int.tryParse(Platform.environment['WATCHER_SAMPLE'] ?? '') ?? 0;
    if (seconds > 0) await sample(seconds);
  }

  // Development only: once a second, what the player dropped, showed late or waited for, and
  // the app's own frames that took too long, so stutter can be told from loading.
  Future<void> sample(int seconds) async {
    final slow = <int>[];
    var frames = 0;
    void timings(List<FrameTiming> list) {
      for (final t in list) {
        frames++;
        final ms =
            max(
              t.buildDuration.inMicroseconds,
              t.rasterDuration.inMicroseconds,
            ) ~/
            1000;
        if (ms > 16) slow.add(ms);
      }
    }

    WidgetsBinding.instance.addTimingsCallback(timings);
    final rows = <Map<String, Object?>>[];
    const names = [
      'frame-drop-count',
      'decoder-frame-drop-count',
      'vo-delayed-frame-count',
      'mistimed-frame-count',
      'paused-for-cache',
      'demuxer-cache-duration',
      'cache-speed',
      'estimated-vf-fps',
      'display-fps',
      'hwdec-current',
      'current-vo',
      'video-sync',
    ];
    for (var i = 0; i < seconds && mounted; i++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      rows.add({
        't': player.state.position.inMilliseconds,
        for (final n in names) n: await engine.read(n),
      });
      // Saved after every reading, so a film that ends early still leaves what was seen.
      await File('$shots/$portraitName-sample.json').writeAsString(
        jsonEncode({
          'appFrames': frames,
          'slowAppFrames': slow.length,
          'slowest': slow.isEmpty ? 0 : slow.reduce(max),
          'lane': throughLane,
          'rows': rows,
        }),
      );
    }
    WidgetsBinding.instance.removeTimingsCallback(timings);
  }

  // A torrent is read every 2 seconds while it starts and plays: one no one is sharing, or too slow
  // for the film, is left for the next copy within half a minute instead of waiting on it. Once
  // the film plays, it's only left under Auto, and only when there's another copy to go to.
  Timer? torrentTimer;
  TorrentWatch? torrentWatch;

  void watchTorrent(Torrents helper, String address, int run) {
    final current = stream!;
    final watch = torrentWatch = TorrentWatch(
      opened: DateTime.now(),
      minutes: viewing.minutes,
    );
    var reading = false, quiet = 0;
    torrentTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
      if (run != loads || !mounted) return timer.cancel();
      if (reading) return;
      // Paused with Info closed, the helper is asked every 10 s rather than every 2.
      if (started && !playing && tab != 'info' && ++quiet % 5 != 0) return;
      reading = true;
      try {
        final h = await helper.health(address, minutes: viewing.minutes);
        if (h == null || run != loads || !mounted) return;
        final state = player.state;
        final why = watch.read(
          h,
          now: DateTime.now(),
          started: started,
          left: state.duration > Duration.zero
              ? state.duration - state.position
              : null,
        );
        arriving = h.speed.toDouble();
        // What the torrent is like goes to its verdict, so it isn't opened again in vain.
        app.tester.heard(
          current.url,
          Verdict.fromHealth(
            h,
            at: DateTime.now(),
            minutes: viewing.minutes,
            average: watch.average(DateTime.now(), const Duration(seconds: 20)),
            why: why,
          ),
        );
        if (why == null) return;
        if (started && (!autoQuality || !elsewhereToGo)) return;
        timer.cancel();
        skipStream(why);
      } finally {
        reading = false;
      }
    });
  }

  // Whether a copy after the one playing is left to try: moving on only goes forward.
  bool get elsewhereToGo =>
      order.skip(at + 1).any((x) => !broken.contains(x.url));

  // A copy has played in this player, so another opening takes over mid-film.
  bool playedOnce = false;
  // Another copy taking over mid-film: the one before plays on while it opens, with a small
  // "Switching…" rather than the loading circle over it.
  bool switchingCopy = false;

  // The loading circle while a copy opens (see loadingCircle), and after it has said its length
  // until its first picture: a slow copy can take half a minute more to draw it, and its sound
  // isn't playing yet, so the stall watch can't tell it's held (a black screen with no circle).
  bool get loadingShown =>
      !filmMoving &&
      loadingCircle(
        started: started,
        failed: failed,
        oldPlaying: oldPlaying,
        oldHeld: oldHeld,
        pictured: pictureIn != null || pictureShown,
      );

  // The copy before, still playing while another opens, has stopped moving (checkStall).
  bool oldHeld = false;

  // The copy before still playing while another opens to take over from it.
  bool get oldPlaying => switchingCopy && handedOver != loads;

  // A copy is playing: this one, or the one before while this one opens. The skip buttons and
  // the health line stay for it.
  bool get underWay => started || oldPlaying;

  Future<void> onStarted() async {
    if (!mounted || started) return;
    // The controls shown as the film opened go after the usual moment, with nothing touched: the
    // hide timer started only with the mouse, a touch or a key, so a film watched hands-off kept
    // them up for good.
    // Only as the film first starts: a copy taking over mid-film (Auto, a stall) brings nothing
    // up over a film being watched.
    if (!widget.mini && !playedOnce) reveal();
    // A clip a few minutes long where the film should be (under half its running time, and under
    // five minutes): an add-on's "link expired / not cached" video. On to the next copy.
    final current = stream,
        minutes = viewing.minutes,
        length = player.state.duration;
    if (current != null &&
        !current.live &&
        minutes != null &&
        minutes > 0 &&
        length > Duration.zero &&
        length < const Duration(minutes: 5) &&
        length.inSeconds < minutes * 60 / 2 &&
        elsewhereToGo) {
      answered[current.url] = false;
      return skipStream('It played a short clip, not the film');
    }
    if (!playedOnce) sayResumed();
    playedOnce = true;
    playedUrl = stream?.url;
    switchingCopy = false;
    unawaited(applyEnhance());
    if (asleep) {
      asleep = false;
      unawaited(player.pause());
    }
    stall?.cancel();
    lengthIn ??= startClock.elapsed;
    // From here the circle and the waits go by the film's time moving (checkStall).
    stallWatch.restart();
    stalled.value = false;
    onBuffering(false);
    unawaited(engine.resumed());
    followMeter();
    // The sound playing on with the screen off: this copy's picture is let go too, as the one
    // before's was (a new copy, or a new engine, starts with its picture on).
    if (hiddenPicture.hidden) unawaited(engine.set('vid', 'no'));
    unawaited(matchScreen());
    final run = loads;
    Future<void>.delayed(const Duration(seconds: 2), () => checkQuickLook(run));
    setState(() => started = true);
    // Development only: a switch to the next copy a moment in, with a picture every quarter second
    // through it, to see that the screen never goes black (WATCHER_SWITCH, seconds).
    final switchIn = int.tryParse(Platform.environment['WATCHER_SWITCH'] ?? '');
    if (shots.isNotEmpty &&
        switchIn != null &&
        !_switchTried &&
        order.length > 1) {
      _switchTried = true;
      Future<void>.delayed(Duration(seconds: switchIn), () async {
        if (!mounted) return;
        moveTo((at + 1) % order.length);
        for (var i = 0; i < 60 && mounted; i++) {
          await saveShot('switch-${i.toString().padLeft(2, '0')}');
          debugPrint(
            'watcher-switch $i: started $started, engine ${identityHashCode(engine)}, '
            'at ${player.state.position.inMilliseconds}, frozen ${frozen.value != null}',
          );
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      });
    }
    keepingUp.started();
    // The first picture is told by the first frame or the film's time moving (timeMoved), not
    // by its length being known.
    healthOf = stream?.url;
    // Once the film is under way, this copy and the next few are tested beside it.
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (mounted && started) unawaited(testAhead());
    });
    // On a computer: whether its graphics decoded this codec, for ranking 4K copies next time.
    if (Decoders.here == null && !Platform.isAndroid) {
      Future<void>.delayed(const Duration(seconds: 3), learnDecoding);
    }
    // On a phone whose chip was asked to decode: whether it did (learnDrawing).
    if (Platform.isAndroid && !onTv && engine.chipAsked && !engine.direct) {
      Future<void>.delayed(const Duration(seconds: 3), learnDrawing);
    }
    unawaited(findSkipTimes());
    // A place saved on a longer copy can be past this one's end.
    if (startAt >= player.state.duration) {
      startAt = Duration.zero;
      await player.seek(Duration.zero);
      if (!mounted || run != loads) return;
    }
    // C pressed before any subtitles were on offer: those that came meanwhile (or the file's own)
    // go on now. Otherwise the one in use, and the one C would turn on, made ready unseen.
    if (subtitlesAsked && chosen == null && subtitlesOnOffer) {
      toggleSubtitles();
    } else {
      restoreSubtitles();
      unawaited(primeSubtitles());
    }
    unawaited(readChapters());
    Future<void>.delayed(const Duration(milliseconds: 800), () {
      if (mounted && started) restoreSound();
    });
    if (shots.isNotEmpty) unawaited(report());
    // A device that can't take untouched Dolby or DTS leaves the film silent, so say why.
    if (prefs.surround == Surround.receiver) {
      Future<void>.delayed(const Duration(seconds: 2), () async {
        if (mounted && (await engine.read('current-ao')).isEmpty) {
          say('This sound device can’t take that. Set Speakers to Automatic.');
        }
      });
    }
    final seekable = await engine.read('seekable');
    if (!mounted || (seekable != 'no' && stream?.cantSeek != true)) return;
    setState(() => noSeek = true);
    if (startAt > Duration.zero)
      say('This host can’t skip ahead, so playing from the start.');
  }

  // The catalogue's times for this episode with this device's: each part marked by hand first,
  // then the catalogue's, then the service's and those found here (skip_store.dart). A film is
  // season 0, episode 0.
  SkipTimes? listedTimes() {
    if (opened != null) return null;
    var season = 0, number = 0;
    if (ep case final e?) {
      final [a, b] = e.split(':');
      season = int.tryParse(a) ?? 0;
      number = int.tryParse(b) ?? 0;
    }
    final found = app.catalogue.segments(widget.slug, season, number);
    final catalogue = found == null
        ? null
        : SkipTimes(
            intro: found.intro,
            recap: found.recap,
            credits: found.credits,
          );
    final imdb = movie?.tconst;
    if (ep == null || imdb == null) return catalogue;
    return app.skipStore.timesFor(imdb, season, number, catalogue: catalogue);
  }

  // A series' times this device doesn't have are asked of the service, which finds the whole
  // series the first time anyone plays it, answering the episode playing at once. While it's
  // still finding the rest, asked once more 20 s later; the next episode played asks again too.
  Future<void> findSkipTimes({bool again = false}) async {
    final imdb = movie?.tconst;
    if (ep == null ||
        listed != null ||
        imdb == null ||
        !RegExp(r'^tt\d{7,10}$').hasMatch(imdb)) {
      return;
    }
    if (!again && !app.skipStore.due(imdb)) return;
    final episodes = [
      for (final season in seasons)
        if (season.number > 0)
          for (final e in season.episodes)
            if (e.number != null && e.number! > 0) (season.number, e.number!),
    ];
    if (episodes.isEmpty) return;
    final [season, number] = ep!
        .split(':')
        .map((n) => int.tryParse(n) ?? 0)
        .toList();
    final finding = await app.skipStore.ask(
      app.api,
      imdb,
      episodes,
      want: (season, number),
      // A series still airing that has none yet is asked about again sooner (skip_store.dart).
      airing: airingOf(movie?.record?['status']),
    );
    if (!mounted) return;
    setState(() => listed = listedTimes());
    if (finding && !again && listed == null) {
      Future<void>.delayed(const Duration(seconds: 20), () {
        if (mounted) unawaited(findSkipTimes(again: true));
      });
    }
  }

  // Each copy has chapters of its own, or none, so they're read again whenever one starts.
  Future<void> readChapters() async {
    final current = stream;
    final json = await engine.read('chapter-list');
    if (!mounted || stream != current) return;
    chapters = chapterTimes(json, player.state.duration.inMilliseconds / 1000);
    setState(() => chapterList = chaptersOf(json));
  }

  // The copy's chapters, for the timeline's marks, PgUp and PgDn.
  List<({String title, double start})> chapterList = const [];

  // PgDn: the next chapter; PgUp: the start of this one, or the one before within its first
  // 3 seconds.
  void toChapter(bool next) {
    final at = player.state.position.inMilliseconds / 1000;
    if (chapterList.isEmpty) return flash('This copy has no chapters');
    final to = next
        ? chapterList.where((c) => c.start > at + 0.5).firstOrNull
        : chapterList.where((c) => c.start < at - 3).lastOrNull ??
              chapterList.first;
    if (to == null) return flash('This is the last chapter');
    seekTo(Duration(milliseconds: (to.start * 1000).round()), say: false);
    flash(to.title.isEmpty ? formatClock(to.start.round()) : to.title);
  }

  // In an episode's last 10 minutes, the next one's streams are asked for, so Next episode
  // starts as quickly as Play on a page left open.
  bool askedNext = false;
  void askNextAhead() {
    final m = movie, next = following;
    if (askedNext || m == null || next == null || app.offline.value) return;
    final state = player.state;
    if (state.duration == Duration.zero) return;
    // Ten minutes before the end, as Seren asks for the next one's sources (max of a fifth of the
    // running time and ten minutes): the list only (tests start at Play).
    if (state.duration - state.position > const Duration(minutes: 10)) return;
    askedNext = true;
    // The list only: copies are tested when a page opens, or at Play.
    StreamsAhead.ask(app.api, m, next, test: false);
  }

  // Every second: which of the buttons the film's place calls for.
  void followSkips() {
    if (!mounted) return;
    askNextAhead();
    if (!underWay || prefs.intros == 'off') {
      if (skips.clear()) setState(() {});
      return;
    }
    final state = player.state;
    final changed = skips.follow(
      chapters.or(listed),
      state.position.inMilliseconds / 1000,
      state.duration.inMilliseconds / 1000,
      hasNext: nextHref != null,
    );
    if (changed) setState(() {});
    skipByItself();
    countAtCredits();
  }

  // The buttons show in the full window unless intros are set to Off (Settings); the mini player
  // and the small window keep only the film.
  bool get buttonsShown => prefs.intros != 'off' && !pip && !widget.mini;

  // What shows now: Skip only where the stream can skip ahead, and Next not once the up-next
  // countdown has taken over.
  Offer? get skipShown =>
      noSeek || !buttonsShown ? null : skips.shown(skips.skip);
  Offer? get nextShown =>
      countdown != null || !buttonsShown ? null : skips.shown(skips.next);

  // The controls stay while the pointer rests on them.
  bool overBars = false;

  // --- Endings (C9) ---

  // A film (or a series' last episode) played to its end: Watch again or Back to the title, not
  // a still frame.
  bool ended = false;

  void watchAgain() {
    setState(() => ended = false);
    seekTo(Duration.zero, say: false);
    unawaited(player.play());
  }

  // "Next episode starts in" from where the credits start, when that's known, rather than once
  // they've run to the end. Once an episode.
  bool _countedAtCredits = false;

  void countAtCredits() {
    final credits = knownTimes.credits;
    if (_countedAtCredits ||
        credits == null ||
        nextHref == null ||
        countdown != null)
      return;
    if (!playing || sleepAtEnd || widget.mini) return;
    final at = player.state.position.inMilliseconds / 1000;
    if (at < credits.start || at > credits.start + 30) return;
    _countedAtCredits = true;
    beginCountdown();
  }

  // --- "Resumed at 42:10 · Start over" ---

  Duration? resumedAt;
  Timer? resumedTimer;

  void sayResumed() {
    final at = startAt;
    if (at < const Duration(seconds: 30) ||
        inRoom ||
        params['t'] != null ||
        noSeek)
      return;
    setState(() => resumedAt = at);
    resumedTimer?.cancel();
    resumedTimer = Timer(const Duration(seconds: 7), () {
      if (mounted) setState(() => resumedAt = null);
    });
  }

  void startOver() {
    resumedTimer?.cancel();
    setState(() => resumedAt = null);
    seekTo(Duration.zero);
  }

  // --- Seeking by holding a key, or swiping (C3) ---

  // Left or Right held (a TV's long press too): a target built up, further the longer it's held
  // (10 s a step, then 30, then 60), shown with a still where there is one, and gone to once
  // on letting go, rather than a pile of seeks each from a place not reached yet.
  ({Duration from, int total, bool forward, DateTime began, DateTime last})?
  seekRun;
  Timer? seekRunTimer;

  void runSeek(bool forward, int first, {required bool repeat}) {
    if (noSeek) return flash('This stream can’t skip ahead');
    final now = DateTime.now(), run = seekRun;
    if (run == null || run.forward != forward || !repeat) {
      if (run != null && run.forward != forward) endSeekRun();
      seekRun = (
        from: run != null && run.forward == forward
            ? run.from
            : player.state.position,
        total: (run != null && run.forward == forward ? run.total : 0) + first,
        forward: forward,
        began: now,
        last: now,
      );
    } else if (now.difference(run.last) >= const Duration(milliseconds: 250)) {
      final held = now.difference(run.began);
      final step = held < const Duration(seconds: 2)
          ? 10
          : held < const Duration(seconds: 5)
          ? 30
          : 60;
      seekRun = (
        from: run.from,
        total: run.total + step,
        forward: forward,
        began: run.began,
        last: now,
      );
    }
    final r = seekRun!;
    showGhost(seekTarget(r), Duration(seconds: forward ? r.total : -r.total));
    // Gone to anyway if the key's letting go never comes (the focus moved).
    seekRunTimer?.cancel();
    seekRunTimer = Timer(const Duration(milliseconds: 900), endSeekRun);
  }

  Duration seekTarget(
    ({Duration from, int total, bool forward, DateTime began, DateTime last}) r,
  ) {
    final end = player.state.duration;
    final to = r.from + Duration(seconds: r.forward ? r.total : -r.total);
    return to < Duration.zero
        ? Duration.zero
        : (end > Duration.zero && to > end ? end : to);
  }

  // Back while a skip is being held or is about to land: called off, and the film stays where it
  // was (as on Apple TV). True if there was one.
  bool cancelSeekRun() {
    if (seekRun == null) return false;
    seekRunTimer?.cancel();
    seekRun = null;
    hideGhost();
    flash('Stayed at ${formatClock(player.state.position.inSeconds)}');
    return true;
  }

  void endSeekRun() {
    seekRunTimer?.cancel();
    final r = seekRun;
    if (r == null) return;
    seekRun = null;
    seekTo(seekTarget(r), say: false);
    hideGhost();
  }

  // Where a seek being made will land, and how far that is, with a still from there where the
  // copy allows (seek_preview.dart): shown over the timeline until it's gone to.
  ({Duration to, Duration by})? ghost;

  void showGhost(Duration to, Duration by) {
    preview?.want(to);
    setState(() => ghost = (to: to, by: by));
  }

  void hideGhost() {
    if (ghost != null) setState(() => ghost = null);
  }

  // --- A phone held sideways follows the picture's shape (C11) ---

  void fitPhone() {
    if (!Platform.isAndroid ||
        !phoneHeld ||
        widget.mini ||
        !fullscreen ||
        androidPip)
      return;
    final v = player.state.videoParams;
    var w = v.dw ?? player.state.width ?? 16,
        h = v.dh ?? player.state.height ?? 9;
    if ((v.rotate ?? 0) % 180 == 90) (w, h) = (h, w);
    final upright = h > w;
    unawaited(
      SystemChrome.setPreferredOrientations(
        upright
            ? const [DeviceOrientation.portraitUp]
            : const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ],
      ),
    );
  }

  // Skip intro by itself (prefs' intros, 'auto'): an intro or recap is skipped as it starts playing,
  // and "Skipped intro · Undo" shows for a few seconds. Undo goes back to where it was skipped
  // from; it isn't skipped again unless the viewer goes back to before it.
  ({Duration from, String kind})? skipped;
  Timer? skippedTimer;

  void skipByItself() {
    if (prefs.intros != 'auto' || noSeek || !playing || countdown != null)
      return;
    final offer = skips.shown(skips.skip);
    if (offer == null) return;
    skips.used(offer);
    final from = player.state.position;
    seekTo(Duration(milliseconds: (offer.end * 1000).round()), say: false);
    setState(() => skipped = (from: from, kind: offer.kind));
    skippedTimer?.cancel();
    skippedTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => skipped = null);
    });
  }

  void undoSkip() {
    final s = skipped;
    if (s == null) return;
    skippedTimer?.cancel();
    setState(() => skipped = null);
    seekTo(s.from);
  }

  // The picture's enhancement (Picture > Enhance picture), for the picture playing now.
  Future<void> applyEnhance() =>
      engine.applyEnhance(height: player.state.height);

  // The skip times known now, for the marks on the timeline.
  SkipTimes get knownTimes => chapters.or(listed);

  void skipPart() {
    final offer = skipShown;
    if (offer == null) return;
    skips.used(offer);
    seekTo(Duration(milliseconds: (offer.end * 1000).round()));
  }

  void goNext() {
    if (nextShown == null || nextHref == null) return;
    skips.used(nextShown!);
    playNextNow();
  }

  // How long the film took to start, from Play (this page opening) to the first frame drawn, and
  // the steps on the way: the list of copies in, the copy opening, its length known. Shown in
  // Info and logged as a watcher-start line (readable from a phone with adb logcat), to show
  // what makes starting faster.
  final startClock = Stopwatch()..start();
  Duration? listIn, raceIn, laneIn, openIn, mpvIn, lengthIn, pictureIn;

  static String _ms(Duration? d) => d == null ? '-' : '${d.inMilliseconds} ms';

  String get startSummary =>
      '${_ms(pictureIn ?? lengthIn)} (list ${_ms(listIn)}, race ${_ms(raceIn)}, lane '
      '${_ms(laneIn)}, opening ${_ms(openIn)}, length ${_ms(lengthIn)})';

  // This Play's start, kept on the device (start_log.dart) once: when the first picture shows,
  // when nothing would play, or when the player closed before either.
  bool _startKept = false;
  final _passedOver = <Map<String, Object?>>[];

  // What mpv said of the copy opening (the last few messages, each cut short), and why a torrent
  // didn't open as the helper put it: written with the copy when it's passed over, then cleared.
  final _errors = <String>[];
  String? _torrentWhy;

  void noteError(String message) {
    final text = message.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isEmpty || _errors.contains(text)) return;
    _errors.add(text.length > 200 ? '${text.substring(0, 200)}…' : text);
    if (_errors.length > 3) _errors.removeAt(0);
  }

  // A copy passed over, kept for the start log with what is known of why: mpv's words, the
  // host's answer (its status and the kind of thing it sent), or the torrent helper's reason.
  void notePassedOver(s.Stream x, String why) {
    if (_passedOver.length >= 20) return;
    final heard = heardFrom[x.url] ?? app.tester.of(x.url)?.answer;
    _passedOver.add({
      'why': why,
      'addon': x.addon,
      'kind': x.kind,
      'quality': StreamInfo.of(x).quality,
      'host': hostOnly(x.url),
      'after': startClock.elapsedMilliseconds,
      if (_errors.isNotEmpty) 'error': _errors.join(' | '),
      'status': ?heard?.status,
      if (heard?.type case final type? when type.isNotEmpty) 'type': type,
      if (heard?.timedOut ?? false) 'timedOut': true,
      if (heard?.unreachable ?? false) 'unreachable': true,
      'torrent': ?_torrentWhy,
    });
    _errors.clear();
    _torrentWhy = null;
  }

  void keepStart(String outcome) {
    if (_startKept) return;
    _startKept = true;
    final current = stream;
    final info = current == null ? null : StreamInfo.of(current);
    unawaited(
      app.startLog.add({
        'at': DateTime.now().toIso8601String(),
        'title': widget.slug,
        'ep': ?ep,
        'outcome': outcome,
        'ms': startClock.elapsedMilliseconds,
        'list': listIn?.inMilliseconds,
        'race': raceIn?.inMilliseconds,
        'lane': laneIn?.inMilliseconds,
        'mpv': mpvIn?.inMilliseconds,
        'length': lengthIn?.inMilliseconds,
        'picture': pictureIn?.inMilliseconds,
        'copies': order.length,
        'tried': at + 1,
        if (current != null) ...{
          'addon': current.addon,
          'kind': current.kind,
          'quality': info?.quality,
          'host': hostOnly(current.url),
          'lane': throughLane,
        },
        'speed': app.netSpeed.value?.round(),
        // How fast this copy came in, and how fast it needs to (bytes a second): a slow host
        // shows here, not in the connection's speed above.
        if (arriving > 0) 'arriving': arriving.round(),
        'need': ?neededSpeed?.round(),
        if (outcome != 'played' && _errors.isNotEmpty)
          'error': _errors.join(' | '),
        if (outcome != 'played') 'torrent': ?_torrentWhy,
        'passedOver': _passedOver,
      }),
    );
  }

  void logStart() => debugPrint(
    'watcher-start ${_ms(pictureIn)} to the first frame: list ${_ms(listIn)}, race '
    '${_ms(raceIn)}, lane ${_ms(laneIn)}, opening ${_ms(openIn)}, mpv ${_ms(mpvIn)}, length '
    '${_ms(lengthIn)}, ${stream?.kind ?? '?'} from '
    '${Uri.tryParse(stream?.url ?? '')?.host ?? '?'}, ${throughLane ? 'through the lane' : 'direct'}',
  );

  // The length of the copy last played, saved with the place; how far in the place is goes by
  // it before the catalogue's running time, which can differ from a copy's by minutes.
  double? savedLength;

  double? get resumeFraction {
    if (startAt <= Duration.zero) return null;
    final s = startAt.inSeconds,
        length = savedLength,
        minutes = viewing.minutes ?? 0;
    if (length != null && length > s) return s / length;
    return minutes > 0 ? s / (minutes * 60) : null;
  }

  // On a TV, phone or tablet, the screen switches to a rate that shows each of the film's frames
  // a whole number of times (24 fps at 24 Hz on a TV, 120 rather than 90 on a phone), as the
  // device's own setting allows; given back as the player closes or shrinks. Again for each
  // copy and episode.
  Future<void> matchScreen() async {
    if (!Platform.isAndroid || widget.mini) return;
    final fps =
        double.tryParse(await engine.read('container-fps')) ??
        double.tryParse(await engine.read('estimated-vf-fps')) ??
        0;
    // Gone to the mini player while the engine answered: the box has the screen as the pages
    // do (screenForMini cleared the rate), so a rate set now would stay changed.
    if (fps > 0 && mounted && !widget.mini)
      await AndroidHost.matchFrameRate(fps);
  }

  // The helper's address of the torrent film playing, if one is.
  String? torrentPlaying;

  // Done with the torrent film: the helper stops fetching and sharing it, and deletes it unless
  // a download keeps it. [after]: a closing player waits a moment, so the next episode (often
  // from the same torrent) opens first, and the helper then leaves the torrent be.
  void stopTorrent({Duration after = Duration.zero}) {
    final address = torrentPlaying;
    if (address == null) return;
    torrentPlaying = null;
    Future<void>.delayed(after, () async {
      try {
        await (await Torrents.shared)?.stopPlaying(address);
      } on Object {
        // A helper gone already has nothing to stop.
      }
    });
  }

  // Copies whose tracks the quick look missed (see Engine.open), opened again with the full one.
  final lookFully = <String>{};

  static bool quickLookFits(s.Stream x) {
    if (x.kind == 'hls' || x.kind == 'dash') return true;
    final path = (Uri.tryParse(x.url)?.path ?? '').toLowerCase();
    return RegExp(r'\.(ts|m2ts|mts|avi)$').hasMatch(path);
  }

  // A copy opened with the quick look that came with a picture and no sound (or the other way
  // round): the look was too short to find a track that starts later, so it opens again, from
  // here, with the full one. Once a copy.
  void checkQuickLook(int run) {
    final current = stream;
    // Only the copy it was opened for, still playing: another may be opening, with no tracks yet.
    if (!mounted || run != loads || !started || current == null) return;
    if (!engine.lookedQuickly || lookFully.contains(current.url)) return;
    final tracks = player.state.tracks;
    bool real(String id) => id != 'auto' && id != 'no';
    final sound = tracks.audio.any((t) => real(t.id));
    final picture = tracks.video.any((t) => real(t.id));
    if (sound && picture) return;
    lookFully.add(current.url);
    debugPrint(
      'watcher-start the quick look missed a track; opening again with the full one',
    );
    // Quietly, from here: the connection didn't drop, so nothing is said and no drop counted.
    keepPlace();
    save();
    unawaited(load());
  }

  void keepPlace() {
    final now = player.state.position;
    // A copy that can't skip ahead plays from the start: until it passes the place it was to
    // resume at, that place stays (a pause at 1:00 would otherwise save over 40:00).
    if (noSeek && now < startAt) return;
    if (now > Duration.zero) startAt = now;
  }

  // The copy that last played in this player: a copy taken over to mid-film that won't play
  // goes back to it, rather than on down the list (and to closing the film after the last).
  String? playedUrl;

  // [x] won't play: it's left out from now on, and the next copy is the one that was playing
  // mid-film, or else the next one down the list not found broken.
  void passOver(s.Stream x) {
    broken.add(x.url);
    setState(() => at = nextAfter(x));
  }

  int nextAfter(s.Stream failed) => nextCopyAfter(
    order.map((x) => x.url).toList(),
    at: at,
    failed: failed.url,
    played: playedOnce ? playedUrl : null,
    broken: broken,
  );

  // Gives up on this stream.
  // What a copy's host said within the last minute, for the lane to open it on without asking
  // again: from the race at this Play, or a test a moment ago. Null for anything older.
  HostAnswer? freshAnswer(s.Stream x) {
    final raced = heardFrom[x.url];
    final v = app.tester.of(x.url);
    final recent =
        v != null &&
        DateTime.now().difference(v.at) < const Duration(minutes: 1);
    return recent ? (v.answer ?? raced) : null;
  }

  // The next torrents in line, asked after while one opens (two at a time, without fetching any
  // of the film: [Torrents.peek]). The helper keeps each a couple of minutes, its description
  // and peers ready for the open that follows. Never where data costs.
  final torrentPeeks = <String, TorrentHealth?>{};
  final _peeking = <String>{};

  void peekTorrentsAhead(s.Stream opening, Torrents helper) {
    if (meteredNow()) return;
    final next = [
      for (final x in order.skip(at + 1))
        if (x.kind == 'torrent' &&
            x.url != opening.url &&
            !broken.contains(x.url))
          x,
    ].take(2);
    for (final x in next) {
      if (!_peeking.add(x.url)) continue;
      unawaited(
        helper
            .peek(x.url, wait: 10, file: x.fileIdx, minutes: viewing.minutes)
            .then((h) => torrentPeeks[x.url] = h, onError: (Object _) => null),
      );
    }
  }

  // A torrent the helper joined for a while (peekTorrentsAhead) and heard of no one sharing.
  bool nobodyShares(s.Stream x) {
    final h = torrentPeeks[x.url];
    return h != null &&
        h.live &&
        h.peers == 0 &&
        h.seen == 0 &&
        h.connecting == 0;
  }

  // Once a copy has failed to start, the web copies next in line are asked at once for a first
  // read (64 KB each, [_screenMost] at a time, two at most from one host and one from a debrid
  // account), so a dead one is passed over in the time of one read rather than opened in turn
  // (1.5 s and more each: 17 in a row in one play in the start log). Not before a failure: at
  // Play the race has asked the best few already, and reads beside the opening share its line.
  final _screens = <String, Future<Verdict>>{};
  bool screenAhead = false;

  void screenNext() {
    final perSource = <String, int>{};
    var running = 0;
    for (final x in order.skip(at)) {
      if (running >= _screenMost) break;
      if (broken.contains(x.url) ||
          x.kind != 'file' ||
          x.live ||
          !x.url.startsWith('http')) {
        continue;
      }
      if (!Tester.testable(x) ||
          Tester.uncached(x) ||
          app.tester.of(x.url) != null)
        continue;
      final account = debridOf(x.url);
      final key = account ?? checkKey(x.url) ?? Hosts.hostOf(x.url) ?? x.url;
      final most = account != null ? 1 : 2;
      if ((perSource[key] ?? 0) >= most) continue;
      perSource[key] = (perSource[key] ?? 0) + 1;
      running++;
      _screens[x.url] ??= screenOne(x);
    }
  }

  Future<Verdict> screenOne(s.Stream x) async {
    final got = await roomFor(x.url, 1, wait: const Duration(seconds: 3));
    if (got == null) return Verdict(at: DateTime.now());
    Verdict v;
    try {
      v = await quickRead(x, bytes: 64 * 1024, limit: _screenWait);
    } finally {
      roomBack(x.url, got);
    }
    // A short clip in the film's place is an add-on saying no.
    if (placeholder(v.bytes, StreamInfo.of(x).bytes)) {
      v = Verdict(at: DateTime.now(), alive: false, answer: v.answer);
    }
    if (!mounted) return v;
    app.tester.raced(x, v);
    final a = v.answer;
    if (a != null) heardFrom[x.url] = a;
    final alive = v.alive;
    if (alive != null) setState(() => answered[x.url] = alive);
    return v;
  }

  void skipStream(String why) {
    // Mid-film, the copy taking over failed before it took over: the film goes on as it is,
    // rather than the copy playing being opened again in its place (a freeze and a reload).
    final failing = stream;
    if (switchingCopy &&
        handedOver != loads &&
        failing != null &&
        playedUrl != null &&
        failing.url != playedUrl) {
      debugPrint('watcher-start switch called off: $why');
      return stayOn(failing);
    }
    debugPrint('watcher-start passed over: $why');
    final over = stream;
    if (over != null) notePassedOver(over, why);
    if (!playedOnce) screenAhead = true;
    keepPlace();
    final current = stream;
    if (current != null) {
      // A copy remembered as good that didn't play this time isn't tried first again.
      GoodCopies.shared.failed(widget.slug, ep, current);
      passOver(current);
    } else {
      setState(() => at++);
    }
    if (stream != null) {
      // Quietly on to the next copy: the viewer only needs to know if none will play.
      unawaited(load());
    } else {
      unawaited(player.stop());
      giveUp();
    }
  }

  // Copies left because they were slow to start. Never gone back to by this, so the film can't
  // go round between copies; and at most two such moves a film.
  final leftSlow = <String>{};

  // The copy opening hasn't started after a few seconds: when another copy's test found it good
  // and faster, the film moves to it before it begins, rather than waiting out the stall. The
  // slow one goes just after it, in case the faster one doesn't play after all. A copy chosen by
  // hand, or on this device, is waited for as before.
  void switchIfSlow(int run, {double? speedNow}) {
    final current = stream;
    if (!mounted || run != loads || current == null || !autoQuality) return;
    // Its length known isn't a start: until its first picture, it can still be left.
    if (started && (pictureIn != null || pictureShown)) return;
    if (current.addon == 'This device' ||
        s.streamKey(current.url) == params['pick'])
      return;
    if (leftSlow.length >= 2) return;
    final weighing = Weighing.here(widget.slug, ep, viewing: viewing);
    final others = [
      for (final x in order)
        if (x != current && !broken.contains(x.url) && answered[x.url] != false)
          x,
    ];
    final target = fasterStart(
      others,
      current,
      weighing,
      left: leftSlow,
      speedNow: speedNow,
    );
    if (target == null) return;
    leftSlow.add(current.url);
    setState(() {
      order = [
        ...order.take(at).where((x) => x != target),
        target,
        current,
        ...order.skip(at + 1).where((x) => x != target),
      ];
      at = order.indexOf(target);
    });
    unawaited(load());
  }

  // The copy opening has shown no picture [_slowHostAfter] on, and comes slower than it needs
  // (or nothing has come yet): the next web copies on two other hosts each get a read of their
  // own (1 MB), and the film moves to one found faster (switchIfSlow). A slow host held one film
  // 39 s between its length and its first picture in the start log. Nothing is read before:
  // until then the copy opening has the line to itself.
  Future<void> raceSlowHost(int run) async {
    final current = stream;
    if (!mounted || run != loads || current == null || !autoQuality) return;
    if (pictureIn != null || pictureShown || meteredNow()) return;
    final need =
        neededSpeed ?? needFor(StreamInfo.of(current), viewing.minutes);
    if (need != null && arriving >= need * hostMargin) return;
    String keyOf(s.Stream x) =>
        debridOf(x.url) ?? checkKey(x.url) ?? Hosts.hostOf(x.url) ?? x.url;
    final seen = {keyOf(current)};
    final others = <s.Stream>[];
    for (final x in order.skip(at + 1)) {
      if (others.length >= 2) break;
      if (broken.contains(x.url) ||
          answered[x.url] == false ||
          leftSlow.contains(x.url))
        continue;
      if (x.kind != 'file' || x.live || !x.url.startsWith('http')) continue;
      if (!Tester.testable(x) ||
          Tester.uncached(x) ||
          app.tester.of(x.url)?.speed != null) {
        continue;
      }
      if (seen.add(keyOf(x))) others.add(x);
    }
    if (others.isNotEmpty) {
      await Future.wait([
        for (final x in others)
          () async {
            final got = await roomFor(
              x.url,
              1,
              wait: const Duration(seconds: 2),
            );
            if (got == null) return;
            try {
              final v = await quickRead(
                x,
                limit: const Duration(seconds: 4),
                need: needFor(StreamInfo.of(x), viewing.minutes),
              );
              if (!mounted) return;
              app.tester.raced(x, v);
              final a = v.answer;
              if (a != null) heardFrom[x.url] = a;
            } finally {
              roomBack(x.url, got);
            }
          }(),
      ]);
    }
    if (!mounted || run != loads || pictureIn != null || pictureShown) return;
    switchIfSlow(run, speedNow: arriving > 0 ? arriving : null);
  }

  // A stream that stopped mid-film opens again where it was; after a few drops in a row the
  // next stream gets a turn.
  int drops = 0;
  Duration droppedAt = Duration.zero;
  void reconnect() {
    keepPlace();
    save();
    // A few minutes played well since the last drop: that one was a blip, not one in a row.
    final now = player.state.position;
    if (now - droppedAt > const Duration(minutes: 3)) drops = 0;
    droppedAt = now;
    if (++drops > 3) {
      drops = 0;
      return skipStream('The connection kept dropping');
    }
    say('The connection dropped. Picking up where it stopped…');
    unawaited(reopen());
  }

  // Before opening a copy again mid-film: a link that expired (the host says 401, 403 or 410;
  // debrid and signed links do) is asked of the add-ons again, and the same file in the fresh
  // answer takes its place (streams.dart's sameFileIn), rather than the film moving on to
  // another copy. At most once every two minutes a copy.
  final renewed = <String, DateTime>{};

  Future<void> reopen() async {
    final current = stream, m = movie;
    final last = current == null ? null : renewed[current.url];
    if (current != null &&
        m != null &&
        current.url.startsWith('http') &&
        current.addon != 'This device' &&
        (last == null ||
            DateTime.now().difference(last) > const Duration(minutes: 2))) {
      final uri = Uri.tryParse(current.url);
      final a = uri == null ? null : await askHost(uri, current.headers);
      if (!mounted || stream != current) return;
      // Used up for now (a captcha, a limit, Drive's quota: probe.dart's Refusal): a fresh link
      // wouldn't change it, so on to the next copy. Too many at once is only busy: opened again.
      if (a != null && a.usedUp)
        return skipStream('The host won’t give it for now');
      if (a != null && !a.busy && const [401, 403, 410].contains(a.status)) {
        final found = await s.findStreams(app.api, m, ep, again: true);
        if (!mounted || stream != current) return;
        final fresh = found.error ? null : s.sameFileIn(found.streams, current);
        if (fresh != null) {
          renewed[fresh.url] = DateTime.now();
          app.tester.forget([current.url, fresh.url]);
          checks.remove(fresh.url);
          setState(
            () => order = [...order.take(at), fresh, ...order.skip(at + 1)],
          );
        }
      }
    }
    if (mounted) unawaited(load());
  }

  // What playing a codec showed on a computer: decoded by its graphics, or by the processor
  // (decoders.dart), for 4K HEVC and AV1, which a computer without the hardware plays unevenly.
  Future<void> learnDecoding() async {
    final current = stream;
    if (!mounted || !started || current == null) return;
    final codec = Decoders.codecNamed(await engine.read('video-format'));
    final height = int.tryParse(await engine.read('video-params/h')) ?? 0;
    final used = await engine.read('hwdec-current');
    final format = await engine.read('video-params/pixelformat');
    if (!mounted || stream != current) return;
    if ((codec != 'HEVC' && codec != 'AV1') || height < 1600) return;
    final tenBit = StreamInfo.of(current).tenBit || format.contains('10');
    Decoders.decodedOnComputer(
      codec!,
      tenBit,
      used.isNotEmpty && used != 'no',
      prefs,
    );
  }

  // On a phone: a copy the chip decodes that fell to the processor instead. The chip's decoding
  // failed in the usual drawing, so the next film draws straight to the screen (decoders.dart's
  // drawDirect).
  Future<void> learnDrawing() async {
    final current = stream, chip = Decoders.here;
    if (!mounted ||
        !started ||
        current == null ||
        chip == null ||
        engine.direct)
      return;
    final codec = Decoders.codecNamed(await engine.read('video-format'));
    final height = int.tryParse(await engine.read('video-params/h')) ?? 0;
    final used = await engine.read('hwdec-current');
    final format = await engine.read('video-params/pixelformat');
    if (!mounted || stream != current || codec == null || height <= 0) return;
    final tenBit = StreamInfo.of(current).tenBit || format.contains('10');
    if (used == 'no' && chip.chipTakes(codec, height, tenBit))
      Decoders.needDirect(prefs);
  }

  // The copy that last showed a picture, whose health (health.dart) goes to its host's memory
  // when the player leaves it.
  String? healthOf;

  void feedHealth() {
    final url = healthOf;
    healthOf = null;
    if (url == null || health.firstPicture == null) return;
    // A share of stops from a minute or more of watching says something; less is a skip.
    final enough = health.watched >= const Duration(minutes: 1);
    app.hosts.played(
      url,
      firstPicture: health.firstPicture,
      stallShare: enough ? health.stallShare : null,
      steps: health.steps,
    );
  }

  // The copy Auto would start on: the sharpest the connection's speed carries, from the web
  // copies in the sound language wanted (and the same release as the episode before, when
  // there's one), that this device decodes. Null when the speed or the sizes aren't known yet.
  //
  // A copy whose host is known to be slower than it needs, with room to spare, doesn't fit, however
  // fast the line (bestFor's hostOf, [weighing]'s hostSpeed).
  s.Stream? autoStart(List<s.Stream> ranked, [Weighing? weighing]) {
    final speed = app.netSpeed.value, minutes = viewing.minutes;
    if (speed == null || speed <= 0 || minutes == null || minutes <= 0)
      return null;
    final wanted = viewing;
    final binge = params['binge'];
    final w = weighing ?? Weighing(verdictOf: app.tester.of, hosts: app.hosts);
    // Not one known dead, not on its debrid service yet, a cinema recording, or Dolby Vision with
    // no HDR10 to fall back on (green and purple in this player): the start is the copy most
    // likely to play, not the biggest that fits.
    var copies = [
      for (final x in ranked)
        if (x.kind != 'torrent' &&
            x.addon != 'This device' &&
            !w.dead(x) &&
            !Tester.uncached(x))
          if (StreamInfo.of(x) case final info
              when (decodes?.call(info) ?? true) &&
                  heardWell(info, wanted) &&
                  !info.camera &&
                  !info.dolbyVisionOnly)
            (x, info),
    ];
    if (binge != null && copies.any((c) => c.$1.bingeGroup == binge)) {
      copies = copies.where((c) => c.$1.bingeGroup == binge).toList();
    }
    // With room to spare (startSpeed): not a copy that only just fits the line's best. No
    // sharper than the screen shows (on a computer too), where there are others: Auto moves up
    // later if a sharper one is worth it.
    final screen = viewing.screen, most = sharpest;
    return bestFor(
      copies,
      startSpeed(speed),
      minutes,
      most: most == null ? screen : (screen == null ? most : min(most, screen)),
      hostOf: w.hostSpeed,
    );
  }

  static bool sameHost(String a, String? b) =>
      b != null &&
      Hosts.hostOf(a) != null &&
      Hosts.hostOf(a) == Hosts.hostOf(b);

  // How fast a copy's host brings it, when anything says (best_copies.dart's Weighing.hostSpeed).
  double? hostSpeedOf(s.Stream x) =>
      Weighing(verdictOf: app.tester.of, hosts: app.hosts).hostSpeed(x);

  // A copy chosen by hand stays for this film: Auto is off until it's chosen again, or the next
  // film, which starts on Auto. The copy already playing, chosen again, stays as it is (kept
  // over Auto) rather than opening again.
  void choose(int i) {
    autoQuality = false;
    maximumQuality = false;
    setState(() => tab = '');
    if (i == at && started && !broken.contains(stream?.url)) return;
    // Chosen by hand, a copy gets a real try, however it did before: what was held against it
    // this film (it failed, didn't answer, didn't get ready for a switch) is forgotten.
    final url = order[i].url;
    broken.remove(url);
    notReady.remove(url);
    stuckCopies.remove(url);
    answered.remove(url);
    checks.remove(url);
    app.tester.forget([url]);
    moveTo(i);
  }

  // Auto turned on: straight to the copy this connection suits, then it keeps watching.
  void chooseMaximumQuality() => chooseAuto(maximum: true);

  void chooseAuto({bool maximum = false}) {
    autoQuality = true;
    maximumQuality = maximum && !dataSaverNow();
    setState(() => tab = '');
    final current = stream,
        minutes = viewing.minutes,
        speed = app.netSpeed.value;
    if (current == null || minutes == null || minutes <= 0 || speed == null)
      return;
    if (current.addon == 'This device') return;
    final target = bestFor(
      autoCopies,
      speed,
      minutes,
      most: sharpest,
      hostOf: hostSpeedOf,
      measuredNeed: (x) => app.tester.of(x.url)?.need,
      preferHeight: maximumQuality,
    );
    if (target == null || target == current) {
      unawaited(testAhead());
      return;
    }
    lastMove = DateTime.now();
    unawaited(moveWhenReady(target));
  }

  void save({bool finished = false}) {
    final d = player.state.duration.inMilliseconds / 1000;
    final t = finished ? d : player.state.position.inMilliseconds / 1000;
    // A stream that can't skip ahead plays from the start; the place already saved stays until
    // this one passes it.
    if (noSeek && !finished && t < startAt.inMilliseconds / 1000) return;
    final file = opened;
    if (started && file != null)
      return OpenedFiles.savePlace(prefs, file, t, d);
    if (started) {
      app.store.saveProgress(
        saveAs,
        t,
        d,
        next: following == null ? null : '${widget.slug}/$following',
        // Finished from where the credits start, where that's known (store.dart).
        credits: knownTimes.credits?.start,
      );
      // A copy that carries the film most of the way is tried first next time (best_copies.dart).
      final current = stream;
      if (current != null)
        GoodCopies.shared.played(widget.slug, ep, current, t, d);
    }
  }

  void say(String text) {
    setState(() => notice = text);
    noticeTimer?.cancel();
    noticeTimer = Timer(_noticeFor, () {
      if (mounted) setState(() => notice = '');
    });
  }

  void flash(String text, {Duration stay = _osdFor}) {
    setState(() => osd = text);
    osdTimer?.cancel();
    osdTimer = Timer(stay, () {
      if (mounted) setState(() => osd = '');
    });
  }

  // Where the mouse last was over the player, and when it last moved.
  Offset _lastHover = Offset.zero;
  DateTime _movedAt = DateTime.now();
  // A cursor left resting on the bars keeps the controls only this long after it last moved
  // (it is often left at the foot of the screen after a click).
  static const _restOnBars = Duration(seconds: 6);

  void reveal() {
    if (!mounted) return;
    if (!shown) setState(() => shown = true);
    hide?.cancel();
    hide = Timer(onTv ? _hideAfterTv : _hideAfter, () {
      if (!mounted) return;
      // Paused, the menu open, or a button or finger still held (dragging the timeline or the
      // volume): the controls stay, and are looked at again a moment later. Giving up here left
      // them up for good after a pause ended by a key, the remote or the system's controls,
      // with the mouse still.
      final aiming =
          overBars && DateTime.now().difference(_movedAt) < _restOnBars;
      if (!playing || tab.isNotEmpty || LastInput.held > 0 || aiming)
        return reveal();
      // The bars go: their MouseRegions say nothing as they leave the tree, so the cursor counts
      // as off them until one says it's on again.
      overBars = false;
      setState(() => shown = false);
    });
  }

  // Episodes that started by themselves since the viewer last touched anything. After this
  // many, the next one waits for them ("Still watching?"), so a viewer who fell asleep doesn't
  // play through a season.
  static int _autoInARow = 0;
  static const _askAfter = 3;
  // "Still watching?" is showing instead of the countdown.
  bool askStill = false;

  // The viewer did something: a key, a click or tap, or the mouse moving.
  void noteViewer() => _autoInARow = 0;

  void beginCountdown() {
    nextTimer?.cancel();
    if (_autoInARow >= _askAfter) {
      setState(() {
        askStill = true;
        countdown = _upNextSeconds;
      });
      return;
    }
    setState(() => countdown = _upNextSeconds);
    nextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      // Out of sight with the film's sound not carrying on (Home on a TV, the phone locked): the
      // count waits for the viewer's return, so no episode opens unseen and unheard.
      if (countdownWaits(hidden: hiddenNow, soundGoesOn: soundGoesOnHidden))
        return;
      final left = (countdown ?? 1) - 1;
      if (left <= 0) {
        timer.cancel();
        _autoInARow++;
        goEpisode(nextHref!);
      } else {
        setState(() => countdown = left);
      }
    });
  }

  // Whether "Next episode starts in" stands still: while the app is out of sight, unless the film's
  // sound goes on there (Android's choice to keep the sound with the screen off, or a computer's
  // minimised window, which plays on).
  static bool countdownWaits({
    required bool hidden,
    required bool soundGoesOn,
  }) => hidden && !soundGoesOn;

  bool get soundGoesOnHidden =>
      !Platform.isAndroid ||
      (BackgroundSound.offered && prefs.get<bool>('keepSound'));

  // The countdown called off without the viewer choosing (a pause): the next episode waits, as
  // with "Stay here", but it doesn't count as the viewer being there ("Still watching?").
  void holdCountdown() {
    nextTimer?.cancel();
    setState(() {
      countdown = null;
      askStill = false;
    });
  }

  // "Keep watching", "Play now" or Next episode: the viewer chose the next one.
  void playNextNow() {
    noteViewer();
    goEpisode(nextHref!);
  }

  // "Stay here" or "Stop here": the next episode waits, and the finished one stays as it ended.
  void stayHere() {
    nextTimer?.cancel();
    noteViewer();
    setState(() {
      countdown = null;
      askStill = false;
    });
  }

  // Out of the player, to where Play was pressed. In the mini player, the box closes instead and
  // the page being looked at stays.
  void leave() {
    // The brightness swiped to is for this sitting; the sleep timer runs on, for the next film
    // opened (followSleep says so there), and ends by itself.
    _carriedLight = null;
    widget.mini ? MiniPlayer.shared.close() : widget.router.leavePlayer(back);
  }

  // Play or pause, however asked (Space, k, the button, a media key, the mini player). On "Next
  // episode starts in" or "Still watching?", that's the next episode: playing would start the
  // finished one again from the beginning.
  Future<void> togglePlay({bool room = true}) async {
    if (countdown != null && nextHref != null) return playNextNow();
    if (ended) return watchAgain();
    if (room) tellRoom(playing: !playing);
    await player.playOrPause();
  }

  // [say]: the new place shows for a moment (not where something else says where it went).
  void seekTo(Duration time, {bool say = true}) {
    if (noSeek) return flash('This stream can’t skip ahead');
    final end = player.state.duration;
    final to = time < Duration.zero
        ? Duration.zero
        : (end > Duration.zero && time > end)
        ? end
        : time;
    // Back into the episode from "Next episode starts in": the viewer is watching it again, so
    // the next one waits.
    if (countdown != null && to < player.state.position) stayHere();
    if (ended && to < end - const Duration(seconds: 1))
      setState(() => ended = false);
    // The lock screen and media controls show the new place, not the one before the jump.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (mounted) tellSystem();
    });
    unawaited(player.seek(to));
    tellRoom(at: to);
    if (say) flash(formatClock(to.inSeconds));
  }

  void skipBy(int seconds) =>
      seekTo(player.state.position + Duration(seconds: seconds));

  void setSpeed(double speed) {
    // In a room, the speed is the room's (keepWithRoom), so changing it here would only snap
    // back.
    if (inRoom) return flash('Speed follows the room');
    prefs.set({'speed': speed});
    unawaited(player.setRate(speed));
    flash(speed == 1 ? 'Normal speed' : 'Speed $speed×');
  }

  // The < and > keys: the menu's speeds, one along.
  void stepSpeed(int by) {
    final now = prefs.number('speed');
    final next = by > 0
        ? playerSpeeds.firstWhere(
            (v) => v > now + 1e-6,
            orElse: () => playerSpeeds.last,
          )
        : playerSpeeds.lastWhere(
            (v) => v < now - 1e-6,
            orElse: () => playerSpeeds.first,
          );
    setSpeed(next);
  }

  // Steps of a swipe on the picture already taken as volume steps.
  int volumeSteps = 0;

  // The volume shown at the side as it changes (_VolumeShown): the player's own, with the
  // device's beside it while a step moved that instead, and whether it's showing or fading.
  ({double app, double? device})? volumeShown;
  bool volumeShowing = false;
  Timer? volumeTimer;

  // What the player's ends last did to the device's volume, so the way back retraces it
  // (volume_boost.dart). For the app, not one player: the next episode goes on from it.
  static DeviceMark? _deviceMark;

  // The device's volume, to show beside the player's own: while the player's is at an end, where
  // a step moves the device's.
  double? get deviceShown {
    final level = engine.device.level;
    if (level == null) return null;
    final app = engine.volume;
    return app >= boostTop - 1e-6 || app <= volumeLeast + 1e-6 ? level : null;
  }

  void showVolume({double? device}) {
    setState(() {
      volumeShown = (app: engine.volume, device: device ?? deviceShown);
      volumeShowing = true;
    });
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => volumeShowing = false);
    });
  }

  // The player's own volume, 0 to 200%, chosen outright (the slider) or by a step: it alone
  // changes, never the device's. Remembered for the next film. [unmute]: a muted player is heard
  // again, as for anything but a step down.
  void setVolume(double volume, {bool say = true, bool unmute = true}) {
    final level = (volume.clamp(0.0, boostTop) * 100).round() / 100;
    prefs.set({'appVolume': level, if (unmute) 'muted': false}, soon: true);
    unawaited(engine.applyVolume());
    if (say) showVolume();
  }

  // The keys, the wheel, a swipe, a remote, a phone's volume buttons: a step of the player's own
  // volume, the same size from 0 to 200%; only at its ends (200% going up, 5% going down) the
  // device's volume instead, where it can be set, and the other way retraces that first
  // (volume_boost.dart). A step down never unmutes anything.
  // A controller's right stick, up or down, steps a phone's volume as Up and Down do, about
  // seven steps a second while it's held. A TV keeps its own volume.
  Timer? stickVolume;

  void onStick() {
    double dy() => Controllers.shared.rightStick.value.dy;
    if (widget.mini || onTv || dy().abs() < 0.5) {
      stickVolume?.cancel();
      stickVolume = null;
      return;
    }
    if (stickVolume != null) return;
    void step() {
      if (!mounted || dy().abs() < 0.5) {
        stickVolume?.cancel();
        stickVolume = null;
        return;
      }
      reveal();
      nudgeVolume(dy() < 0 ? 0.05 : -0.05);
    }

    step();
    stickVolume = Timer.periodic(
      const Duration(milliseconds: 150),
      (_) => step(),
    );
  }

  void nudgeVolume(double by) {
    final device = engine.device.level;
    final next = stepLoudness(
      app: engine.volume,
      device: device,
      by: by,
      mark: _deviceMark,
    );
    _deviceMark = next.mark;
    final moved = next.device;
    if (moved != null && device != null && moved != device) {
      engine.device.write(
        level: moved,
        muted: by > 0 && engine.device.muted ? false : null,
        panel: true,
      );
      if (by > 0 && prefs.get<bool>('muted')) {
        prefs.set({'muted': false});
        unawaited(engine.applyVolume());
      }
      return showVolume(device: moved);
    }
    // Louder with the device itself muted: its sound comes back too, or nothing would be heard.
    if (by > 0 && engine.device.muted) engine.device.write(muted: false);
    if (next.app != engine.volume) return setVolume(next.app, unmute: by > 0);
    showVolume();
  }

  // Android hands over the phone's volume buttons while the player is open: they step as the
  // keys and a swipe do, the player's own volume first (nudgeVolume).
  void onVolumeKey(bool up) {
    if (!mounted) return;
    nudgeVolume(up ? volumeStep : -volumeStep);
  }

  // Muting stays in the player: the device's own mute is left alone, so closing Watcher (or
  // its going wrong) can't leave the computer or phone muted. A device muted on its own is
  // unmuted there, as m is asked to bring the sound back.
  bool get muted => prefs.get<bool>('muted') || engine.device.muted;

  void toggleMute() {
    if (engine.device.muted) {
      engine.device.write(muted: false);
      prefs.set({'muted': false});
    } else {
      prefs.set({'muted': !prefs.get<bool>('muted')});
    }
    unawaited(engine.applyVolume());
  }

  // The device's own volume changed on it (its keys, its volume panel): said for a moment. The
  // player's own stays as it is; the device's mute shows with the player's ([muted]).
  Future<void> followDevice() async {
    final now = await engine.device.changed();
    if (now == null || !mounted) return;
    setState(() {});
    if (!now.muted) showVolume(device: now.level);
  }

  // The sound track actually playing. The player's own choice reads as "auto", which names no
  // track, so the engine is asked which one it took.
  String playingAudio = '';

  Future<void> readAudio() async {
    final id = await engine.read('current-tracks/audio/id');
    if (mounted && id != playingAudio) setState(() => playingAudio = id);
  }

  // The window takes each change in turn (window_bar.dart), so a press while it's still changing,
  // Esc included, is done next rather than dropped. In the small window, f and a double click go
  // back to the full window instead. A phone's player never leaves fullscreen this way (double
  // click, f): only by closing or going to the mini player.
  Future<void> toggleFullscreen() {
    if (pip) return toggleSmallWindow();
    if (phoneHeld && !widget.mini && fullscreen) return Future.value();
    return setFullscreen(!fullscreen);
  }

  // The picture-in-picture button and P: the film shrinks into the mini player, in a corner of
  // Watcher, and the rest of the app can be used around it. A TV keeps the system's own small
  // window instead: a box in a corner is no use with a remote.
  Future<void> togglePip() => onTv ? systemPip() : toMini();

  // Android's own small window, which the film enters and the system leaves; a computer's small
  // window otherwise.
  Future<void> systemPip() async {
    if (Platform.isAndroid) {
      final state = player.state;
      await AndroidHost.setPip(
        auto: playing,
        width: state.width ?? 16,
        height: state.height ?? 9,
      );
      if (!await AndroidHost.enterPip())
        flash('Picture in picture is off for Watcher');
      return;
    }
    await toggleSmallWindow();
  }

  // The whole Watcher window made small, with only the film, on top of other apps.
  Future<void> toggleSmallWindow() async {
    final next = !pip;
    if (next && windowHost.wayland) {
      flash(
        'Wayland keeps the small window where it is, and may not keep it on top',
      );
    }
    await setPictureInPicture(next);
  }

  // Into the mini player: out of fullscreen and the small window, then the box takes the film and
  // the app goes back to where Play was pressed.
  Future<void> toMini() async {
    if (!mounted || widget.mini) return;
    noteViewer();
    // Said at once and done in turn (window_bar.dart), so the pages show as the window changes.
    if (pip) unawaited(setPictureInPicture(false));
    if (fullscreen) unawaited(setFullscreen(false));
    MiniPlayer.shared.dock(widget.address);
    widget.router.leavePlayer(back);
  }

  // From the mini player, back to the full window, as the same player.
  void toFull() {
    noteViewer();
    MiniPlayer.shared.expand(widget.router);
  }

  // Moved into the mini player or back out of it (the shell keeps this same player).
  @override
  void didUpdateWidget(WatchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mini == widget.mini) return;
    if (widget.mini) {
      _full--;
      // Nothing of the full player is left open behind the box.
      tab = '';
      hide?.cancel();
      shown = true;
      skips.clear();
    } else {
      _full++;
      shown = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final mini = widget.mini;
      // Back in full, the controls show for a moment, as when a film opens.
      if (!mini) reveal();
      if (mini) resetZoom();
      _screenSteps = _screenSteps
          .then((_) => mini ? screenForMini() : screenForFull())
          .catchError((Object _) {});
    });
  }

  // In the mini player the app is as it is without a film: the whole window, and on Android the
  // bars back, the screen turning as it does outside the player, the system's brightness, and no
  // system small window on leaving the app.
  Future<void> screenForMini() async {
    await leaveWindowModes();
    if (!Platform.isAndroid) return;
    await AndroidHost.clearFrameRate();
    await AndroidHost.setPip(auto: false);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await AndroidHost.measure();
    await SystemChrome.setPreferredOrientations(
      AndroidHost.restingOrientations,
    );
    await AndroidHost.setBrightness(-1);
  }

  // Back in the full window, the player's own again: a phone sideways and filling the screen as
  // a film opens, the brightness swiped to, and the system's small window on leaving the app.
  Future<void> screenForFull() async {
    if (!Platform.isAndroid || !mounted || widget.mini) return;
    followPlaying(playing);
    // The film's frame rate again: the mini player gave the screen its own back.
    unawaited(matchScreen());
    if (AndroidHost.restingOrientations.isNotEmpty) {
      await setFullscreen(true);
      fitPhone();
    } else {
      await SystemChrome.setPreferredOrientations(const []);
    }
    if (lightSet && mounted) await AndroidHost.setBrightness(light);
  }

  // A key that reached nothing in the player: the keyboard's focus was somewhere else. Flutter
  // takes it away whenever the window goes inactive (Alt+Tab, the Start menu, a notification,
  // the switch to fullscreen) and gives it back only in some cases, and the player asked for it
  // again only when it next redrew, so the arrows, C and Space did nothing until then. Now the
  // key takes the focus back and is handled at once. Not under a dialog, nor while a text box
  // has the keyboard. The arrows also come here when something inside the player holds the
  // focus with the menu closed: the volume slider, given it by Windows' accessibility tools,
  // would take them for the volume rather than seeking.
  bool onLostKey(KeyEvent e) {
    if (widget.mini || !mounted || e is KeyUpEvent) return false;
    if (focus.hasFocus) {
      final inside = FocusManager.instance.primaryFocus != focus;
      if (!inside || tab.isNotEmpty || !_arrows.contains(e.logicalKey))
        return false;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true) || typingInBox())
      return false;
    // The focus moves at once, so the focus system hands this same key to the player (onKey)
    // itself, once. Handling it here as well did it twice (two skips), and the button or slider
    // that had the focus still got it too (the volume moving with the seek).
    focus.requestFocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    if (FocusManager.instance.primaryFocus == focus) return false;
    return onKey(focus, e) == KeyEventResult.handled;
  }

  static final _arrows = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
  };

  // The mini player has no keyboard of its own, so the page keeps it. A controller's X plays or
  // pauses the film in the box from anywhere on the pages. On a Mac, whose media keys reach no
  // system controls, they still play and pause it too.
  bool onMiniKey(KeyEvent e) {
    if (!widget.mini || e is! KeyDownEvent || !mounted) return false;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.gameButtonX) {
      noteViewer();
      unawaited(togglePlay());
      return true;
    }
    if (!Platform.isMacOS) return false;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      unawaited(togglePlay());
    } else if (key == LogicalKeyboardKey.mediaTrackNext) {
      toEpisode(true);
    } else if (key == LogicalKeyboardKey.mediaTrackPrevious) {
      toEpisode(false);
    } else {
      return false;
    }
    return true;
  }

  // The subtitles' delay.
  Future<void> setSubtitleDelay(double delay) =>
      engine.set('sub-delay', '$delay');

  void moveSubtitles(double by) {
    final next = ((prefs.delayOf(delayKey) + by) * 1000).round() / 1000;
    prefs.setDelay(delayKey, next);
    unawaited(setSubtitleDelay(next));
    flash('Subtitles ${offsetText(next)}');
  }

  // The language chosen carries on to the next film: none after Off, a track's own language for
  // one inside the file, and no change for a file of the viewer's own.
  Future<void> pick(s.Subtitle? subtitle) async {
    if (subtitle?.id != standIn) standIn = null;
    setState(() => chosen = subtitle);
    if (subtitle == null) {
      // Only no longer drawn (see [inPlayer]).
      setSubtitlesOn(false);
      unawaited(mpvDrawsSubtitles(false));
      return;
    }
    setSubtitlesOn(true);
    // Each subtitle file keeps its own delay; another version starts from its own (C14).
    unawaited(setSubtitleDelay(prefs.delayOf(delayKey)));
    if (subtitle.id.startsWith('track:')) {
      final id = subtitle.id.substring(6);
      final track = player.state.tracks.subtitle
          .where((t) => t.id == id)
          .firstOrNull;
      // Gone with the copy it was in.
      if (track == null) return setState(() => chosen = null);
      // A picture subtitle where the chip draws straight onto the screen: mpv has no picture of
      // its own to draw it on, so it would show nothing. A text one in its language instead.
      if (engine.direct && pictureTrack(track)) return pickInstead(track);
      unawaited(mpvDrawsSubtitles(pictureTrack(track) || styledTrack(track)));
      chosenIn = stream?.url;
      final language = track.language;
      if (language != null && language.isNotEmpty)
        prefs.set({'subLang': language});
      // Already the player's track (chosen as the file opened, or before turning off): nothing
      // to change, so nothing is read again.
      if (inPlayer?.id == subtitle.id || player.state.track.subtitle.id == id) {
        inPlayer = subtitle;
        return;
      }
      inPlayer = subtitle;
      return player.setSubtitleTrack(track);
    }
    if (subtitle.lang != 'own') prefs.set({'subLang': subtitle.lang});
    unawaited(mpvDrawsSubtitles(false));
    if (inPlayer?.id == subtitle.id) return;
    final copy = loads;
    // Fetched already (as the film started), or being: that file, not a second fetch. One a
    // sync retimed is shown retimed, as the delay saved goes with that file.
    final path = retimedFiles[subtitle.id] ?? await subtitleFile(subtitle);
    // The player closed while it came, or another choice (or Off) came after this one.
    if (!mounted || chosen?.id != subtitle.id) return;
    if (path == null) {
      // Off again, so the next press tries afresh rather than turning off what never showed.
      setState(() => chosen = null);
      return flash('That subtitle couldn’t load');
    }
    // Another copy began opening while it came: that open clears the player's subtitles, so it
    // goes on once the new copy plays (restoreSubtitles), not now into the old one.
    if (copy != loads) return;
    // A file of its own, read beside the film: the film isn't read again for it.
    inPlayer = subtitle;
    await player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: subtitle.label, language: subtitle.lang),
    );
  }

  // In place of the picture subtitle [track], which can't show here: the file's own text track
  // in its language, or an add-on's, or none (said so).
  Future<void> pickInstead(SubtitleTrack track) {
    final language = track.language ?? '';
    final forced = fileTrackIn(language, full: false);
    final text =
        fileTrackIn(language, full: true) ??
        (language.isEmpty
            ? null
            : groups
                  .where(
                    (g) => g.lang != 'file' && sameLanguage(g.lang, language),
                  )
                  .firstOrNull
                  ?.items
                  .firstOrNull) ??
        (forced == null || isPictureId(forced.id) ? null : forced);
    if (text == null) {
      setState(() => chosen = null);
      flash(
        'Picture subtitles can’t show on this phone. Try one from the list',
      );
      return Future.value();
    }
    flash('Picture subtitles can’t show on this phone: a text one instead');
    return pick(text);
  }

  // Whether the subtitle [id] ('track:3') is a picture track in the file.
  bool isPictureId(String id) {
    if (!id.startsWith('track:')) return false;
    final t = player.state.tracks.subtitle
        .where((t) => t.id == id.substring(6))
        .firstOrNull;
    return t != null && pictureTrack(t);
  }

  void onDucked() {
    engine.duck = SystemMedia.shared.ducked.value ? 0.3 : 1;
    unawaited(engine.applyVolume());
  }

  // --- Watching together (together.dart) ---

  // This player is in the room, which plays what it plays.
  bool get inRoom {
    final r = Live.shared.room.value;
    return opened == null && r != null && r.plays(widget.slug, ep);
  }

  // The room's last change taken in here (its code and version), so each is followed once, and a
  // room joined next with the same version number still counts as new.
  String _roomSeen = '';
  // Keeping to the room's place (room_sync.dart): the speed it has this player at, the jumps
  // made, how long one takes to load here, and whether this copy is Behind.
  late final roomPace = RoomPace(now: () => Live.shared.clock.local);
  bool _wasInRoom = false;
  // The room was waiting for someone at its last change taken in.
  bool _roomHeld = false;
  // What the room was last told of this copy, and when (Live.status).
  String _roomSaid = '';
  int _roomSaidAt = 0;
  // A speed set for the room that the player didn't take (it can't change it): jumps only then.
  double? _rateAsked;
  bool _rateRefused = false;

  // The speed can be nudged here: not with the sound passed to a receiver, nor in a player that
  // ignored it.
  bool get roomCanNudge => !_rateRefused && prefs.surround != Surround.receiver;

  // A player opened here while in a room: for a title the room isn't playing, it's something
  // this person chose (the next episode, another film), so the room moves to it with them.
  void joinedHere() {
    final r = Live.shared.room.value;
    if (!mounted ||
        r == null ||
        r.plays(widget.slug, ep) ||
        Live.shared.player != this)
      return;
    // Opened by following the room, it would be playing this already; so this was asked here.
    unawaited(
      Live.shared.move(
        playing: true,
        position: startAt.inMilliseconds / 1000,
        slug: widget.slug,
        ep: ep,
        title: heading,
      ),
    );
  }

  // The room changed: someone played, paused or moved it, or it's on to another title.
  void onRoom() {
    final r = Live.shared.room.value;
    if (!mounted || opened != null || Live.shared.player != this) return;
    if (r == null) return leftRoom();
    final seen = '${r.code}:${r.version}';
    if (seen == _roomSeen) return;
    if (!r.plays(widget.slug, ep)) {
      _roomSeen = seen;
      // Everyone on to another title or episode, at the room's place (the new player starts
      // there).
      MiniPlayer.shared.toEpisode(
        widget.router,
        s.watchHref(r.slug, r.ep),
        mini: widget.mini,
      );
      return;
    }
    // Opening: taken in once it plays (keepWithRoom), not lost. During a switch the copy before,
    // still playing, follows it at once.
    if (!underWay) return;
    _roomSeen = seen;
    applyRoom(r);
  }

  // Played, paused or moved by someone in the room: the same here, once. The room standing still
  // for someone loading, and going on again, isn't said; a copy still loading when it went on is
  // Behind.
  void applyRoom(Room r) {
    final was = playing;
    final waited = _roomHeld;
    _roomHeld = r.held.isNotEmpty;
    final expected = r.placeAt(Live.shared.clock.now());
    final here = player.state.position.inMilliseconds / 1000;
    if ((here - expected).abs() > 1) {
      unawaited(player.seek(Duration(milliseconds: (expected * 1000).round())));
      roomPace.seeking(expected);
    }
    if (r.playing && !playing) unawaited(player.play());
    if (!r.playing && playing) unawaited(player.pause());
    if (waited && !_roomHeld && (waitingSince != null || roomPace.loading)) {
      roomPace.missedWait();
    }
    // Said when someone else did it.
    final by = r.by;
    if (by != null && by != Live.shared.myName && !waited && !_roomHeld) {
      flash(
        r.playing != was
            ? '$by ${r.playing ? 'played' : 'paused'}'
            : '$by went to ${formatClock(expected.round())}',
      );
    }
  }

  // Every second in a room: closer to its place, by a little speed or a jump (room_sync.dart),
  // and the room told how this copy is doing. Playing and pausing follow the room's changes only
  // (applyRoom), so a film paused here by itself isn't started again.
  void keepWithRoom() {
    final r = Live.shared.room.value;
    if (!inRoom || Live.shared.player != this) {
      if (_wasInRoom) leftRoom();
      return;
    }
    // Still opening (the room's title, just changed): loading, which the room may wait for.
    if (!started) return sayRoomState('loading');
    _wasInRoom = true;
    // A change made while this copy opened (or the one before it handed over) is taken in now.
    final seen = '${r!.code}:${r.version}';
    if (seen != _roomSeen) {
      _roomSeen = seen;
      applyRoom(r);
    }
    // A speed asked for that the player didn't take: it can't change it, so jumps only.
    if (_rateAsked case final asked?) {
      if ((player.state.rate - asked).abs() > 0.001) _rateRefused = true;
      _rateAsked = null;
    }
    final buffering = waitingSince != null;
    final position = player.state.position.inMilliseconds / 1000;
    // A seek under way is timed until it plays, also while the room stands still.
    roomPace.watch(position: position, buffering: buffering);
    sayRoomState(
      buffering || roomPace.loading
          ? 'loading'
          : roomPace.behind
          ? 'behind'
          : 'ready',
    );
    // Standing still for someone, or played or paused here by itself: nothing to keep to.
    if (r.held.isNotEmpty || r.playing != playing) return;
    final step = roomPace.step(
      expected: r.placeAt(Live.shared.clock.now()),
      position: position,
      playing: playing,
      buffering: buffering,
      canNudge: roomCanNudge,
    );
    if (step.seekTo case final to?) {
      unawaited(player.seek(Duration(milliseconds: (to * 1000).round())));
    }
    if ((player.state.rate - step.rate).abs() > 0.001) {
      _rateAsked = step.rate;
      unawaited(player.setRate(step.rate));
    }
  }

  // The room told how this copy is doing, when that changes; while Behind, every 10 s too, so
  // the others see by how much.
  void sayRoomState(String state) {
    final now = Live.shared.clock.local;
    if (state == _roomSaid && (state != 'behind' || now - _roomSaidAt < 10000))
      return;
    _roomSaid = state;
    _roomSaidAt = now;
    unawaited(
      Live.shared.status(state, player.state.position.inMilliseconds / 1000),
    );
  }

  // Behind, and the viewer asked to catch up: straight to where the room will be once loaded.
  void catchUp() {
    final r = Live.shared.room.value;
    if (!inRoom || r == null) return;
    final to = roomPace.catchUp(r.placeAt(Live.shared.clock.now()));
    unawaited(player.seek(Duration(milliseconds: (to * 1000).round())));
    if (r.playing && !playing) unawaited(player.play());
    sayRoomState('loading');
  }

  // Out of the room: the speed chosen here again.
  void leftRoom() {
    _roomSaid = '';
    _roomHeld = false;
    if (!_wasInRoom) return;
    _wasInRoom = false;
    roomPace.reset();
    _rateAsked = null;
    _rateRefused = false;
    unawaited(player.setRate(prefs.number('speed')));
  }

  // Played, paused or moved here: the room is told, so everyone does the same. Also while another
  // copy takes over, the one before still playing.
  void tellRoom({bool? playing, Duration? at}) {
    if (!inRoom || !underWay) return;
    // A jump of its own here is timed like any (how long a jump takes to load).
    if (at != null) roomPace.seeking(at.inMilliseconds / 1000);
    unawaited(
      Live.shared.move(
        playing: playing ?? this.playing,
        position: (at ?? player.state.position).inMilliseconds / 1000,
      ),
    );
  }

  // --- Intros and credits found by sound (intro_finder.dart) ---
  //
  // For series no skip-time source knows: once an episode has played past its first ten and a
  // half minutes, those ten minutes' sound (already held by the fast lane or the file, so nothing
  // more is downloaded where it still is) is fingerprinted and kept, and matched against the
  // other episodes of the season kept before; a stretch they share is the intro of both. The
  // end likewise, as it finishes: a shared stretch running to the end is the credits. Found times
  // go to the service (skip_store.dart's report), so every device has them, and are used here at
  // once. Not for torrents (their helper would fetch those stretches ahead of the film), live
  // streams, or where data costs (a downloaded film still is). Not where the intro or the credits
  // are known already (the copy's chapters, the catalogue, the service, a hand mark).
  //
  // Only what's held is read: a copy through the lane is read at its stills address
  // (FastLane.stills), which hands over what the lane has and fetches nothing, and isn't the
  // lane's reader (one that was took itself for a seek and dropped the film's parts, then fetched
  // the first ten minutes again). A copy read straight from its host isn't fingerprinted at all,
  // as that would be a second download beside the film. One try for each part on each copy: a
  // failure isn't tried again every second. An episode whose print is kept already (played
  // before) isn't read again.
  bool _printingOpen = false,
      _printingEnd = false,
      _printedOpen = false,
      _printedEnd = false;
  final _printTried = <String>{};

  ({String imdb, int season, int episode})? get printable {
    final imdb = movie?.tconst, e = ep;
    if (imdb == null || e == null || !RegExp(r'^tt\d{7,10}$').hasMatch(imdb))
      return null;
    final [season, number] = e
        .split(':')
        .map((n) => int.tryParse(n) ?? 0)
        .toList();
    if (season <= 0 || number <= 0) return null;
    return (imdb: imdb, season: season, episode: number);
  }

  // Where the copy playing is read from for its fingerprints, or null when it can't be without
  // a second download: a file on this device as it is, a web file through the lane at its stills
  // address. Not an HLS or DASH stream through the lane: a segment it no longer holds would be
  // passed over, and the sound after it heard at the wrong time.
  ({String url, Map<String, String> headers, String? audio})? get printSource {
    final current = stream, address = handedAddress;
    if (current == null ||
        address == null ||
        current.kind == 'torrent' ||
        current.live) {
      return null;
    }
    if (!address.contains('://') || address.startsWith('file:')) {
      return (url: address, headers: handedHeaders, audio: current.audio);
    }
    if (throughLane && current.kind == 'file' && !meteredNow()) {
      return (url: FastLane.stills(address), headers: const {}, audio: null);
    }
    return null;
  }

  bool Function() _stillOn(int copy) =>
      () => mounted && copy == loads;

  void printTick() {
    // Decoding ten minutes of sound and fingerprinting it is too much for a TV or a box short of
    // memory beside the film; and nothing is read out of sight.
    if (onTv || lowMemory || hiddenNow) return;
    final who = printable;
    if (who == null || !started) return;
    final at = player.state.position.inSeconds,
        length = player.state.duration.inSeconds;
    if (length < 900) return;
    final known = chapters.or(listed);
    final url = stream?.url ?? '';
    final open =
        !_printedOpen && !_printingOpen && known.intro == null && at > 630;
    final end =
        !_printedEnd &&
        !_printingEnd &&
        known.credits == null &&
        length - at < 60;
    if (!open && !end) return;
    final source = printSource;
    if (source == null) return;
    if (open && _printTried.add('open $url'))
      unawaited(_printOpening(who, source));
    if (end && _printTried.add('end $url'))
      unawaited(_printEnd(who, length, source));
  }

  static const _openFor = 600, _endFor = 420;

  Future<void> _printOpening(
    ({String imdb, int season, int episode}) who,
    ({String url, Map<String, String> headers, String? audio}) source,
  ) async {
    _printingOpen = true;
    try {
      final copy = loads;
      if (await IntroPrints.shared.has(
        who.imdb,
        who.season,
        who.episode,
        'open',
      )) {
        _printedOpen = true;
        return;
      }
      final sound = await decodeSound(
        source.url,
        source.headers,
        0,
        _openFor.toDouble(),
        audio: source.audio,
        still: _stillOn(copy),
      );
      // Two minutes at least: what the lane still held may end well short of ten.
      if (sound == null ||
          sound.length < soundRate * 120 ||
          !mounted ||
          copy != loads)
        return;
      final print = await Isolate.run(() => fingerprintOf(sound, soundRate));
      if (print.isEmpty) return;
      await IntroPrints.shared.keep(
        who.imdb,
        who.season,
        who.episode,
        'open',
        print,
      );
      _printedOpen = true;
      for (final other in await IntroPrints.shared.others(
        who.imdb,
        who.season,
        who.episode,
        'open',
      )) {
        final before = other.print;
        final found = await Isolate.run(() => sharedStretch(before, print));
        if (found == null) continue;
        final sure = sureOf(found);
        reportFound(
          who.imdb,
          who.season,
          who.episode,
          sure,
          intro: (found.startB, found.endB),
        );
        reportFound(
          who.imdb,
          other.season,
          other.episode,
          sure,
          intro: (found.startA, found.endA),
        );
        break;
      }
    } on Object {
      // Tried with the next copy or episode.
    } finally {
      _printingOpen = false;
    }
  }

  // An end's fingerprint is kept with where it starts in the episode (its first number, in
  // tenths of a second), as episodes' lengths differ.
  Future<void> _printEnd(
    ({String imdb, int season, int episode}) who,
    int length,
    ({String url, Map<String, String> headers, String? audio}) source,
  ) async {
    _printingEnd = true;
    try {
      final copy = loads;
      if (await IntroPrints.shared.has(
        who.imdb,
        who.season,
        who.episode,
        'end',
      )) {
        _printedEnd = true;
        return;
      }
      final from = max(0, length - _endFor);
      final sound = await decodeSound(
        source.url,
        source.headers,
        from.toDouble(),
        _endFor.toDouble(),
        audio: source.audio,
        still: _stillOn(copy),
      );
      // Nearly all of it: credits are looked for at the end, which a cut-short sound lacks.
      if (sound == null ||
          sound.length < soundRate * (_endFor - 30) ||
          !mounted ||
          copy != loads) {
        return;
      }
      final print = await Isolate.run(() => fingerprintOf(sound, soundRate));
      if (print.isEmpty) return;
      final kept = Int32List.fromList([from * 10, ...print]);
      await IntroPrints.shared.keep(
        who.imdb,
        who.season,
        who.episode,
        'end',
        kept,
      );
      _printedEnd = true;
      for (final other in await IntroPrints.shared.others(
        who.imdb,
        who.season,
        who.episode,
        'end',
      )) {
        if (other.print.length < 2) continue;
        final otherFrom = other.print[0] / 10;
        final before = Int32List.sublistView(other.print, 1);
        final found = await Isolate.run(
          () =>
              sharedStretch(before, print, least: 20, most: _endFor.toDouble()),
        );
        // Credits run to the end (within a minute and a half of it, for a last scene after).
        if (found == null || found.endB < _endFor - 90) continue;
        final sure = sureOf(found);
        reportFound(
          who.imdb,
          who.season,
          who.episode,
          sure,
          credits: (from + found.startB, length.toDouble()),
        );
        reportFound(
          who.imdb,
          other.season,
          other.episode,
          sure,
          credits: (otherFrom + found.startA, otherFrom + _endFor),
        );
        break;
      }
    } on Object {
      // Tried with the next copy or episode.
    } finally {
      _printingEnd = false;
    }
  }

  // Times found here or marked by hand: kept on this device (and used at once for the episode
  // playing), and sent to the service for every other device.
  void reportFound(
    String imdb,
    int season,
    int episode,
    double sure, {
    (double, double)? intro,
    (double, double)? credits,
    String method = 'matched',
  }) {
    final mine = printable;
    unawaited(
      app.skipStore.report(
        app.api,
        imdb: imdb,
        season: season,
        episode: episode,
        intro: intro == null ? null : (start: intro.$1, end: intro.$2),
        credits: credits == null ? null : (start: credits.$1, end: credits.$2),
        method: method,
        confidence: sure,
        length: mine != null && mine.season == season && mine.episode == episode
            ? player.state.duration.inMilliseconds / 1000
            : null,
      ),
    );
    if (mounted &&
        mine != null &&
        mine.season == season &&
        mine.episode == episode) {
      setState(() => listed = listedTimes());
    }
  }

  // --- Subtitles synced by ear (subtitle_sync.dart) ---

  // What was heard of this copy: its loudness every tenth of a second it played.
  final heardSound = Heard();
  Timer? listenTimer;
  // The meter's reading at a moment is of the sound a little ahead of the place the player shows
  // (the sound is filtered before it's played): about 0.3 s, measured on Windows.
  static const meterLead = 0.3;
  // A subtitle is synced by itself once this much of the film has been heard, then tried again
  // each minute more until it's sure, up to a quarter of an hour.
  static const _firstSync = 180.0;
  double nextSyncAt = _firstSync;
  // The subtitle synced for this copy (not synced by itself again), and how things were before,
  // for Undo.
  String? syncedId;
  ({double delay, s.Subtitle subtitle, bool retimed})? beforeSync;
  // Subtitles a sync moved to another frame rate, or to a delay that changes part way, as files
  // of their own (by the subtitle's id): the one shown in place of the subtitle as made.
  final retimedFiles = <String, String>{};
  // Every synced file this player wrote, deleted as it closes.
  final syncedFiles = <String>{};
  bool get retimedNow =>
      inPlayer != null && retimedFiles.containsKey(inPlayer!.id);
  bool syncing = false;
  // What the sync did last, for the menu.
  String syncNote = '';
  // The address and headers the player was given for the copy playing (through the lane, the
  // lane's), for fingerprinting its sound (printSource).
  String? handedAddress;
  Map<String, String> handedHeaders = const {};

  // The meter is in the sound's filters, and read ten times a second, only while it's wanted: a
  // subtitle that can be synced by ear is chosen and hasn't been synced yet (nor given up on), or
  // a sync was asked for from the menu. Otherwise every film was measured for nothing.
  bool meterAsked = false;

  bool get meterWanted {
    final c = chosen;
    // Also while the copy is still opening (a subtitle chosen as the film starts): the meter
    // goes in then, before there's any sound for its change of filters to break.
    if (c == null || !syncable(c)) return false;
    return meterAsked || (syncedId != c.id && nextSyncAt <= 900);
  }

  // The engine's meter and its readings made to follow [meterWanted]: asked each second, as a
  // film starts, a subtitle is chosen and a copy takes over.
  void followMeter() {
    if (!mounted) return;
    final want = meterWanted, e = engine;
    // Once in, the meter stays in for this engine (it passes the sound through untouched, at
    // little cost): only its readings stop. Taking it out rebuilt the sound's filters mid-film,
    // which on a phone clicks or drops the sound for a moment.
    if (!want) return stopListening();
    if (e.meter) {
      if (listenTimer == null) startListening();
      return;
    }
    unawaited(
      e.setMeter(want).then((_) {
        if (mounted && identical(e, engine) && want) startListening();
      }),
    );
  }

  void stopListening() {
    listenTimer?.cancel();
    listenTimer = null;
  }

  void startListening() {
    stopListening();
    // Not while out of sight: picked up again on return (onShown).
    if (!engine.listening || hiddenNow) return;
    listenTimer = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (!mounted || !started || !playing || waitingSince != null) return;
      final at = player.state.position.inMilliseconds / 1000;
      final loud = await engine.loudness();
      // The sound delay plays the sound that much after the picture, so what the meter hears at
      // a moment of the picture is the film's sound from that much before it.
      if (loud != null)
        heardSound.add(at + meterLead - prefs.number('audioDelay'), loud);
    });
  }

  static bool syncable(s.Subtitle x) => !x.id.startsWith('track:');

  void syncTick() {
    final c = chosen;
    if (syncing || c == null || !syncable(c) || syncedId == c.id) return;
    final heard = heardSound.seconds;
    if (heard < nextSyncAt || nextSyncAt > 900) return;
    nextSyncAt = heard + 60;
    unawaited(syncSubtitles());
  }

  // Compares the subtitle in use, and the others offered in its language (not under Data Saver),
  // with what was heard, and moves to the best fit: the subtitle that fits best (another only
  // when clearly better), its delay, and its frame rate. [asked]: from the menu, so each outcome
  // is said; by itself, only a change is.
  Future<void> syncSubtitles({bool asked = false}) async {
    final current = chosen;
    void tell(String text) {
      if (!mounted) return;
      setState(() => syncNote = text);
      if (asked) flash(text);
    }

    if (current == null) return tell('Turn subtitles on first');
    if (!syncable(current))
      return tell('Subtitles inside the file are made for it already');
    if (!engine.meterPossible) {
      return tell(
        'The sound goes to the receiver untouched, so it can’t be listened to here',
      );
    }
    if (!engine.listening) {
      // The meter was off (nothing to sync, or synced already): on now, for this sync.
      final tried = engine.meter;
      meterAsked = true;
      followMeter();
      return tell(
        tried
            ? 'This player can’t listen to the sound to sync by'
            : 'Listening. Ready after a minute of the film',
      );
    }
    if (syncing) return;
    setState(() {
      syncing = true;
      syncNote = 'Syncing…';
    });
    // The sync belongs to the copy it was heard on: one that opened meanwhile has been heard of
    // afresh, and gets its own.
    final copy = loads;
    bool gone() => !mounted || copy != loads;
    try {
      if (heardSound.seconds < 60)
        return tell('Listening. Ready after a minute of the film');
      // By itself, the one in use and one other: each one more is a long search on a phone.
      final others = dataSaverNow()
          ? const <s.Subtitle>[]
          : [
              for (final g in groups)
                if (g.lang == current.lang)
                  ...g.items.where((x) => x.id != current.id && syncable(x)),
            ].take(asked ? 5 : 1);
      final candidates = [current, ...others];
      final texts = <String?>[];
      for (final x in candidates) {
        texts.add(await _subtitleText(x));
        if (gone()) return;
      }
      final loud = heardSound.copy();
      final fits = await Isolate.run(() {
        final speech = loud.speech();
        return [
          for (final text in texts)
            text == null ? null : subFitOf(cuesOf(text), speech),
        ];
      });
      if (gone() || chosen?.id != current.id) return;
      var best = 0;
      for (var i = 1; i < fits.length; i++) {
        if (!sure(fits[i])) continue;
        if (!sure(fits[best]) ||
            fits[i]!.fit > fits[best]!.fit + (best == 0 ? 0.08 : 0)) {
          best = i;
        }
      }
      final fit = fits[best];
      if (!sure(fit)) return tell('Can’t tell yet. Listening on');
      // A delay that changes part way, where enough was heard apart to tell.
      final text = texts[best]!;
      final whole = fit!;
      final steps = await Isolate.run(
        () => stepsOf(cuesOf(text), loud.speech(), whole),
      );
      if (gone() || chosen?.id != current.id) return;
      await applySync(
        candidates[best],
        fit,
        text,
        steps: steps,
        asked: asked,
        copy: copy,
      );
    } finally {
      if (mounted) setState(() => syncing = false);
    }
  }

  Future<String?> _subtitleText(s.Subtitle x) async {
    try {
      final path = await subtitleFile(x);
      if (path == null) return null;
      final u = Uri.tryParse(path);
      final bytes =
          await (u != null && u.isScheme('file') ? File.fromUri(u) : File(path))
              .readAsBytes();
      try {
        return utf8.decode(bytes);
      } on FormatException {
        return latin1.decode(bytes);
      }
    } on Object {
      return null;
    }
  }

  Future<void> applySync(
    s.Subtitle x,
    SubFit fit,
    String text, {
    ({double ratio, List<({double at, double delay})> steps})? steps,
    required bool asked,
    required int copy,
  }) async {
    bool gone() => !mounted || copy != loads || chosen?.id != x.id;
    final before = (
      delay: prefs.delayOf(delayKey),
      subtitle: chosen!,
      retimed: retimedNow,
    );
    if (x.id != chosen?.id) await pick(x);
    if (gone()) return;
    if (fit.ratio != 1.0 || steps != null) {
      // Made for another frame rate, or for a cut whose delay changes part way: its times moved
      // to this copy's, as a file of its own (a delay that changes is in the file itself).
      final ratio = steps?.ratio ?? fit.ratio;
      final folder = await getTemporaryDirectory();
      final kind = text.trimLeft().startsWith('WEBVTT') ? 'vtt' : 'srt';
      // Named for this player too: the mini player and a full one may sync the same subtitle.
      final file = File(
        '${folder.path}/watcher-sub-synced-${identityHashCode(this)}-${s.streamKey(x.url)}.$kind',
      );
      syncedFiles.add(file.path);
      await file.writeAsString(
        steps == null
            ? retimed(text, ratio)
            : retimedBy(text, (c) {
                final at = c * ratio;
                return at + delayAt(steps.steps, at + steps.steps.first.delay);
              }),
      );
      if (gone()) return;
      // Kept for this subtitle while the film plays, so another copy opened later shows the same
      // retimed file with the delay saved beside it ([pick]).
      retimedFiles[x.id] = file.path;
      inPlayer = x;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(file.path, title: x.label, language: x.lang),
      );
    } else if (retimedFiles.remove(x.id) != null) {
      // Retimed by a sync before, and now fitted as made: the file as made again, as the delay
      // found is for it.
      final path = await subtitleFile(x);
      if (path == null || gone()) return;
      inPlayer = x;
      await player.setSubtitleTrack(
        SubtitleTrack.uri(path, title: x.label, language: x.lang),
      );
    }
    if (gone()) return;
    final delay = steps != null ? 0.0 : (fit.delay * 10).round() / 10;
    prefs.setDelay(delayKey, delay);
    await setSubtitleDelay(delay);
    syncedId = x.id;
    beforeSync = before;
    final same =
        delay == before.delay && fit.ratio == 1.0 && x.id == before.subtitle.id;
    final moved = same
        ? 'already in time'
        : steps != null
        ? 'moved in ${steps.steps.length} parts, '
              '${steps.steps.map((p) => '${p.delay.toStringAsFixed(1)} s').join(', then ')}'
        : delay == 0
        ? 'moved'
        : 'moved ${delay.abs().toStringAsFixed(1)} s ${delay > 0 ? 'later' : 'earlier'}';
    final other = x.id != before.subtitle.id
        ? ', to another that fits better'
        : '';
    final said = 'Subtitles synced to the voices: $moved$other';
    if (!mounted) return;
    setState(() => syncNote = said);
    if (asked || !same) flash(said);
  }

  // Back to the subtitle and delay from before the sync; not synced by itself again.
  Future<void> undoSync() async {
    final u = beforeSync;
    if (u == null) return;
    beforeSync = null;
    if (u.subtitle.id != chosen?.id || (retimedNow && !u.retimed)) {
      final synced = chosen;
      if (synced != null && (synced.id != u.subtitle.id || !u.retimed)) {
        retimedFiles.remove(synced.id);
      }
      inPlayer = null;
      await pick(u.subtitle);
    }
    prefs.setDelay(delayKey, u.delay);
    await setSubtitleDelay(u.delay);
    if (!mounted) return;
    setState(() => syncNote = 'Sync undone');
    flash('Subtitles back as they were');
  }

  // The subtitle C would turn on, put in the player ahead and not drawn (see [inPlayer]), so C
  // only starts drawing it: no download then, no reading of the film again, and the line being
  // spoken shows at once, as the player already has it. An add-on's file is fetched for it (a
  // small one), except under Data Saver, where C fetches it. A track inside the file is left to
  // the player's own choice as the file opens (Engine's slang): one chosen now would make it
  // read the film again.
  Future<void> primeSubtitles() async {
    if (!mounted || !started || chosen != null) return;
    final likely = toTurnOn;
    if (likely == null ||
        inPlayer?.id == likely.id ||
        likely.id.startsWith('track:'))
      return;
    if (likely.lang == 'own' || dataSaverNow() || _priming == likely.id) return;
    _priming = likely.id;
    final copy = loads;
    final String? path;
    try {
      path = await subtitleFile(likely);
    } finally {
      _priming = null;
    }
    // Turned on meanwhile (pick uses this same file), closed, or moved to another copy (which
    // makes it ready again as it plays).
    if (!mounted ||
        path == null ||
        chosen != null ||
        inPlayer != null ||
        copy != loads)
      return;
    inPlayer = likely;
    await player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: likely.label, language: likely.lang),
    );
  }

  bool get subtitlesOnOffer => toTurnOn != null;

  // The subtitle [primeSubtitles] is putting in the player.
  String? _priming;

  // Each add-on subtitle's file on this device, fetched once for the film (by id): C, the
  // language put back at the start, another copy and the syncer all use
  // the one fetch. One that failed is let go, so the next ask tries again.
  final _subtitleFiles = <String, Future<String?>>{};

  Future<String?> subtitleFile(s.Subtitle x) {
    if (x.lang == 'own') return Future.value(x.url);
    return _subtitleFiles[x.id] ??= s
        .fetchSubtitle(app.api, x)
        .then(
          (path) {
            if (path == null) _subtitleFiles.remove(x.id);
            return path;
          },
          onError: (Object e) {
            _subtitleFiles.remove(x.id);
            return null;
          },
        );
  }

  // The moment the add-ons' subtitles are listed, while the copy is still opening: the subtitle
  // the film will show (the one in use, or the one C turns on) is fetched, so it shows with the
  // first line rather than a moment after the film starts. Not under Data Saver unless subtitles
  // are on (then they're needed anyway).
  void fetchSubtitlesAhead() {
    if (dataSaverNow() && !subtitlesOn) return;
    final likely = chosen ?? toTurnOn;
    if (likely != null && !likely.id.startsWith('track:'))
      unawaited(subtitleFile(likely));
  }

  // The subtitle keys (C on a computer): off, or on in the language last chosen (English unless
  // another was), then English, then the first on offer. Each press says what it did: a line
  // shows only while someone speaks, so a quiet moment would look like nothing happened, and a
  // second press would turn them off again. With none on offer yet, they go on once the add-ons'
  // arrive ([subtitlesAsked]); the language chosen for the next film stays as it was.
  void toggleSubtitles() {
    if (chosen != null) {
      subtitlesAsked = false;
      flash('Subtitles off');
      return unawaited(pick(null));
    }
    final first = toTurnOn;
    if (first == null) {
      subtitlesAsked = true;
      return flash('No subtitles yet. They’ll go on if some arrive');
    }
    subtitlesAsked = false;
    final name = first.lang == 'file' || first.lang == 'own'
        ? first.label
        : s.languageName(first.lang);
    flash(
      name == null || name.isEmpty ? 'Subtitles on' : 'Subtitles on, $name',
    );
    unawaited(pick(first));
  }

  // C was pressed before any subtitles were on offer.
  bool subtitlesAsked = false;

  void addOwnSubtitle(String path, String name) {
    final entry = s.Subtitle(
      id: 'own-$name',
      url: path,
      lang: 'own',
      label: name,
      release: name,
    );
    setState(() => own.insert(0, entry));
    unawaited(pick(entry));
  }

  // When the sleep timer set last runs out, for the whole app: the next episode keeps counting
  // down to the same moment rather than losing it.
  static DateTime? _sleepAt;
  static int _sleepChosen = 0;
  // The sleep timer set for the end of this episode (or film): it stops there, rather than
  // going on to the next. For this one only.
  bool sleepAtEnd = false;
  Timer? fadeTimer;
  // The sound fades out over this much before the sleep timer pauses the film.
  static const _fadeFor = Duration(seconds: 8);

  // [minutes]: 0 for off, endOfEpisode for the end of this episode.
  static const endOfEpisode = -1;

  void setSleep(int minutes) {
    stopFade();
    sleepAtEnd = minutes == endOfEpisode;
    _sleepAt = minutes > 0
        ? DateTime.now().add(Duration(minutes: minutes))
        : null;
    _sleepChosen = minutes > 0 ? minutes : 0;
    if (sleepAtEnd) {
      sleepTimer?.cancel();
      setState(() => sleep = endOfEpisode);
      // Chosen during "Next episode starts in": the next one doesn't open. At the film's end
      // already, the timer has done its work; at the credits, it stops when the film ends.
      if (countdown != null) {
        stayHere();
        if (player.state.completed) sleptAtEnd();
      }
      return;
    }
    followSleep();
  }

  // What the menu says of the sleep timer: Off, the time left, or the end of this episode.
  String get sleepLeft {
    if (sleepAtEnd)
      return ep != null ? 'End of this episode' : 'End of this film';
    final at = _sleepAt;
    if (at == null) return 'Off';
    final seconds = at.difference(DateTime.now()).inSeconds;
    return seconds < 60
        ? 'Under a minute left'
        : '${(seconds / 60).ceil()} min left';
  }

  // The sound back to its level, after a fade or when the timer is changed during one.
  void stopFade() {
    fadeTimer?.cancel();
    fadeTimer = null;
    if (engine.fade == 1) return;
    engine.fade = 1;
    unawaited(engine.applyVolume());
  }

  // The sound turned down towards silence, [share] of it left (1 to 0).
  void fadeTo(double share) {
    final level = share.clamp(0.0, 1.0);
    if ((engine.fade - level).abs() < 0.02) return;
    engine.fade = level;
    unawaited(engine.applyVolume());
  }

  // The episode ended with the sleep timer set for its end: it stays stopped.
  void sleptAtEnd() {
    sleepAtEnd = false;
    stopFade();
    setState(() => sleep = 0);
    flash('Sleep timer: stopped at the end');
  }

  // Counts down to the sleep timer's moment, if one is set: the film pauses then, and the timer
  // shows Off again.
  void followSleep() {
    sleepTimer?.cancel();
    final at = _sleepAt;
    final left = at?.difference(DateTime.now());
    if (at == null || left == null || left <= Duration.zero) {
      _sleepAt = null;
      if (mounted) setState(() => sleep = 0);
      return;
    }
    if (mounted) setState(() => sleep = _sleepChosen);
    // The last few seconds, the sound fades out, so the pause doesn't wake anyone.
    fadeTimer?.cancel();
    fadeTimer = Timer(left > _fadeFor ? left - _fadeFor : Duration.zero, () {
      fadeTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || _sleepAt != at) return stopFade();
        final rest = at.difference(DateTime.now());
        fadeTo(rest.inMilliseconds / _fadeFor.inMilliseconds);
      });
    });
    sleepTimer = Timer(left, () async {
      fadeTimer?.cancel();
      fadeTimer = null;
      // Let go of meanwhile (the box it was set in closed): nothing to pause.
      if (_sleepAt != at) return stopFade();
      _sleepAt = null;
      if (!mounted) return;
      // The episode ended into "Next episode starts in": the next one doesn't start by itself.
      if (countdown != null) stayHere();
      // A copy still opening (the next episode, another copy) starts paused rather than playing.
      if (!started) asleep = true;
      setState(() => sleep = 0);
      flash('Sleep timer: paused');
      await player.pause();
      // Paused first, then the sound's level back, for whenever it's played again.
      stopFade();
    });
  }

  // Every second: the time left shows in the menu, and the sound fades over the end of an
  // episode the sleep timer stops at.
  void followSleepEnd() {
    if (_sleepAt != null && (tab == 'main' || tab == 'sleep')) setState(() {});
    if (!sleepAtEnd) return;
    final left = player.state.duration - player.state.position;
    if (playing && player.state.duration > Duration.zero && left < _fadeFor) {
      fadeTo(left.inMilliseconds / _fadeFor.inMilliseconds);
    } else if (left >= _fadeFor) {
      // Gone back from the end: the sound as it was.
      stopFade();
    }
  }

  // The sleep timer ran out while a copy opened: it's paused as it starts.
  bool asleep = false;

  Future<void> readDetails({bool always = false}) async {
    if ((tab != 'info' && !always) || !mounted) return;
    final found = <String, String>{};
    for (final name in const [
      'video-format',
      'hwdec-current',
      'audio-codec-name',
      'audio-params/hr-channels',
      'audio-out-params/hr-channels',
      'current-ao',
      'demuxer-cache-duration',
      'frame-drop-count',
    ]) {
      found[name] = await engine.read(name);
    }
    if (mounted) setState(() => details = found);
  }

  // The aspect ratio button: the best for this screen, the whole picture, cropped to fill the
  // screen, stretched, then the usual ratios, each named for a moment as it's chosen. Every film
  // starts on the best.
  static const frames = [
    ('Best for this screen', 'auto', ''),
    ('Original', 'contain', ''),
    ('Fill screen', 'cover', ''),
    ('Stretch', 'fill', ''),
    ('16:9', 'contain', '16:9'),
    ('4:3', 'contain', '4:3'),
    ('21:9', 'contain', '21:9'),
  ];

  int get frameAt => frames.indexWhere(
    (f) =>
        f.$2 == prefs.get<String>('fit') && f.$3 == prefs.get<String>('aspect'),
  );

  void cycleFrame() {
    final next = frames[(frameAt + 1) % frames.length];
    prefs.set({'fit': next.$2, 'aspect': next.$3});
    flash(next.$1);
    setState(() {});
  }

  // The keys that seek by being held (runSeek), forward or back.
  static final _seekKeys = {
    LogicalKeyboardKey.arrowLeft: false,
    LogicalKeyboardKey.arrowRight: true,
    LogicalKeyboardKey.mediaRewind: false,
    LogicalKeyboardKey.mediaFastForward: true,
    LogicalKeyboardKey.gameButtonLeft1: false,
    LogicalKeyboardKey.gameButtonRight1: true,
  };

  static bool _skipKey(LogicalKeyboardKey key, String? character) {
    if (_seekKeys.containsKey(key)) return true;
    if ({
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.end,
      LogicalKeyboardKey.pageUp,
      LogicalKeyboardKey.pageDown,
    }.contains(key)) {
      return true;
    }
    final c = (character ?? '').toLowerCase();
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return false;
    }
    return c.length == 1 && 'jl,.0123456789'.contains(c);
  }

  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) {
      // A seek key let go: the target built up while it was held is gone to. On a TV it lands a
      // moment later (the run's own timer, runSeek), so Back just after letting go can still call
      // it off (cancelSeekRun), as on Apple TV; going at once left Back nothing to cancel. A
      // keyboard's arrows land as they're let go.
      if (seekRun != null && _seekKeys.containsKey(e.logicalKey)) {
        if (!onTv) endSeekRun();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    // A TV remote's Back comes as a key too (Android 12 and before), ahead of Back itself
    // (onBack): bringing the controls up here made Back's "hide the controls first" see them up
    // and only hide them again, so a playing film couldn't be left. Back is onBack's alone. Nor
    // are Shift, Ctrl, Alt or a TV's volume keys anything of the player's: they leave the
    // controls as they are.
    if (leavesKey(key)) return KeyEventResult.ignored;
    noteViewer();
    final focused = FocusManager.instance.primaryFocus;
    // Typing in a box in the menu (a subtitle search, a time to jump to) is typing, not
    // shortcuts. Escape still closes the menu from there.
    final typing = typingInBox();
    if (typing && key != LogicalKeyboardKey.escape)
      return KeyEventResult.ignored;
    if (typing) focused?.unfocus();
    // With a menu open and one of its rows chosen with the keyboard, the arrows, Space and
    // Enter move through and pick in the menu instead of seeking or pausing. Esc and a
    // controller's B still step back out of it, and Start or the Menu key close it.
    if (tab.isNotEmpty &&
        focused != focus &&
        !typing &&
        !_menuKeys.contains(key)) {
      return KeyEventResult.ignored;
    }
    // Windows' media controls hear the media keys themselves; acting here too would do each
    // press twice.
    if (SystemMedia.shared.takesMediaKeys && _mediaKeys.contains(key)) {
      return KeyEventResult.handled;
    }
    // A skip (the arrows, J and L, a number, Home and End, a chapter, a frame) shows only where it
    // lands, as the time or the still over the timeline: the controls come up for it only if
    // they were up already. Any other key the player answers brings them up; one it doesn't
    // (Alt alone, a letter with no shortcut) leaves them be.
    final bringsUp = !_skipKey(key, e.character) || shown;
    final result = actOnKey(e, key);
    if (result == KeyEventResult.handled && bringsUp) reveal();
    return result;
  }

  // Keys the player leaves to others (onKey): Back, the modifiers held for a shortcut, and the
  // volume keys (a TV's volume stays the TV's; a phone's come through onVolumeKey).
  static bool leavesKey(LogicalKeyboardKey key) => _notOurs.contains(key);

  static final _notOurs = {
    LogicalKeyboardKey.goBack,
    LogicalKeyboardKey.browserBack,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.audioVolumeUp,
    LogicalKeyboardKey.audioVolumeDown,
    LogicalKeyboardKey.audioVolumeMute,
  };

  // What a key pressed over the film does (onKey, which brings the controls up after).
  KeyEventResult actOnKey(KeyEvent e, LogicalKeyboardKey key) {
    // A held key repeats seeking and volume; anything that switches on and off happens once.
    final held = e is KeyRepeatEvent;
    final repeats = {
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.gameButtonLeft1,
      LogicalKeyboardKey.gameButtonRight1,
      LogicalKeyboardKey.mediaFastForward,
      LogicalKeyboardKey.mediaRewind,
    }.contains(key);
    if (held && !repeats) return KeyEventResult.handled;
    final keys = HardwareKeyboard.instance;
    final by = keys.isControlPressed
        ? 60
        : keys.isShiftPressed
        ? 3
        : prefs.skipSeconds;
    // A controller's Up and Down work as a TV remote's, on every device: the menu, and the time.
    // Its right stick has the volume.
    final tvKeys = onTv || fromPad(e);
    if (key == LogicalKeyboardKey.f11 ||
        (keys.isAltPressed &&
            (key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter))) {
      // F11 and Alt+Enter, as in other players, besides f.
      unawaited(toggleFullscreen());
    } else if (_seekKeys[key] case final forward?) {
      runSeek(forward, by, repeat: held);
    } else if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp) {
      toChapter(key == LogicalKeyboardKey.pageDown);
    } else if (key == LogicalKeyboardKey.backspace) {
      // Backspace leaves the film, as the arrow at the top does (Esc no longer does).
      leave();
    } else if (key == LogicalKeyboardKey.home) {
      seekTo(Duration.zero);
    } else if (key == LogicalKeyboardKey.end) {
      seekTo(player.state.duration - const Duration(seconds: 5));
    } else if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      unawaited(togglePlay());
    } else if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      // A remote's OK, or Enter, takes the button on screen; with none, it plays or pauses. On
      // "Next episode starts in" or "Still watching?", that's the next episode: playing would
      // start the finished one again from the beginning.
      if (countdown != null && nextHref != null) {
        playNextNow();
      } else if (ended) {
        watchAgain();
      } else if (skipped != null) {
        undoSkip();
      } else if (skipShown != null) {
        skipPart();
      } else if (nextShown != null) {
        goNext();
      } else {
        unawaited(togglePlay());
      }
    } else if (key == LogicalKeyboardKey.gameButtonX) {
      unawaited(togglePlay());
    } else if (key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.gameButtonRight2) {
      toEpisode(true);
    } else if (key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.gameButtonLeft2) {
      toEpisode(false);
    } else if (key == LogicalKeyboardKey.closedCaptionToggle ||
        key == LogicalKeyboardKey.gameButtonY) {
      toggleSubtitles();
    } else if (key == LogicalKeyboardKey.mediaAudioTrack ||
        key == LogicalKeyboardKey.gameButtonThumbLeft) {
      nextSound();
    } else if (key == LogicalKeyboardKey.gameButtonThumbRight) {
      // Pressing the right stick does nothing in the player (a page goes back to its top), and is
      // kept from the page under it. Only Android reads controllers.
    } else if (key == LogicalKeyboardKey.info ||
        key == LogicalKeyboardKey.gameButtonSelect) {
      flash(
        [
          if (heading.isNotEmpty) heading,
          if (ep != null) s.episodeLabel(ep!),
          '${formatClock(player.state.position.inSeconds)} of '
              '${formatClock(player.state.duration.inSeconds)}',
        ].nonNulls.join(', '),
      );
    } else if (tvKeys && key == LogicalKeyboardKey.arrowUp && held) {
      // Up held down opens the menu once, not again and again.
    } else if (key == LogicalKeyboardKey.gameButtonStart ||
        key == LogicalKeyboardKey.contextMenu ||
        (tvKeys && key == LogicalKeyboardKey.arrowUp)) {
      // A TV's Up, Menu or a controller's Start: the player's menu, worked with the arrows.
      setState(() => tab = tab.isEmpty ? 'main' : '');
    } else if (tvKeys && key == LogicalKeyboardKey.arrowDown) {
      // Down on a TV shows the time and the controls; the TV keeps its own volume.
      flash(formatClock(player.state.position.inSeconds));
    } else if (key == LogicalKeyboardKey.arrowUp) {
      nudgeVolume(0.05);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      nudgeVolume(-0.05);
    } else if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.gameButtonB) {
      // A step back: out of "Next episode starts in" (staying), out of the menu; then the first
      // press pauses a playing film and the next leaves the player (fullscreen with it), so one
      // pressed once too often only pauses.
      if (cancelSeekRun()) {
        // A skip being held or made is called off: the film stays where it was.
      } else if (countdown != null) {
        stayHere();
      } else if (tab.isNotEmpty) {
        setState(() => tab = menuParent[tab] ?? '');
      } else if (playing && !ended) {
        togglePlay();
        reveal();
        flash(
          key == LogicalKeyboardKey.gameButtonB
              ? 'Paused. Press B again to leave'
              : 'Paused. Press Esc again to leave',
        );
      } else {
        leave();
      }
    } else {
      // Ctrl, Cmd or Alt with a letter is the system's or the window's (Ctrl+C, Cmd+W), not the
      // letter's own shortcut.
      final k = HardwareKeyboard.instance;
      if (k.isControlPressed || k.isMetaPressed || k.isAltPressed)
        return KeyEventResult.ignored;
      final Map<String, VoidCallback> actions = {
        ' ': togglePlay,
        'k': togglePlay,
        'j': () => skipBy(-prefs.skipSeconds),
        'l': () => skipBy(prefs.skipSeconds),
        // One frame at a time, paused (as YouTube and mpv).
        ',': () => unawaited(frameStep(false)),
        '.': () => unawaited(frameStep(true)),
        '<': () => stepSpeed(-1),
        '>': () => stepSpeed(1),
        'c': toggleSubtitles,
        for (var n = 0; n <= 9; n++)
          '$n': () => seekTo(player.state.duration * (n / 10)),
        'f': toggleFullscreen,
        'm': toggleMute,
        // Shift+P and Shift+N: the episode before and the next.
        'p': () => k.isShiftPressed ? episodeKey(false) : togglePip(),
        '[': () => stepSpeed(-1),
        ']': () => stepSpeed(1),
        // Subtitles smaller and larger, and the sound earlier and later.
        '{': () => sizeSubtitles(-10),
        '}': () => sizeSubtitles(10),
        '-': () => delaySound(-0.05),
        '+': () => delaySound(0.05),
        '=': () => setSpeed(1),
        'v': toggleSubtitles,
        'g': () => moveSubtitles(-0.1),
        'h': () => moveSubtitles(0.1),
        // The same list as the button beside the volume (frames).
        'a': cycleFrame,
        if (skipShown != null) 's': skipPart,
        'n': () => episodeKey(true),
        't': () => flash(formatClock(player.state.position.inSeconds)),
        '?': () => unawaited(showControls()),
      };
      final action = actions[(e.character ?? '').toLowerCase()];
      if (action == null) return KeyEventResult.ignored;
      action();
    }
    return KeyEventResult.handled;
  }

  // One frame back or forward: the film pauses first (said to a room, as any pause is), and mpv
  // shows the frame next to the one showing. Not on a stream that can't skip.
  // The pause lands first: a step asked while the film still plays was lost, or played on.
  Future<void> frameStep(bool forward) async {
    if (!started || noSeek) return;
    // A pause of its own, not togglePlay: during "Next episode starts in" that plays the next one.
    if (playing) {
      tellRoom(playing: false);
      await player.pause();
    }
    if (!mounted) return;
    await engine.command([forward ? 'frame-step' : 'frame-back-step']);
  }

  // The keys that work in the menu as well as on the film.
  static final _menuKeys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.gameButtonB,
    LogicalKeyboardKey.gameButtonStart,
    LogicalKeyboardKey.contextMenu,
  };

  // The Controls page (every key and button Watcher answers), over the film: from ? and the
  // menu's Keyboard shortcuts.
  Future<void> showControls() async {
    if (tab.isNotEmpty) setState(() => tab = '');
    final size = MediaQuery.sizeOf(context);
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Tone.surface2,
        insetPadding: const EdgeInsets.all(Space.s4),
        child: SizedBox(
          width: min(760.0, size.width),
          height: size.height * 0.85,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.all(Space.s2),
                  child: MenuHead(
                    title: '',
                    onClose: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              const Expanded(
                child: SingleChildScrollView(child: ControlsPage()),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && tab.isEmpty) focus.requestFocus();
  }

  // N and Shift+N, Shift+P: the next episode or the one before, or a word that there's none.
  void episodeKey(bool next) {
    final href = next ? nextHref : previousHref;
    if (href != null) return goEpisode(href);
    flash(
      ep == null
          ? 'A film has no episodes'
          : next
          ? 'This is the last episode'
          : 'This is the first episode',
    );
  }

  void sizeSubtitles(int by) {
    final size = (prefs.number('subSize') + by).clamp(60, 250).round();
    prefs.set({'subSize': size});
    // Subtitles mpv draws (picture and styled ones) at the same size.
    unawaited(scaleMpvSubtitles());
    flash('Subtitle size $size%');
  }

  // The sound's delay for this device's speakers or headphones (Settings > Sound).
  void delaySound(double by) {
    final next =
        ((prefs.number('audioDelay') + by).clamp(-1.0, 1.0) * 100).round() /
        100;
    prefs.set({'audioDelay': next});
    unawaited(engine.set('audio-delay', '$next'));
    flash(
      next == 0
          ? 'Sound in time'
          : 'Sound ${next > 0 ? '+' : ''}${next.toStringAsFixed(2)} s',
    );
  }

  // --- Per title (C5, C6, C14) ---

  // Whether subtitles show for this title (a series, or a film): its own choice, or the last
  // one made anywhere for a title not chosen for yet.
  bool get subtitlesOn =>
      ((prefs.values['subtitlesFor'] as Map?)?[widget.slug] as bool?) ??
      prefs.get<bool>('subtitles');

  void setSubtitlesOn(bool on) {
    final all = {...((prefs.values['subtitlesFor'] as Map?) ?? const {})}
      ..remove(widget.slug);
    all[widget.slug] = on;
    while (all.length > 300) {
      all.remove(all.keys.first);
    }
    prefs.set({'subtitlesFor': all, 'subtitles': on});
  }

  // The subtitle delay's key: this title's, for the subtitle in use, so another version (whose
  // timing is its own) starts from its own delay.
  String get delayKey => chosen == null ? saveAs : '$saveAs|${chosen!.id}';

  // A sound track chosen here: kept for this title (its language, and its name, as a film can
  // have two in one language, a commentary say), and taken again after a copy switch or on
  // coming back to it.
  void chooseSound(AudioTrack t) {
    unawaited(player.setAudioTrack(t));
    if (t.language != null) prefs.set({'audioLang': t.language});
    final all = {...((prefs.values['soundsFor'] as Map?) ?? const {})}
      ..remove(widget.slug);
    all[widget.slug] = {'lang': t.language ?? '', 'title': t.title ?? ''};
    while (all.length > 300) {
      all.remove(all.keys.first);
    }
    prefs.set({'soundsFor': all});
    if (mounted) setState(() => playingAudio = t.id);
  }

  // The sound track chosen for this title, again, as a copy plays.
  void restoreSound() {
    final kept = (prefs.values['soundsFor'] as Map?)?[widget.slug];
    final tracks = audioTracks;
    if (kept is! Map || tracks.length < 2) return;
    final lang = '${kept['lang'] ?? ''}', title = '${kept['title'] ?? ''}';
    final same = tracks.where((t) => (t.language ?? '') == lang);
    final pick =
        same.where((t) => (t.title ?? '') == title).firstOrNull ??
        same.firstOrNull;
    if (pick == null || pick.id == player.state.track.audio.id) return;
    unawaited(player.setAudioTrack(pick));
  }

  // The remote's Audio key: the next sound track, named as it changes.
  void nextSound() {
    final tracks = audioTracks;
    if (tracks.length < 2) return flash('This stream has one sound track');
    final now = player.state.track.audio;
    final at = tracks.indexWhere((t) => t.id == now.id);
    final next = tracks[(at + 1) % tracks.length];
    chooseSound(next);
    flash(
      'Sound: ${next.title ?? (next.language == null ? 'track ${next.id}' : s.languageName(next.language!))}',
    );
  }

  static final _mediaKeys = {
    LogicalKeyboardKey.mediaPlayPause,
    LogicalKeyboardKey.mediaPlay,
    LogicalKeyboardKey.mediaPause,
    LogicalKeyboardKey.mediaTrackNext,
    LogicalKeyboardKey.mediaTrackPrevious,
    LogicalKeyboardKey.mediaFastForward,
    LogicalKeyboardKey.mediaRewind,
  };

  // A click plays or pauses at once, and a second one soon after makes it fullscreen.
  // In the small window, the double click goes back to the full window. A third click starts
  // over rather than counting as a second double click.
  void onClick() {
    if (tab.isNotEmpty) return setState(() => tab = '');
    final twice = clicks.add(DateTime.now());
    // In a room, a click is told to it only once it's clear it wasn't the first of a double
    // click, which plays and pauses back here and would do the same to everyone.
    _roomClick?.cancel();
    unawaited(togglePlay(room: !inRoom));
    if (twice) {
      unawaited(toggleFullscreen());
    } else if (inRoom) {
      _roomClick = Timer(const Duration(milliseconds: 350), tellRoom);
    }
  }

  Timer? _roomClick;

  // The wheel turns the volume over the picture only. With a menu open, it scrolls the menu,
  // and a list under the pointer always gets it first.
  void onWheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || tab.isNotEmpty) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      wheel += (event as PointerScrollEvent).scrollDelta.dy;
      if (wheel.abs() < 100) return;
      nudgeVolume(-wheel.sign * 0.05);
      wheel = 0;
    });
  }

  // Watcher is closing: the sound stops with the window, and the place is kept before the
  // account is sent what changed.
  void closingApp() {
    if (!appClosing.value || !mounted) return;
    unawaited(player.pause());
    save();
    feedHealth();
    prefs.flush();
  }

  @override
  void dispose() {
    // Closed before the first picture: kept as such, with what had happened so far.
    if (movie != null)
      keepStart(started ? 'no picture' : 'left before it started');
    appClosing.removeListener(closingApp);
    Live.shared.room.removeListener(onRoom);
    SystemMedia.shared.ducked.removeListener(onDucked);
    if (Live.shared.player == this) Live.shared.player = null;
    save();
    zoom.dispose();
    feedHealth();
    prefs.flush();
    unawaited(app.flushSync());
    healthRead.dispose();
    stallTimer?.cancel();
    _downloadPressureTimer?.cancel();
    if (_downloadPressure) app.downloads.setPlaybackPressure(this, false);
    stalled.dispose();
    for (final s in _engineSubs) {
      unawaited(s.cancel());
    }
    frozen.value?.dispose();
    frozen.dispose();
    // Subtitles synced to this film, written for the player: no longer needed.
    for (final path in syncedFiles) {
      unawaited(File(path).delete().then((_) {}, onError: (Object _) {}));
    }
    // And each subtitle fetched for it (streams.dart's fetchSubtitle), its own file.
    for (final fetched in _subtitleFiles.values) {
      unawaited(
        fetched
            .then((path) async {
              if (path != null && s.fetchedSubtitle(path))
                await File(path).delete();
            })
            .then((_) {}, onError: (Object _) {}),
      );
    }
    Lane.shared.release(handedAddress);
    // A copy the lane opened that the engine was never given (closed while it opened).
    final pending = pendingLane;
    if (pending != null && pending != handedAddress)
      Lane.shared.discard(pending);
    stopTorrent(after: const Duration(seconds: 8));
    for (final t in [
      hide,
      stall,
      noticeTimer,
      osdTimer,
      ticker,
      listenTimer,
      saver,
      sleepTimer,
      nextTimer,
      torrentTimer,
      fadeTimer,
      volumeTimer,
      resumedTimer,
      seekRunTimer,
      _roomClick,
      tapRunTimer,
      skippedTimer,
      _lightLater,
    ]) {
      t?.cancel();
    }
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
    BackSteps.remove(onBack);
    app.netSpeed.stopTesting(this);
    // Every platform has one (initState): a computer's left behind kept the whole closed player
    // in memory, as the binding holds on to it.
    life?.dispose();
    if (Platform.isAndroid) {
      AndroidHost.pip.removeListener(onAndroidPip);
      unawaited(AndroidHost.setPip(auto: false));
      unawaited(AndroidHost.keepScreenOn(false));
      // Not when the next episode is opening: it matches the screen again itself, and clearing
      // it between made the TV change its picture twice, black each time.
      if (Platform.isAndroid &&
          !widget.mini &&
          !widget.router.path.startsWith('/watch/')) {
        unawaited(AndroidHost.clearFrameRate());
      }
      // The next episode keeps a brightness swiped to; closing the player gives it back.
      if (_carriedLight == null || widget.mini) {
        unawaited(AndroidHost.setBrightness(-1));
      } else {
        // Closed some other way than leave(): with no player in the full window soon after,
        // the screen's own brightness is given back.
        Future<void>.delayed(const Duration(milliseconds: 1500), () {
          if (_full > 0) return;
          _carriedLight = null;
          unawaited(AndroidHost.setBrightness(-1));
        });
      }
    }
    windowModes.removeListener(onWindowMode);
    HardwareKeyboard.instance.removeHandler(onMiniKey);
    HardwareKeyboard.instance.removeHandler(onLostKey);
    Controllers.shared.rightStick.removeListener(onStick);
    stickVolume?.cancel();
    // Back upright outside the player; the next episode's player is already open when this one
    // closes, so it keeps the screen free, and the window fullscreen or small as it was. A film
    // in the mini player wants the window and the screen as the pages have them, so a player
    // closing while one is in the box (the next episode there, or the box closed) leaves them so
    // too; and one in the box closing as another film opens in full leaves them to that one.
    final stillWatching = widget.router.path.startsWith('/watch/');
    _open--;
    _players.remove(this);
    if (!widget.mini) _full--;
    app.playersOpen.value = _open;
    // Another player still open (the mini player, or the next episode) takes over following the
    // room, and keeps the screen on while it plays.
    final left = _players.isEmpty ? null : _players.last;
    if (left != null && left.mounted) {
      if (Live.shared.player == null && left.opened == null)
        Live.shared.player = left;
      if (Platform.isAndroid) left.followPlaying(left.playing);
    }
    // The last player gone, or the mini player's box closed (its X, or another film taking over
    // from it): the sleep timer and the brightness swiped to were for that sitting, as with
    // leave(). The next episode in the box keeps them.
    if (_open == 0 || (widget.mini && MiniPlayer.shared.docked == null))
      _carriedLight = null;
    // The last player gone: languages chosen elsewhere are everything's again. (The next
    // episode opens before this one closes, so it keeps the series.)
    if (_open == 0) {
      prefs.series = null;
      prefs.anime = false;
    }
    // Nothing playing any more: the lock screen and the media keys let it go.
    if (_open == 0) unawaited(SystemMedia.shared.clear());
    // The next episode's player, open already, has the volume buttons now.
    if (Platform.isAndroid) {
      if (AndroidHost.onVolumeKey == onVolumeKey)
        AndroidHost.onVolumeKey = null;
      if (_open == 0) unawaited(AndroidHost.volumeKeys(open: false));
    }
    unawaited(() async {
      // The window's own state: a player closed while the window was still going fullscreen
      // would otherwise leave it so.
      if (!stillWatching) await leaveWindowModes();
      if (Platform.isAndroid && !stillWatching) {
        // Told by the whole screen, not this window, which split screen or the small window may
        // have left small.
        await AndroidHost.measure();
        await SystemChrome.setPreferredOrientations(
          AndroidHost.restingOrientations,
        );
      }
    }());
    focus.dispose();
    unawaited(preview?.dispose());
    // An opened file is let go once the engine has stopped reading it.
    final file = opened;
    unawaited(
      engine.dispose().whenComplete(
        () => file == null ? null : OpenedFiles.close(file),
      ),
    );
    super.dispose();
  }

  // The film's picture keeps its place as the player moves into the mini player and back, so the
  // video isn't set up again.
  final pictureKey = GlobalKey();

  Widget picture(Size size) => KeyedSubtree(
    key: pictureKey,
    child: ListenableBuilder(
      listenable: Listenable.merge([prefs, zoom]),
      builder: (_, _) => _Picture(page: this, size: size),
    ),
  );

  // The film in the box over the pages (mini_player.dart): no keys, menus or window buttons.
  Widget miniPlayer() => LayoutBuilder(
    builder: (_, box) {
      final area = box.biggest;
      return ValueListenableBuilder<bool>(
        valueListenable: stalled,
        builder: (_, held, _) => MiniFrame(
          picture: picture(area),
          subtitles: Stack(
            fit: StackFit.expand,
            children: [
              ListenableBuilder(
                listenable: prefs,
                builder: (_, _) =>
                    _Subtitles(page: this, size: area, small: true),
              ),
              // "Next episode starts in" and "Still watching?" in the box too, small.
              if (countdown != null && nextHref != null)
                _MiniUpNext(page: this),
            ],
          ),
          progress: StreamBuilder<Duration>(
            stream: player.stream.position,
            builder: (_, _) {
              final state = player.state;
              final total = state.duration.inMilliseconds;
              return MiniProgress(
                part: total == 0 ? 0 : state.position.inMilliseconds / total,
              );
            },
          ),
          playing: playing,
          loading: loadingShown || (held && !filmMoving),
          onPlay: () {
            noteViewer();
            unawaited(togglePlay());
          },
          onExpand: toFull,
          onClose: () {
            noteViewer();
            MiniPlayer.shared.close();
          },
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final m = movie;
    if (m == null && opened == null) {
      return widget.mini
          ? const SizedBox.shrink()
          : NotFoundPage(router: widget.router);
    }
    // However it came to nothing playing (no copies, none answering, no connection), the viewer
    // goes back with a line saying so.
    if (failed && !gaveUp)
      WidgetsBinding.instance.addPostFrameCallback((_) => giveUp());
    if (widget.mini) return miniPlayer();
    final size = MediaQuery.sizeOf(context);
    final touch = touchOf(context);
    if (androidPip) {
      return ColoredBox(
        color: Tone.screen,
        child: Stack(
          fit: StackFit.expand,
          children: [
            picture(size),
            ListenableBuilder(
              listenable: prefs,
              builder: (_, _) => _Subtitles(page: this, size: size),
            ),
          ],
        ),
      );
    }
    final sub = [
      if (ep != null) s.episodeLabel(ep!),
      stream?.name ?? (ep == null && m?.year != null ? '${m!.year}' : null),
    ].nonNulls.join(', ');
    // With the menu closed, the keyboard belongs to the player: a row of the menu that had it is
    // gone, and Space should play or pause rather than go nowhere.
    if (tab.isEmpty && !focus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Not under a dialog opened over the player (the Controls page, a question): taking the
        // keyboard from it there sent a TV's D-pad to the film, seeking it.
        if (mounted &&
            tab.isEmpty &&
            !focus.hasFocus &&
            !typingInBox() &&
            (ModalRoute.of(context)?.isCurrent ?? true)) {
          focus.requestFocus();
        }
      });
    }
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: onKey,
      child: MouseRegion(
        cursor: shown ? SystemMouseCursors.basic : SystemMouseCursors.none,
        onHover: (e) {
          // Only a mouse that moved: Windows reports a move when the cursor is hidden as the
          // controls go, which brought them straight back.
          if ((e.position - _lastHover).distance < 2) return;
          _lastHover = e.position;
          _movedAt = DateTime.now();
          noteViewer();
          reveal();
        },
        child: Listener(
          onPointerSignal: onWheel,
          onPointerDown: (e) {
            noteViewer();
            // The mouse's side Back button: a step back, as Back anywhere (the menu, fullscreen,
            // then the film).
            if (e.buttons == kBackMouseButton) onBack();
          },
          onPointerUp: (_) {
            if (tab.isEmpty && !typingInBox()) focus.requestFocus();
          },
          child: ColoredBox(
            color: Tone.screen,
            child: Stack(
              fit: StackFit.expand,
              children: [
                picture(size),
                if (touch)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTouchTap,
                    onDoubleTapDown: (e) => tapAt = e.localPosition.dx,
                    onDoubleTap: onTouchDoubleTap,
                    onTapUp: (e) => tapAt = e.localPosition.dx,
                    onScaleStart: onDragStart,
                    onScaleUpdate: onScaleUpdate,
                    onScaleEnd: onScaleEnd,
                    onLongPressStart: (_) => onHoldStart(),
                    onLongPressEnd: (_) => onHoldEnd(),
                    onLongPressCancel: onHoldEnd,
                  )
                else
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onClick,
                    // The right button opens the menu, as in other players; not in the small
                    // window, which has no room for it.
                    onSecondaryTap: pip
                        ? null
                        : () => setState(() => tab = tab.isEmpty ? 'main' : ''),
                    // Held, twice as fast while held, as under touch.
                    onLongPressStart: (_) => onHoldStart(),
                    onLongPressEnd: (_) => onHoldEnd(),
                    onLongPressCancel: onHoldEnd,
                    // Two fingers on a computer's touchscreen pinch even before the app has
                    // switched to touch (it does on the first touch, under this gesture).
                    onScaleStart: (_) => zoomBase = zoom.value,
                    onScaleUpdate: (e) {
                      if (e.pointerCount >= 2) pinch(e.scale);
                    },
                  ),
                ListenableBuilder(
                  listenable: prefs,
                  builder: (_, _) => _Subtitles(page: this, size: size),
                ),
                // Under the bars, so Back and the other controls stay in reach during it.
                if (countdown != null && nextHref != null) _UpNext(page: this),
                if (shown || !playing) ...[
                  if (pip)
                    _PipBar(page: this)
                  else ...[
                    // The picture fills the whole screen; the controls keep clear of a phone's
                    // camera cutout and rounded corners, while their shade reaches the edges.
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: MouseRegion(
                        onEnter: (_) => overBars = true,
                        onExit: (_) => overBars = false,
                        child: _BarHeight(
                          onHeight: (h) => barHeights(top: h),
                          child: _TopBar(page: this, title: heading, sub: sub),
                        ),
                      ),
                    ),
                    // Not under the menu where it rises from the bottom (a phone, a short
                    // window): it would cover the bar's buttons, half there and half not.
                    if (tab.isEmpty || !menuFromBottom(size))
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: MouseRegion(
                          onEnter: (_) => overBars = true,
                          onExit: (_) => overBars = false,
                          child: _BarHeight(
                            onHeight: (h) => barHeights(bottom: h),
                            child: _BottomBar(page: this),
                          ),
                        ),
                      ),
                  ],
                ],
                if (loadingShown) const Center(child: _Loading()),
                // Held for 2×, or another copy taking over, said small at the top.
                if (holdingFast || (switchingCopy && !started))
                  Positioned(
                    top: belowTopBar,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: _Pill(
                        icon: holdingFast ? Icons.fast_forward : Icons.sync,
                        text: holdingFast ? '2×' : 'Switching…',
                      ),
                    ),
                  ),
                if (tapRun != null) _TapRipple(page: this),
                if (skipped != null && !pip) _SkippedNote(page: this),
                if (volumeShown != null) _VolumeShown(page: this),
                if (ghost != null) _SeekGhost(page: this),
                if (resumedAt != null && !pip && !ended)
                  _ActionNote(
                    text: 'Resumed at ${formatClock(resumedAt!.inSeconds)}',
                    action: 'Start over',
                    onAction: startOver,
                    controls: shown || !playing,
                  ),
                if (ended && !pip) _Ended(page: this),
                ValueListenableBuilder<bool>(
                  valueListenable: stalled,
                  builder: (_, held, _) => held && !filmMoving
                      ? const Center(child: _Loading())
                      : const SizedBox.shrink(),
                ),
                // Under the title bar while it shows, so a long one doesn't cover the title
                // and Back.
                if (osd.isNotEmpty)
                  Positioned(
                    top: (shown || !playing) && !pip
                        ? belowTopBar + Space.s3
                        : Space.s10,
                    left: Space.s6,
                    right: Space.s6,
                    child: Center(child: _Osd(osd)),
                  ),
                if (notice.isNotEmpty && !failed)
                  Positioned(
                    bottom: aboveBottomBar,
                    left: 0,
                    right: 0,
                    child: Center(child: _Toast(page: this)),
                  ),
                // Keyed, and kept while the small window, or the menu on a phone, hides it, so the
                // controls coming and going above it in this list don't make the buttons anew.
                // Off a phone they move beside the menu while it's open.
                if (skipShown != null || nextShown != null)
                  Positioned.fill(
                    key: const ValueKey('skips'),
                    child: Visibility(
                      visible:
                          !pip &&
                          (tab.isEmpty ||
                              !phoneLayout(MediaQuery.sizeOf(context))),
                      maintainState: true,
                      maintainAnimation: true,
                      child: SafeArea(
                        child: Stack(children: [_SkipCorner(page: this)]),
                      ),
                    ),
                  ),
                if (tab.isNotEmpty) PlayerMenu(page: this),
                if (!pip && !fullscreen && (shown || !playing))
                  const Positioned(top: 0, right: 0, child: WindowButtons()),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Picture extends StatelessWidget {
  const _Picture({required this.page, required this.size});

  final WatchPageState page;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final p = page.prefs;
    return StreamBuilder<VideoParams>(
      stream: page.player.stream.videoParams,
      builder: (_, snapshot) {
        final v = snapshot.data ?? page.player.state.videoParams;
        var chosen = p.get<String>('fit');
        if (chosen == 'auto') {
          chosen = bestFit(
            aspect: p.get<String>('aspect'),
            width: (v.dw ?? 0).toDouble(),
            height: (v.dh ?? 0).toDouble(),
            screenWidth: size.width,
            screenHeight: size.height,
          );
        }
        final fit = switch (chosen) {
          'cover' => BoxFit.cover,
          'fill' => BoxFit.fill,
          _ => BoxFit.contain,
        };
        final zoom = page.zoom.value;
        final (x, y) = pictureScale(
          aspect: p.get<String>('aspect'),
          width: (v.dw ?? 0).toDouble(),
          height: (v.dh ?? 0).toDouble(),
        );
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..scaleByDouble(x * zoom, y * zoom, 1, 1),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Video(
                controller: page.engine.video,
                controls: NoVideoControls,
                fit: fit,
                subtitleViewConfiguration: const SubtitleViewConfiguration(
                  visible: false,
                ),
              ),
              // The last picture of the copy before, held over a switch (frozen).
              ValueListenableBuilder<ui.Image?>(
                valueListenable: page.frozen,
                builder: (_, still, _) => still == null
                    ? const SizedBox.shrink()
                    : RawImage(image: still, fit: fit),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Subtitles extends StatelessWidget {
  const _Subtitles({
    required this.page,
    required this.size,
    this.small = false,
  });

  final WatchPageState page;
  final Size size;
  // In the mini player: small, but still big enough to read.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final p = page.prefs;
    final color =
        _subtitleTints[p.get<String>('subTint')] ?? const Color(0xFFFFFFFF);
    final back = _subtitleBacks[p.get<String>('subBack')];
    final outline = p.get<String>('subEdge') == 'outline';
    final fontSize =
        (small
            ? (size.width / 360 * 12).clamp(11.0, 17.0)
            : (size.width / 1280).clamp(0.6, 1.6) * 30) *
        p.number('subSize') /
        100;
    return IgnorePointer(
      child: StreamBuilder<List<String>>(
        stream: page.player.stream.subtitle,
        builder: (_, snapshot) {
          final lines = snapshot.data ?? const [];
          final first = lines.firstOrNull ?? '';
          if (first.isEmpty || page.chosen == null || page.mpvDrawsChosen) {
            return const SizedBox.shrink();
          }
          TextStyle look(double size) =>
              textStyle(
                size: size,
                weight: 500,
                color: color,
                height: 1.3,
              ).copyWith(
                backgroundColor: back,
                shadows: back != null
                    ? null
                    : outline
                    ? subtitleOutline(size)
                    : const [Shadow(blurRadius: 4, color: Tone.screen)],
              );
          // Above the controls while they show, so a line paused on to read isn't under them.
          final lift =
              !small &&
                  p.number('subLine') > 50 &&
                  (page.shown || !page.playing)
              ? (touchOf(context) ? 120.0 : 110.0)
              : 0.0;
          return AnimatedPadding(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            padding: EdgeInsets.only(bottom: lift),
            child: Align(
              alignment: Alignment(0, p.number('subLine') / 50 - 1),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: small ? Space.s2 : Space.s10,
                ),
                child: Text.rich(
                  TextSpan(text: first, style: look(fontSize)),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.page, required this.title, required this.sub});

  final WatchPageState page;
  final String title, sub;

  // Out of fullscreen, Back keeps clear of a Mac's three buttons, and the title stops short of
  // the window's own buttons at the right. A double click on the bar goes in and out of
  // fullscreen, as on the picture; in fullscreen it doesn't move the window.
  @override
  Widget build(BuildContext context) => Container(
    padding:
        EdgeInsets.fromLTRB(
          page.fullscreen ? Space.s6 : max(Space.s6, macButtonsWidth),
          Space.s5,
          page.fullscreen ? Space.s6 : Space.s6 + buttonsWidth,
          Space.s16,
        ) +
        MediaQuery.paddingOf(context).copyWith(bottom: 0) +
        // A TV may crop its picture's edges: the controls keep 5% clear of them, as the pages do.
        (onTv ? tvOverscan.copyWith(bottom: 0) : EdgeInsets.zero),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color.fromRGBO(0, 0, 0, 0.7), Color(0x00000000)],
      ),
    ),
    child: Stack(
      children: [
        Positioned.fill(child: WindowDrag(onDoubleTap: page.toggleFullscreen)),
        Row(
          children: [
            Tap(
              onTap: page.leave,
              label: 'Back to $title',
              // Just the arrow; it dims a little until the pointer is on it.
              builder: (_, hover) => SizedBox(
                width: 44,
                height: 44,
                child: Icon(
                  Icons.arrow_back,
                  size: 24,
                  color: hover
                      ? Tone.print
                      : Tone.print.withValues(alpha: 0.85),
                ),
              ),
            ),
            const SizedBox(width: Space.s4),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle(weight: 600, height: 1.25),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textStyle(
                        size: TypeSize.fs15,
                        color: Tone.silver,
                        height: 1.3,
                      ),
                    ),
                ],
              ),
            ),
            // In a room: its code and how many are in it ("ABC 234 · 3"), which opens the room's
            // page of the menu (who's there, and leaving).
            ValueListenableBuilder<Room?>(
              valueListenable: Live.shared.room,
              builder: (_, room, _) => room == null || !page.inRoom
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(left: Space.s4),
                      child: RoomChip(
                        room: room,
                        onTap: () => page.refresh(() => page.tab = 'together'),
                      ),
                    ),
            ),
          ],
        ),
      ],
    ),
  );
}

// A room's code and how many are in it, in the player's top bar; amber while it waits for
// someone.
class RoomChip extends StatelessWidget {
  const RoomChip({super.key, required this.room, required this.onTap});

  final Room room;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final waiting = room.held.isNotEmpty;
    final label = '${roomCodeShown(room.code)} · ${room.members.length}';
    return Tap(
      onTap: onTap,
      label: 'Room ${room.code}, ${room.members.length} in it',
      builder: (_, hover) => Container(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.s3,
          vertical: Space.s1,
        ),
        decoration: BoxDecoration(
          color: Color.fromRGBO(255, 255, 255, hover ? 0.18 : 0.1),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.group,
              size: 16,
              color: waiting ? const Color(0xFFFFC266) : Tone.print,
            ),
            const SizedBox(width: Space.s2),
            Text(
              label,
              style: textStyle(size: TypeSize.fs13, weight: 600, height: 1.2),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tool extends StatelessWidget {
  const _Tool({
    required this.icon,
    required this.label,
    required this.onTap,
    this.on = false,
    this.child,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool on;
  // Drawn instead of the icon, when it needs more than one.
  final Widget? child;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    ring: 0,
    // 48 on a TV, pointed at from across the room.
    builder: (_, hover) => Container(
      width: onTv ? 48 : 44,
      height: onTv ? 48 : 44,
      decoration: BoxDecoration(
        color: hover || on ? const Color.fromRGBO(255, 255, 255, 0.1) : null,
        borderRadius: BorderRadius.circular(6),
      ),
      child: child ?? Icon(icon, size: 22, color: Tone.print),
    ),
  );
}

// The skip buttons show the "Skip by" setting: the system's own icons where they exist, and the
// same circular arrow with the number in it for the rest.
class _SkipIcon extends StatelessWidget {
  const _SkipIcon({required this.by, required this.back});

  final int by;
  final bool back;

  static const _back = {
    5: Icons.replay_5,
    10: Icons.replay_10,
    30: Icons.replay_30,
  };
  static const _forward = {
    5: Icons.forward_5,
    10: Icons.forward_10,
    30: Icons.forward_30,
  };

  @override
  Widget build(BuildContext context) {
    final own = (back ? _back : _forward)[by];
    if (own != null) return Icon(own, size: 22, color: Tone.print);
    return Stack(
      alignment: Alignment.center,
      children: [
        Transform.flip(
          flipX: !back,
          child: const Icon(Icons.replay, size: 26, color: Tone.print),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Text('$by', style: textStyle(size: 8, weight: 700, height: 1)),
        ),
      ],
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final tab = page.tab;
    final inSubtitles = const [
      'subtitles',
      'versions',
      'sublang',
      'timing',
      'style',
    ].contains(tab);
    final inAudio = tab == 'audio';
    void menu(String view, bool inMenu) {
      page.refresh(() => page.tab = inMenu ? '' : view);
      page.reveal();
    }

    return Container(
      padding:
          const EdgeInsets.fromLTRB(Space.s3, Space.s16, Space.s3, Space.s3) +
          MediaQuery.paddingOf(context).copyWith(top: 0) +
          (onTv ? tvOverscan.copyWith(top: 0) : EdgeInsets.zero),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color.fromRGBO(0, 0, 0, 0.8), Color(0x00000000)],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // An upright phone's row of tools leaves no room for the time, so it goes above the bar.
          if (narrow)
            Padding(
              padding: const EdgeInsets.only(left: Space.s3, bottom: Space.s1),
              child: _Times(page: page),
            ),
          _Health(page: page),
          _SeekBar(page: page),
          // Only the buttons that fit (bottom_tools.dart): a small window or a larger display
          // size leaves out the ones that are also in the menu first.
          LayoutBuilder(
            builder: (context, box) {
              final fit = bottomTools(
                width: box.maxWidth,
                phone: phone,
                touch: touchOf(context),
                narrow: narrow,
                seek: !page.noSeek,
                hasNext: page.nextHref != null,
                android: Platform.isAndroid,
                // A phone goes into the system's small window by itself on leaving the app.
                phoneHeld: page.phoneHeld,
              );
              return Row(
                children: [
                  _Tool(
                    icon: page.playing ? Icons.pause : Icons.play_arrow,
                    label: page.playing ? 'Pause' : 'Play',
                    onTap: page.togglePlay,
                  ),
                  if (fit.skip) ...[
                    for (final back in const [true, false])
                      _Tool(
                        icon: Icons.replay,
                        label:
                            '${back ? 'Back' : 'Forward'} ${page.prefs.skipSeconds} seconds',
                        onTap: () => page.skipBy(
                          (back ? -1 : 1) * page.prefs.skipSeconds,
                        ),
                        child: _SkipIcon(
                          by: page.prefs.skipSeconds,
                          back: back,
                        ),
                      ),
                  ],
                  if (fit.next)
                    _Tool(
                      icon: Icons.skip_next,
                      label: 'Next episode',
                      onTap: () => page.goEpisode(page.nextHref!),
                    ),
                  if (fit.sound)
                    _Sound(page: page, phone: phone, slider: fit.slider),
                  const SizedBox(width: Space.s2),
                  Expanded(
                    child: narrow
                        ? const SizedBox.shrink()
                        : _Times(page: page),
                  ),
                  // The subtitles and the sound track, each a button of its own (both also in
                  // Options).
                  if (fit.subtitles)
                    _Tool(
                      icon: Icons.closed_caption_outlined,
                      label: 'Subtitles',
                      on: inSubtitles,
                      onTap: () => menu('subtitles', inSubtitles),
                    ),
                  if (fit.audio)
                    _Tool(
                      icon: Icons.audiotrack_outlined,
                      label: 'Audio',
                      on: inAudio,
                      onTap: () => menu('audio', inAudio),
                    ),
                  _Tool(
                    icon: Icons.settings_outlined,
                    label: 'Options',
                    on: tab.isNotEmpty && !inSubtitles && !inAudio,
                    onTap: () => menu(
                      'main',
                      tab.isNotEmpty && !inSubtitles && !inAudio,
                    ),
                  ),
                  if (fit.pip)
                    _Tool(
                      icon: Icons.picture_in_picture_alt_outlined,
                      // A TV keeps the system's own small window.
                      label: onTv ? 'Picture in picture' : 'Mini player',
                      onTap: page.togglePip,
                    ),
                  if (!page.phoneHeld)
                    _Tool(
                      icon: page.fullscreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen,
                      label: page.fullscreen ? 'Exit fullscreen' : 'Fullscreen',
                      onTap: page.toggleFullscreen,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

// How the film is doing, over the timeline at the right: how much is loaded ahead, and how fast
// it's coming against how fast it plays, with a small light beside it (health.dart): green
// playing smoothly, amber only just keeping up, red struggling or stopped to load lately.
// Nothing until there's something to say.
class _Health extends StatelessWidget {
  const _Health({required this.page});

  final WatchPageState page;

  static String say(double ahead, double arriving, double? need) {
    final loaded = ahead >= 90
        ? '${(ahead / 60).round()} min loaded'
        : '${ahead.round()} s loaded';
    if (need == null || need <= 0 || arriving <= 0) return loaded;
    final times = arriving / need;
    if (times >= 1.15) {
      return '$loaded, coming in ${times >= 10 ? times.round() : times.toStringAsFixed(1)}× as fast as it plays';
    }
    if (times >= 0.95) return '$loaded, coming in just fast enough';
    return '$loaded, coming in slower than it plays';
  }

  // The light's colours: muted, to sit quietly by the line.
  static const _lights = {
    Light.green: (Color(0xFF6FBF73), 'Playing smoothly'),
    Light.amber: (Color(0xFFE2B04A), 'Only just keeping up'),
    Light.red: (Color(0xFFE0625A), 'Struggling to keep up'),
  };

  // Whether the line shows: only for amber or red, or while the film has stopped to load.
  static bool shownFor(Light? light, {required bool waiting}) =>
      waiting || light == Light.amber || light == Light.red;

  // Redrawn at each reading (readHealth), not with the film's place, which stands still while
  // it's paused or stopped to load.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: page.healthRead,
    builder: (_, _) {
      if (!page.underWay || page.loadedAhead <= 0)
        return const SizedBox.shrink();
      final light = page.stream?.addon == 'This device'
          ? null
          : _lights[page.health.light];
      // Only when something's wrong: the film only just keeping up, struggling, or stopped to
      // load. Stream details has the whole reading.
      if (!shownFor(page.health.light, waiting: page.waitingSince != null)) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(right: Space.s3, bottom: Space.s1),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: Text(
                say(page.loadedAhead, page.arriving, page.neededSpeed),
                textAlign: TextAlign.right,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle(
                  size: TypeSize.fs13,
                  color: Tone.silver,
                  height: 1.2,
                ),
              ),
            ),
            if (light != null) ...[
              const SizedBox(width: Space.s2),
              Semantics(
                label: light.$2,
                child: Tooltip(
                  message: light.$2,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: light.$1,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );
}

// What the clock by the timeline says ([mode], prefs' clock): how far it's played and the
// length ("12:03 / 45:00"), the time left at the speed playing ("32:57 left"), or when it ends
// ("Ends at 23:41", or "Ends at 11:41 pm" on a 12-hour clock). While the length isn't known yet
// there's nothing to say, and a live stream, which never has one, shows how far it's played.
// The loading circle while a copy opens: not over the one before while it still plays on (a
// copy switch, said by a small "Switching…" instead), only once that one is gone (the engine has
// the new copy) or has stopped moving ([oldHeld]), when the viewer is really waiting. Once a copy
// plays, the circle goes by its time moving instead (checkStall), but not before its first
// picture ([pictured]): a copy that has said its length can take half a minute more to draw it.
bool loadingCircle({
  required bool started,
  required bool failed,
  required bool oldPlaying,
  required bool oldHeld,
  bool pictured = true,
}) =>
    !failed && (!started ? (!oldPlaying || oldHeld) : !pictured && !oldPlaying);

String clockText(
  String mode, {
  required int at,
  required int length,
  double speed = 1,
  DateTime? now,
  bool use24 = true,
}) {
  if (length <= 0) return at > 0 ? formatClock(at) : '';
  final left = max(0, length - at) / (speed > 0 ? speed : 1);
  switch (mode) {
    case 'left':
      return '${formatClock(left.round())} left';
    case 'ends':
      final end = (now ?? DateTime.now()).add(Duration(seconds: left.round()));
      final minute = end.minute.toString().padLeft(2, '0');
      if (use24)
        return 'Ends at ${end.hour.toString().padLeft(2, '0')}:$minute';
      final hour = end.hour % 12 == 0 ? 12 : end.hour % 12;
      return 'Ends at $hour:$minute ${end.hour < 12 ? 'am' : 'pm'}';
    default:
      return '${formatClock(at)} / ${formatClock(length)}';
  }
}

// The clock by the timeline; a tap moves it on to the next way of telling the time, which is
// remembered.
class _Times extends StatelessWidget {
  const _Times({required this.page});

  final WatchPageState page;

  static const _modes = ['elapsed', 'left', 'ends'];

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: page.player.stream.position,
    builder: (_, _) {
      final state = page.player.state;
      final mode = page.prefs.get<String>('clock');
      final text = clockText(
        mode,
        at: state.position.inSeconds,
        length: state.duration.inSeconds,
        speed: page.prefs.number('speed'),
        use24: MediaQuery.alwaysUse24HourFormatOf(context),
      );
      final next = _modes[(_modes.indexOf(mode) + 1) % _modes.length];
      return Align(
        alignment: Alignment.centerLeft,
        child: Tap(
          onTap: () {
            page.prefs.set({'clock': next});
            page.reveal();
          },
          ring: 0,
          label: const {
            'elapsed': 'Show the time left',
            'left': 'Show when it ends',
            'ends': 'Show the time played',
          }[mode],
          builder: (_, _) => Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: textStyle(size: TypeSize.fs15, height: 1.2),
          ),
        ),
      );
    },
  );
}

// A small note at the top of the picture: held for 2×, or another copy taking over.
class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.s3,
        vertical: Space.s1,
      ),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.6),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: Tone.print),
          const SizedBox(width: Space.s1),
          Text(
            text,
            style: textStyle(size: TypeSize.fs13, weight: 600, height: 1.3),
          ),
        ],
      ),
    ),
  );
}

// Double taps adding up on one side of the picture: a curved shade on that side, a ripple from
// each tap, and how far it went ("+30 s").
class _TapRipple extends StatelessWidget {
  const _TapRipple({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final run = page.tapRun;
    if (run == null) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final width = size.width * 0.36;
    final curve = Radius.elliptical(width, size.height / 2);
    final still = MediaQuery.disableAnimationsOf(context);
    return Positioned(
      top: 0,
      bottom: 0,
      left: run.forward ? null : 0,
      right: run.forward ? 0 : null,
      width: width,
      child: IgnorePointer(
        child: ClipRRect(
          borderRadius: run.forward
              ? BorderRadius.horizontal(left: curve)
              : BorderRadius.horizontal(right: curve),
          child: ColoredBox(
            color: const Color.fromRGBO(255, 255, 255, 0.08),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (!still)
                  TweenAnimationBuilder<double>(
                    key: ValueKey(page.taps),
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 450),
                    builder: (_, t, _) => Container(
                      width: width * 1.4 * t,
                      height: width * 1.4 * t,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color.fromRGBO(255, 255, 255, 0.18 * (1 - t)),
                      ),
                    ),
                  ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      run.forward ? Icons.fast_forward : Icons.fast_rewind,
                      size: 28,
                      color: Tone.print,
                    ),
                    const SizedBox(height: Space.s1),
                    Text(
                      '${run.forward ? '+' : '−'}${run.total} s',
                      style: textStyle(
                        size: TypeSize.fs15,
                        weight: 600,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// A note with one thing to do, bottom middle, for a few seconds: "Resumed at 42:10 · Start over".
class _ActionNote extends StatelessWidget {
  const _ActionNote({
    required this.text,
    required this.action,
    required this.onAction,
    required this.controls,
  });

  final String text, action;
  final VoidCallback onAction;
  final bool controls;

  @override
  Widget build(BuildContext context) => Positioned(
    left: Space.s6,
    right: Space.s6,
    bottom: controls ? (touchOf(context) ? 100 : 90) : Space.s10,
    child: SafeArea(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Container(
              padding: const EdgeInsets.only(left: Space.s3),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(0, 0, 0, 0.75),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Tone.ruleStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      text,
                      style: textStyle(size: TypeSize.fs15, height: 1.3),
                    ),
                  ),
                  Tap(
                    onTap: onAction,
                    label: action,
                    builder: (_, hover) => Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: Space.s3,
                        vertical: Space.s2,
                      ),
                      child: Text(
                        action,
                        style: textStyle(
                          size: TypeSize.fs15,
                          weight: 600,
                          height: 1.3,
                          color: hover ? Tone.print : Tone.silver,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

// Where a seek being built up will land (a held key, a swipe): a still from there where the copy
// allows, and "+2:30 → 41:10", over the middle of the timeline.
class _SeekGhost extends StatelessWidget {
  const _SeekGhost({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final g = page.ghost!;
    final by = g.by.inSeconds;
    final preview = page.preview;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 130,
      child: IgnorePointer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (preview != null)
              ValueListenableBuilder(
                valueListenable: preview.shown,
                builder: (_, shown, _) {
                  if (shown == null ||
                      (shown.at - g.to).abs() > const Duration(seconds: 20)) {
                    return const SizedBox.shrink();
                  }
                  return Container(
                    width: 240,
                    height: 135,
                    margin: const EdgeInsets.only(bottom: Space.s2),
                    decoration: BoxDecoration(
                      color: Tone.screen,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Tone.edgeTop),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Image.memory(
                      shown.image,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
                  );
                },
              ),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.s3,
                vertical: Space.s1,
              ),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(0, 0, 0, 0.75),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '${by < 0 ? '−' : '+'}${formatClock(by.abs())}  →  ${formatClock(g.to.inSeconds)}',
                style: textStyle(size: TypeSize.fs17, weight: 600, height: 1.3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// A film (or a series' last episode) played to its end: Watch again, or back to its page.
class _Ended extends StatelessWidget {
  const _Ended({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    // Only the buttons take touches and clicks: the controls around stay in reach.
    child: Center(
      child: Container(
        padding: const EdgeInsets.all(Space.s6),
        decoration: BoxDecoration(
          color: const Color.fromRGBO(0, 0, 0, 0.7),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Wrap(
          spacing: Space.s4,
          runSpacing: Space.s3,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PlayButton(label: 'Watch again', onTap: page.watchAgain),
            LinkButton(
              label: page.opened != null ? 'Back' : 'Back to ${page.heading}',
              onTap: page.leave,
            ),
          ],
        ),
      ),
    ),
  );
}

// "Skipped intro · Undo", bottom left, for a few seconds after an intro or recap was skipped
// by itself.
class _SkippedNote extends StatelessWidget {
  const _SkippedNote({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final kind = page.skipped?.kind == 'recap' ? 'recap' : 'intro';
    final controls = page.shown || !page.playing;
    return Positioned(
      left: Space.s6,
      bottom: controls ? (touchOf(context) ? 100 : 90) : Space.s10,
      child: SafeArea(
        child: Container(
          padding: const EdgeInsets.only(left: Space.s3),
          decoration: BoxDecoration(
            color: const Color.fromRGBO(0, 0, 0, 0.75),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Tone.ruleStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Skipped $kind',
                style: textStyle(size: TypeSize.fs15, height: 1.3),
              ),
              Tap(
                onTap: page.undoSkip,
                label: 'Undo, and watch the $kind',
                builder: (_, hover) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.s3,
                    vertical: Space.s2,
                  ),
                  child: Text(
                    'Undo',
                    style: textStyle(
                      size: TypeSize.fs15,
                      weight: 600,
                      height: 1.3,
                      color: hover ? Tone.print : Tone.silver,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// The speaker, and above it the player's own volume as an upright bar (_VolumeBar), as VLC
// has it: it shows while the pointer is on the speaker or the bar, or after a tap under touch,
// where holding the speaker mutes. A click mutes with a mouse. With no room in the row for it
// ([slider] 0) on a phone, a tap mutes.
class _Sound extends StatefulWidget {
  const _Sound({
    required this.page,
    required this.phone,
    this.slider = sliderWidth,
  });

  final WatchPageState page;
  final bool phone;
  final double slider;

  @override
  State<_Sound> createState() => _SoundState();
}

class _SoundState extends State<_Sound> {
  final link = LayerLink();
  final bar = OverlayPortalController();
  bool overSpeaker = false, overBar = false;
  Timer? closing;

  bool get offered => widget.slider > 0 && (touchOf(context) || !widget.phone);

  // The pointer came or went: the bar shows while it's on either, and goes a moment after.
  void hovered() {
    closing?.cancel();
    if (overSpeaker || overBar) {
      if (offered) bar.show();
      return;
    }
    closing = Timer(const Duration(milliseconds: 250), () {
      if (mounted && !overSpeaker && !overBar) bar.hide();
    });
  }

  @override
  void dispose() {
    closing?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final touch = touchOf(context);
    return ListenableBuilder(
      listenable: page.prefs,
      builder: (_, _) {
        final muted = page.muted;
        final volume = page.engine.volume;
        final icon = muted || volume == 0
            ? Icons.volume_off
            : volume < 0.5
            ? Icons.volume_down
            : Icons.volume_up;
        final speaker = touch && offered
            ? GestureDetector(
                onLongPress: page.toggleMute,
                child: _Tool(
                  icon: icon,
                  label: bar.isShowing ? 'Close volume' : 'Volume',
                  on: bar.isShowing,
                  onTap: () {
                    setState(bar.toggle);
                    page.reveal();
                  },
                ),
              )
            : _Tool(
                icon: icon,
                label: muted ? 'Unmute' : 'Mute',
                onTap: page.toggleMute,
              );
        return CompositedTransformTarget(
          link: link,
          child: OverlayPortal(
            controller: bar,
            overlayChildBuilder: (_) => CompositedTransformFollower(
              link: link,
              targetAnchor: Alignment.topCenter,
              followerAnchor: Alignment.bottomCenter,
              child: Align(
                alignment: Alignment.bottomCenter,
                widthFactor: 1,
                heightFactor: 1,
                child: MouseRegion(
                  onEnter: (_) {
                    overBar = true;
                    hovered();
                  },
                  onExit: (_) {
                    overBar = false;
                    hovered();
                  },
                  child: ListenableBuilder(
                    listenable: page.prefs,
                    builder: (_, _) => _VolumeCard(
                      label: '${(page.engine.volume * 100).round()}%',
                      device: page.deviceShown,
                      // Over the timeline, which sits between the buttons and the card.
                      lift: touchOf(context) ? 32 : 22,
                      child: _VolumeBar(
                        page: page,
                        value: page.muted ? 0 : page.engine.volume,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            child: MouseRegion(
              onEnter: touch
                  ? null
                  : (_) {
                      overSpeaker = true;
                      hovered();
                    },
              onExit: touch
                  ? null
                  : (_) {
                      overSpeaker = false;
                      hovered();
                    },
              child: speaker,
            ),
          ),
        );
      },
    );
  }
}

// The upright bar's card: the percentage over the bar, on the player's dark glass. With [device]
// (the device's own volume, 0 to 1), a third layer stands beside the player's two: the system's
// volume, which a step past 200% raises (or past 5% lowers), with its own percentage under it.
//
// The bar is at most 150 high, and a little over a third of the screen on a short one (a phone
// held sideways); the percentages shrink to fit at a large text size. [lift] keeps it clear of
// the timeline over the button it opens from.
class _VolumeCard extends StatelessWidget {
  const _VolumeCard({
    required this.label,
    required this.child,
    this.device,
    this.lift = 0,
  });

  final String label;
  final Widget child;
  final double? device;
  final double lift;

  @override
  Widget build(BuildContext context) {
    final system = device;
    final tall = min(150.0, MediaQuery.sizeOf(context).height * 0.35);
    return Container(
      width: system == null ? 60 : 100,
      padding: const EdgeInsets.symmetric(
        vertical: Space.s2,
        horizontal: Space.s1,
      ),
      margin: EdgeInsets.only(bottom: Space.s1 + lift),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.75),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Tone.ruleStrong),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: textStyle(size: TypeSize.fs13, weight: 600, height: 1.2),
            ),
          ),
          const SizedBox(height: Space.s1),
          SizedBox(
            height: tall,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                child,
                if (system != null)
                  Semantics(
                    label: 'Device volume',
                    value: '${(system * 100).round()}%',
                    child: SizedBox(
                      width: 36,
                      child: _VolumeBar(value: system, device: true),
                    ),
                  ),
              ],
            ),
          ),
          if (system != null) ...[
            const SizedBox(height: Space.s1),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'Device ${(system * 100).round()}%',
                maxLines: 1,
                style: textStyle(
                  size: TypeSize.fs13,
                  color: Tone.silver,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// The player's own volume, 0 to 200%, as one upright bar in two layers, filling from the
// bottom: up to 100% the first, then a second, brighter and thicker layer climbs the same bar
// again for 100% to 200% (at 150%: the bar full, and the second layer half way). A drag moves
// the volume by how far it goes, the bar's height being 100%, so going on past a full first
// layer fills the second, and going down empties the second first. A tap sets the layer in
// use to that point. With no [page] it only shows (the volume shown as it changes).
class _VolumeBar extends StatefulWidget {
  const _VolumeBar({this.page, required this.value, this.device = false});

  final WatchPageState? page;
  final double value;
  // The device's volume (0 to 1, one layer) rather than the player's.
  final bool device;

  @override
  State<_VolumeBar> createState() => _VolumeBarState();
}

class _VolumeBarState extends State<_VolumeBar> {
  double from = 0, moved = 0;

  static const _edge = 8.0;

  @override
  Widget build(BuildContext context) {
    final page = widget.page, value = widget.value;
    final painted = CustomPaint(
      painter: _VolumeLayers(value, edge: _edge, device: widget.device),
      size: Size(widget.device ? 36 : 44, double.infinity),
    );
    if (page == null) {
      return IgnorePointer(
        child: SizedBox(width: widget.device ? 36 : 44, child: painted),
      );
    }
    return Semantics(
      slider: true,
      label: 'Volume',
      value: '${(value * 100).round()}%',
      // A slider that can be moved says where it would go, or Flutter's semantics object.
      increasedValue: '${(min(2.0, value + volumeStep) * 100).round()}%',
      decreasedValue: '${(max(0.0, value - volumeStep) * 100).round()}%',
      onIncrease: () => page.setVolume(value + volumeStep),
      onDecrease: () => page.setVolume(value - volumeStep),
      child: LayoutBuilder(
        builder: (_, box) {
          final height = max(1.0, box.maxHeight - _edge * 2);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (e) {
              final at = (1 - (e.localPosition.dy - _edge) / height).clamp(
                0.0,
                1.0,
              );
              page.setVolume(value > 1 ? 1 + at : at, say: false);
            },
            onVerticalDragStart: (_) {
              from = value;
              moved = 0;
            },
            onVerticalDragUpdate: (e) {
              moved -= e.delta.dy / height;
              page.setVolume(from + moved, say: false);
              page.reveal();
            },
            child: SizedBox(width: 44, child: painted),
          );
        },
      ),
    );
  }
}

class _VolumeLayers extends CustomPainter {
  _VolumeLayers(this.value, {required this.edge, this.device = false});

  final double value, edge;
  final bool device;

  @override
  void paint(Canvas canvas, Size size) {
    final height = size.height - edge * 2,
        middle = size.width / 2,
        bottom = edge + height;
    void line(double to, double thick, Color color) => canvas.drawRRect(
      RRect.fromLTRBR(
        middle - thick / 2,
        bottom - height * to.clamp(0.0, 1.0),
        middle + thick / 2,
        bottom,
        Radius.circular(thick / 2),
      ),
      Paint()..color = color,
    );
    // The device's own layer: thinner, in the quieter colour, with a small square for its level,
    // so it reads as the system's and not a third of the player's.
    if (device) {
      line(1, 3, Tone.ruleStrong);
      line(value, 3, Tone.silver);
      final at = bottom - height * value.clamp(0.0, 1.0);
      canvas.drawRect(
        Rect.fromCenter(center: Offset(middle, at), width: 10, height: 10),
        Paint()..color = Tone.silver,
      );
      return;
    }
    final second = value > 1;
    line(1, 4, Tone.ruleStrong);
    // The first layer, quieter once the second climbs over it.
    line(value, 4, second ? Tone.silver : Tone.print);
    if (second) line(value - 1, 8, Tone.print);
    final at = bottom - height * (second ? value - 1 : value).clamp(0.0, 1.0);
    canvas.drawCircle(
      Offset(middle, at),
      second ? 8 : 7,
      Paint()..color = Tone.print,
    );
  }

  @override
  bool shouldRepaint(_VolumeLayers old) =>
      old.value != value || old.device != device;
}

// The volume as it changes (keys, the wheel, a swipe, a remote), at the side of the picture
// for a moment, as VLC shows it: the player's own as its two-layer bar, with the device's beside
// it while the player's is at an end (where a step moves the device's). On the right, where a
// phone's volume swipe is.
class _VolumeShown extends StatelessWidget {
  const _VolumeShown({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final shown = page.volumeShown;
    return Positioned(
      right: Space.s10,
      top: 0,
      bottom: 0,
      child: IgnorePointer(
        child: SafeArea(
          child: Center(
            child: AnimatedOpacity(
              opacity: page.volumeShowing ? 1 : 0,
              duration: Duration(milliseconds: page.volumeShowing ? 80 : 400),
              child: shown == null
                  ? const SizedBox.shrink()
                  : _VolumeCard(
                      label: '${(shown.app * 100).round()}%',
                      device: shown.device,
                      child: _VolumeBar(value: page.muted ? 0 : shown.app),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

// A thin line until the pointer comes to it.
class _SeekBar extends StatefulWidget {
  const _SeekBar({required this.page});

  final WatchPageState page;

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  double? hover;
  bool over = false;

  void seekAt(double dx, double width) {
    final d = widget.page.player.state.duration;
    widget.page.seekTo(d * (dx / width).clamp(0.0, 1.0));
  }

  double wheel = 0;

  // A still from the film over the time, where the point is in what's already loaded.
  Widget? still(PlayerState state, double at, double width, {double lift = 0}) {
    final preview = widget.page.preview;
    if (preview == null) return null;
    final time = state.duration * at;
    final loaded =
        time <= state.buffer &&
        time >= state.position - const Duration(minutes: 5);
    if (!loaded) return null;
    preview.want(time);
    return Positioned(
      left: (hover! - 80).clamp(0, width - 160),
      top: -30 - 96 - lift,
      child: ValueListenableBuilder(
        valueListenable: preview.shown,
        builder: (_, shown, _) {
          if (shown == null ||
              (shown.at - time).abs() > const Duration(seconds: 20)) {
            return const SizedBox.shrink();
          }
          return Container(
            width: 160,
            height: 90,
            decoration: BoxDecoration(
              color: Tone.screen,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: Tone.edgeTop),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.memory(
              shown.image,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              cacheWidth: 320,
            ),
          );
        },
      ),
    );
  }

  // The name of the chapter at [part] of the line (a film of [total] ms), when the copy names its
  // chapters; null between none, or for one with no name.
  String? chapterAt(int total, double part) {
    final list = widget.page.chapterList;
    if (list.isEmpty || total <= 0) return null;
    final at = total / 1000 * part.clamp(0.0, 1.0);
    String? name;
    for (final c in list) {
      if (c.start <= at) name = c.title.trim();
    }
    return name == null || name.isEmpty ? null : name;
  }

  // Under touch there's no pointer to rest on the bar, so the time shows while a finger drags it.
  void follow(double? dx) => setState(() {
    hover = dx;
    over = dx != null;
  });

  // Where a drag along the bar is, as a share of it, while it lasts. The film goes there once
  // it's let go, not at each move (each was a seek, new reads of the copy and a redraw);
  // meanwhile the time and the still show there, and the played line follows. With no stills
  // (a phone, a TV) the picture follows too, at most twice a second.
  double? dragPart;
  DateTime _lastSeek = DateTime(2000);

  void dragTo(double dx, double width, {required bool touch}) {
    final page = widget.page;
    final part = (dx / width).clamp(0.0, 1.0);
    setState(() {
      dragPart = part;
      hover = dx;
      if (touch) over = true;
    });
    page.reveal();
    if (page.preview != null) return;
    final now = DateTime.now();
    if (now.difference(_lastSeek) < const Duration(milliseconds: 500)) return;
    _lastSeek = now;
    page.seekTo(page.player.state.duration * part);
  }

  void dragEnd({required bool touch, bool cancelled = false}) {
    final part = dragPart;
    dragPart = null;
    _lastSeek = DateTime(2000);
    if (part != null && !cancelled)
      widget.page.seekTo(widget.page.player.state.duration * part);
    if (touch) {
      follow(null);
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final page = widget.page;
      final width = box.maxWidth;
      final touch = touchOf(context);
      return Opacity(
        opacity: page.noSeek ? 0.5 : 1,
        // The wheel over the timeline seeks, a "Skip by" a notch (the volume elsewhere).
        child: Listener(
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent || page.noSeek) return;
            GestureBinding.instance.pointerSignalResolver.register(e, (event) {
              wheel += (event as PointerScrollEvent).scrollDelta.dy;
              if (wheel.abs() < 100) return;
              page.skipBy((wheel.sign > 0 ? -1 : 1) * page.prefs.skipSeconds);
              wheel = 0;
              page.reveal();
            });
          },
          child: MouseRegion(
            cursor: page.noSeek
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
            onEnter: (_) => setState(() => over = true),
            onHover: (e) => setState(() => hover = e.localPosition.dx),
            onExit: (_) => setState(() {
              over = false;
              hover = null;
            }),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: page.noSeek
                  ? null
                  : (e) => seekAt(e.localPosition.dx, width),
              onHorizontalDragStart: page.noSeek
                  ? null
                  : (e) => dragTo(e.localPosition.dx, width, touch: touch),
              onHorizontalDragUpdate: page.noSeek
                  ? null
                  : (e) => dragTo(e.localPosition.dx, width, touch: touch),
              onHorizontalDragEnd: page.noSeek
                  ? null
                  : (_) => dragEnd(touch: touch),
              onHorizontalDragCancel: page.noSeek
                  ? null
                  : () => dragEnd(touch: touch, cancelled: true),
              child: SizedBox(
                height: touch ? 32 : 22,
                child: StreamBuilder<Duration>(
                  stream: page.player.stream.position,
                  builder: (_, _) {
                    final state = page.player.state;
                    final total = state.duration.inMilliseconds;
                    double part(Duration d) => total == 0
                        ? 0
                        : (d.inMilliseconds / total).clamp(0.0, 1.0);
                    final times = page.knownTimes;
                    return CustomPaint(
                      painter: _Bar(
                        played: dragPart ?? part(state.position),
                        loaded: part(state.buffer),
                        thick: over,
                        // Each chapter's start, as a notch in the line.
                        chapters: total == 0
                            ? const []
                            : [
                                for (final c in page.chapterList)
                                  if (c.start > 0) part(_ms(c.start)),
                              ],
                        // Where the intro and recap are, and where the credits start.
                        marks: total == 0
                            ? const []
                            : [
                                    for (final span in [
                                      times.recap,
                                      times.intro,
                                    ])
                                      ?span,
                                    if (times.credits case final c?)
                                      (
                                        start: c.start,
                                        end: c.end.isFinite
                                            ? c.end
                                            : total / 1000,
                                      ),
                                  ]
                                  .map(
                                    (x) =>
                                        (part(_ms(x.start)), part(_ms(x.end))),
                                  )
                                  .toList(),
                      ),
                      child: hover == null || total == 0
                          ? null
                          : Stack(
                              clipBehavior: Clip.none,
                              children: [
                                ?still(
                                  state,
                                  (hover! / width).clamp(0.0, 1.0),
                                  width,
                                  lift: chapterAt(total, hover! / width) == null
                                      ? 0
                                      : 24,
                                ),
                                // The chapter under the pointer, by name, over its time.
                                if (chapterAt(total, hover! / width)
                                    case final name?)
                                  Positioned(
                                    left: (hover! - 120).clamp(
                                      0,
                                      max(0.0, width - 240),
                                    ),
                                    width: min(240.0, width),
                                    top: -54,
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color.fromRGBO(
                                            0,
                                            0,
                                            0,
                                            0.8,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: textStyle(
                                            size: TypeSize.fs13,
                                            height: 1.2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Positioned(
                                  left: (hover! - 28).clamp(0, width - 56),
                                  top: -30,
                                  child: Container(
                                    width: 56,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 3,
                                    ),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: const Color.fromRGBO(0, 0, 0, 0.8),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      formatClock(
                                        (state.duration.inSeconds *
                                                (hover! / width))
                                            .round(),
                                      ),
                                      style: textStyle(
                                        size: TypeSize.fs13,
                                        height: 1.2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

Duration _ms(double seconds) =>
    Duration(milliseconds: (seconds * 1000).round());

class _Bar extends CustomPainter {
  _Bar({
    required this.played,
    required this.loaded,
    required this.thick,
    this.marks = const [],
    this.chapters = const [],
  });

  // Where chapters start, as shares of the line.
  final List<double> chapters;

  final double played, loaded;
  final bool thick;
  // Stretches marked on the line (the intro, a recap, the credits), from and to as shares of it.
  final List<(double, double)> marks;

  @override
  void paint(Canvas canvas, Size size) {
    final h = thick ? 5.0 : 3.0;
    final y = (size.height - h) / 2;
    void bar(double to, Color color) => canvas.drawRRect(
      RRect.fromLTRBR(0, y, size.width * to, y + h, const Radius.circular(2)),
      Paint()..color = color,
    );
    bar(1, const Color.fromRGBO(255, 255, 255, 0.24));
    bar(loaded, const Color.fromRGBO(255, 255, 255, 0.34));
    // Each marked stretch a warm tint over the line, with a notch where it starts and ends.
    for (final (from, to) in marks) {
      if (to <= from) continue;
      canvas.drawRect(
        Rect.fromLTRB(size.width * from, y, size.width * to, y + h),
        Paint()..color = const Color.fromRGBO(255, 214, 140, 0.45),
      );
      for (final x in [from, to]) {
        canvas.drawRect(
          Rect.fromLTWH(size.width * x - 1, y - 2, 2, h + 4),
          Paint()..color = const Color.fromRGBO(255, 226, 178, 0.9),
        );
      }
    }
    bar(played, Tone.print);
    // A chapter's start: a gap in the line.
    for (final x in chapters) {
      canvas.drawRect(
        Rect.fromLTWH(size.width * x - 1, y, 2, h),
        Paint()..color = const Color.fromRGBO(0, 0, 0, 0.7),
      );
    }
    if (thick) {
      canvas.drawCircle(
        Offset(size.width * played, size.height / 2),
        6.5,
        Paint()..color = Tone.print,
      );
    }
  }

  @override
  bool shouldRepaint(_Bar old) =>
      old.played != played ||
      old.loaded != loaded ||
      old.thick != thick ||
      !listEquals(old.marks, marks) ||
      !listEquals(old.chapters, chapters);
}

// The small window keeps only what it needs.
class _PipBar extends StatelessWidget {
  const _PipBar({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // A double click goes back to the full window, as on the picture.
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: 40,
        child: WindowDrag(onDoubleTap: page.toggleSmallWindow),
      ),
      Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _Tool(
              icon: page.playing ? Icons.pause : Icons.play_arrow,
              label: page.playing ? 'Pause' : 'Play',
              onTap: page.togglePlay,
            ),
            _Tool(
              icon: Icons.open_in_full,
              label: 'Back to the full window',
              onTap: page.toggleSmallWindow,
            ),
          ],
        ),
      ),
    ],
  );
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => const IgnorePointer(
    child: SizedBox(
      width: 40,
      height: 40,
      child: CircularProgressIndicator(strokeWidth: 2, color: Tone.print),
    ),
  );
}

class _Osd extends StatelessWidget {
  const _Osd(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.s4,
        vertical: Space.s2,
      ),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: textStyle(weight: 600, height: 1.3),
      ),
    ),
  );
}

class _Toast extends StatelessWidget {
  const _Toast({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final better = page.noSeek
        ? page.order.indexed
              .where((e) => e.$1 != page.at && !e.$2.cantSeek)
              .firstOrNull
              ?.$1
        : null;
    return Container(
      padding: EdgeInsets.fromLTRB(
        Space.s4,
        Space.s2,
        better == null ? Space.s4 : Space.s2,
        Space.s2,
      ),
      decoration: BoxDecoration(
        color: Tone.screen,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Tone.ruleStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              page.notice,
              style: textStyle(size: TypeSize.fs15, height: 1.3),
            ),
          ),
          if (better != null) ...[
            const SizedBox(width: Space.s4),
            Tap(
              onTap: () => page.choose(better),
              builder: (_, _) => Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: Space.s3),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Tone.print,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Use a stream that can',
                  style: textStyle(
                    size: TypeSize.fs13,
                    weight: 600,
                    color: Tone.screen,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// How much bigger Skip intro and Next episode are on a big window: their size at 1280 by 720 and
// smaller, up to twice that on a window of 2560 by 1440 or more, so a big monitor still shows
// them plainly.
@visibleForTesting
double skipScale(Size window) =>
    min(window.width / 1280, window.height / 720).clamp(1.0, 2.0).toDouble();

// Skip intro (or recap) and Next episode, bottom right: above the controls while they show, lower
// down when they don't, clear of the subtitles in the middle. While the menu is open they sit
// just left of it, level with its foot, shrunk if the window leaves too little room.
class _SkipCorner extends StatelessWidget {
  const _SkipCorner({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final controls = page.shown || !page.playing;
    final skip = page.skipShown, next = page.nextShown;
    final size = MediaQuery.sizeOf(context);
    final scale = skipScale(size);
    final menu = page.tab.isNotEmpty;
    return AnimatedPositioned(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: ease,
      left: edge(size.width),
      right: menu ? menuRight + menuWidth + Space.s3 : edge(size.width),
      bottom: menu
          ? menuBottom
          : controls
          ? (touchOf(context) ? 100 : 90)
          : Space.s10,
      child: Align(
        alignment: Alignment.centerRight,
        child: FittedBox(fit: BoxFit.scaleDown, child: _row(skip, next, scale)),
      ),
    );
  }

  Widget _row(Offer? skip, Offer? next, double scale) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (skip != null)
          _SkipButton(
            key: ValueKey(skip),
            label: skip.kind == 'recap' ? 'Skip recap' : 'Skip intro',
            icon: Icons.fast_forward,
            scale: scale,
            offer: skip,
            page: page,
            onTap: page.skipPart,
          ),
        if (skip != null && next != null) SizedBox(width: Space.s3 * scale),
        if (next != null)
          _SkipButton(
            key: ValueKey(next),
            label: 'Next episode',
            icon: Icons.skip_next,
            scale: scale,
            offer: next,
            page: page,
            onTap: page.goNext,
          ),
      ],
    );
  }
}

// A button that shows for the whole of its part, filling from the left in a lighter tone as the
// part plays: full as the part ends, when the button goes. It follows the film's place, so it
// stands still while the film is paused and keeps step after a skip within the part.
class _SkipButton extends StatelessWidget {
  const _SkipButton({
    super.key,
    required this.label,
    required this.icon,
    required this.offer,
    required this.page,
    required this.onTap,
    this.scale = 1,
  });

  final String label;
  final IconData icon;
  final double scale;
  final Offer offer;
  final WatchPageState page;
  final VoidCallback onTap;

  double _part(Duration at, {required bool still}) {
    final length = offer.end - offer.start;
    if (length <= 0) return 0;
    var seconds = at.inMilliseconds / 1000 - offer.start;
    // With motion reduced, the fill moves a second at a time instead of gliding.
    if (still) seconds = seconds.floorToDouble();
    return (seconds / length).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final k = scale;
    return Tap(
      onTap: onTap,
      label: label,
      builder: (_, hover) => Container(
        constraints: BoxConstraints(minHeight: 40 * k),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: hover
              ? const Color.fromRGBO(34, 34, 32, 0.92)
              : const Color.fromRGBO(0, 0, 0, 0.75),
          borderRadius: BorderRadius.circular(6 * k),
          border: Border.all(color: Tone.ruleStrong),
        ),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Positioned.fill(
              child: StreamBuilder<Duration>(
                stream: page.player.stream.position,
                initialData: page.player.state.position,
                builder: (_, at) {
                  return FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: _part(at.data ?? Duration.zero, still: still),
                    child: ColoredBox(
                      color: Tone.print.withValues(alpha: 0.16),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                Space.s3 * k,
                Space.s2 * k,
                Space.s4 * k,
                Space.s2 * k,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20 * k, color: Tone.print),
                  SizedBox(width: Space.s2 * k),
                  Text(
                    label,
                    style: textStyle(
                      size: TypeSize.fs15 * k,
                      weight: 600,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniUpNext extends StatelessWidget {
  const _MiniUpNext({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color.fromRGBO(0, 0, 0, 0.7),
    child: Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.all(Space.s2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                page.askStill
                    ? 'Still watching?'
                    : 'Next episode in ${page.countdown}',
                style: textStyle(size: TypeSize.fs13, weight: 600),
              ),
              const SizedBox(height: Space.s1),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinkButton(
                    label: page.askStill ? 'Keep watching' : 'Play now',
                    onTap: page.playNextNow,
                  ),
                  const SizedBox(width: Space.s2),
                  LinkButton(
                    label: page.askStill ? 'Stop' : 'Stay',
                    onTap: page.stayHere,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _UpNext extends StatelessWidget {
  const _UpNext({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => Container(
    color: const Color.fromRGBO(0, 0, 0, 0.88),
    padding: EdgeInsets.all(edge(MediaQuery.sizeOf(context).width)),
    alignment: Alignment.centerLeft,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          page.askStill
              ? 'Still watching?'
              : 'Next episode starts in ${page.countdown} second${page.countdown == 1 ? '' : 's'}',
          style: textStyle(size: TypeSize.fs15),
        ),
        const SizedBox(height: Space.s5),
        Text(
          s.episodeLabel(page.following!),
          // Smaller on an upright phone, so "Season 1, episode 2" doesn't leave a lone "2".
          style: TextStyle(
            fontFamily: Face.display,
            fontSize: min(64, MediaQuery.sizeOf(context).width * 0.1),
            fontVariations: [FontVariation.weight(700)],
            height: 0.95,
            color: Tone.print,
          ),
        ),
        const SizedBox(height: Space.s5),
        Wrap(
          spacing: Space.s6,
          runSpacing: Space.s3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            PlayButton(
              label: page.askStill ? 'Keep watching' : 'Play now',
              onTap: page.playNextNow,
            ),
            LinkButton(
              label: page.askStill ? 'Stop here' : 'Stay here',
              onTap: page.stayHere,
            ),
          ],
        ),
      ],
    ),
  );
}

// Says how tall its child was laid out (the player's bars), after the frame.
class _BarHeight extends SingleChildRenderObjectWidget {
  const _BarHeight({required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBarHeight(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBarHeight renderObject,
  ) => renderObject.onHeight = onHeight;
}

class _RenderBarHeight extends RenderProxyBox {
  _RenderBarHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _last) return;
    final height = _last = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}
