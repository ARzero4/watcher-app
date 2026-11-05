// The player, as src/pages/WatchStream.jsx. The address holds only the title, episode and
// choice, so opening it again asks the add-ons again.
import 'dart:async';
import 'dart:io';
import 'dart:math' show max, min;

import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import '../android/back.dart';
import '../android/host.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart';
import '../shell/portrait.dart';
import '../shell/router.dart';
import '../shell/window_bar.dart';
import '../title/title_page.dart' show NotFoundPage, formatClock;
import 'audio.dart';
import 'decoders.dart';
import 'engine.dart';
import 'fast_lane.dart';
import 'player_menu.dart';
import 'prefs.dart';
import 'segments.dart';
import 'stream_info.dart';
import 'streams.dart' as s;
import 'streams_ahead.dart';
import 'torrents.dart';
import 'volume_boost.dart';

const _stalled = Duration(seconds: 20); // the check found the host, so this is a slow start
const _torrentStalled = Duration(seconds: 60); // peers take a while to find
const _errorGrace = Duration(milliseconds: 1500);
const _hideAfter = Duration(seconds: 2);
const _upNextSeconds = 10;
// How long Skip intro and Next episode wait for a tap before they go.
const _skipFor = Duration(seconds: 8);
const _nextFor = Duration(seconds: 10);
const _noticeFor = Duration(seconds: 5);
const _osdFor = Duration(milliseconds: 1200);
const _subtitleBacks = {'none': null, 'soft': Color.fromRGBO(0, 0, 0, 0.55), 'solid': Tone.screen};
const _swipeSeconds = 90; // a swipe across the whole picture
const _dragStart = 16.0; // how far a finger moves before a drag counts
const _zoomLeast = 0.5;
const _zoomMost = 4.0;

class WatchPage extends StatefulWidget {
  const WatchPage({super.key, required this.slug, required this.router});

  final String slug;
  final AppRouter router;

  @override
  State<WatchPage> createState() => WatchPageState();
}

class WatchPageState extends State<WatchPage> {
  late final data.Title? movie = app.catalogue.title(widget.slug);
  late final PlayerPrefs prefs = app.playerPrefs;
  late final Engine engine = Engine(prefs);
  late final Map<String, String> params = widget.router.here.queryParameters;
  // "season:episode"; anything else in the address counts as no episode.
  late final String? ep = switch (params['ep']) {
    final e? when RegExp(r'^\d+:\d+$').hasMatch(e) => e,
    _ => null,
  };
  late final String saveAs = ep == null ? widget.slug : '${widget.slug}/$ep';
  late final String back = '/title/${widget.slug}';
  late final List<data.Season> seasons = ep == null ? const [] : app.catalogue.seasons(widget.slug);
  late final String? following = ep == null ? null : s.nextEpisode(seasons, ep!);

  final focus = FocusNode();
  final checks = <String, Future<bool?>>{};
  // What each stream's check said once it came back: false for one that didn't answer.
  final answered = <String, bool?>{};
  // Hosts and copies the film got stuck on, so Auto doesn't go back to them for this film.
  final stuckHosts = <String>{};
  final stuckCopies = <String>{};
  // When the add-ons were last asked for copies; they're asked again now and then for new ones.
  DateTime lastAsked = DateTime(2000);
  bool asking = false;

  // What "Best for you" weighs for this device: its screen, its connection so far, the sound
  // language, and how long this film or episode runs.
  Viewing get viewing {
    final display = View.of(context).display.size;
    return Viewing(
      language: prefs.get<String>('audioLang'),
      screen: display.shortestSide.round(),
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

  // On a phone, the sharpest Auto moves to: the screen's own height. A computer may go sharper.
  int? get sharpest {
    if (Decoders.here == null) return null;
    final screen = viewing.screen;
    return screen == null ? null : max(720, screen);
  }

  int? get episodeMinutes {
    if (ep == null) return null;
    final [season, number] = ep!.split(':');
    final episodes = seasons.where((x) => '${x.number}' == season).firstOrNull?.episodes;
    return episodes?.where((e) => '${e.number}' == number).firstOrNull?.runtime;
  }

  // While a stream from the internet plays, notes how fast it arrives; torrents and copies on
  // this device say nothing about the connection.
  Future<void> sampleSpeed() async {
    final current = stream;
    if (current == null || current.kind == 'torrent' || !current.url.startsWith('http')) return;
    final double seen;
    if (throughLane) {
      // Read through the fast lane, the player's own speed is how fast it reads from this
      // device; what the lane brought in from the hosts is what the connection did.
      final now = DateTime.now(), total = FastLane.shared.received;
      final seconds = now.difference(laneSince).inMicroseconds / 1e6;
      seen = seconds > 0 ? (total - laneBefore) / seconds : 0;
      laneBefore = total;
      laneSince = now;
    } else {
      seen = double.tryParse(await engine.read('cache-speed')) ?? 0;
    }
    if (seen > 0) arriving = seen;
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
  DateTime? waitingSince;
  final waits = <DateTime>[];
  DateTime lastMove = DateTime(2000);
  DateTime lastDown = DateTime(2000);

  // Auto quality, on for every film: a copy chosen by hand is for this film only.
  bool autoQuality = true;

  void onBuffering(bool waiting) {
    if (!started) return;
    final now = DateTime.now();
    if (waiting) {
      waitingSince ??= now;
      return;
    }
    // A short wait is a skip ahead settling; a long one is the connection falling behind.
    final since = waitingSince;
    waitingSince = null;
    if (since != null && now.difference(since) >= const Duration(seconds: 3)) waits.add(now);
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
    final current = stream, minutes = viewing.minutes;
    final now = DateTime.now();
    if (started && playing && current != null && current.addon != 'This device') {
      final since = waitingSince;
      if (since != null && now.difference(since) >= const Duration(seconds: 12)) {
        return rescue(current);
      }
      // Now and then, new copies: an add-on that was slow at the start, or a new upload.
      if (autoQuality && now.difference(lastAsked) >= const Duration(minutes: 15)) {
        unawaited(lookAgain());
      }
    }
    if (!autoQuality || !started || current == null || minutes == null || minutes <= 0) return;
    if (current.kind == 'torrent' || current.addon == 'This device') return;
    if (now.difference(lastMove) < const Duration(seconds: 45)) return;
    waits.removeWhere((t) => now.difference(t) > const Duration(minutes: 2));
    final stuck =
        waitingSince != null && now.difference(waitingSince!) >= const Duration(seconds: 8);
    final struggling = stuck || waits.length >= 2;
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
      final speed = arriving > 0 ? (known > 0 ? min(arriving, known) : arriving) : known / 2;
      if (speed <= 0) return;
      target = autoStep(
        copies,
        here,
        speed: speed,
        minutes: minutes,
        struggling: true,
        most: sharpest,
      );
    } else {
      final speed = app.netSpeed.value;
      final left = player.state.duration - player.state.position;
      if (speed == null ||
          !playing ||
          now.difference(lastMove) < const Duration(seconds: 90) ||
          now.difference(lastDown) < const Duration(minutes: 4) ||
          left < const Duration(minutes: 5)) {
        return;
      }
      final loaded = double.tryParse(await engine.read('demuxer-cache-duration')) ?? 0;
      if (loaded < 30 || !mounted) return;
      target = autoStep(
        copies,
        here,
        speed: speed,
        minutes: minutes,
        struggling: false,
        most: sharpest,
      );
    }
    if (target == null || !mounted) {
      if (struggling) unawaited(lookAgain());
      return;
    }
    lastMove = now;
    if (struggling) lastDown = now;
    waits.clear();
    unawaited(moveWhenReady(target));
  }

  static String hostOf(s.Stream x) {
    final host = Uri.tryParse(x.url)?.host ?? '';
    return host.isEmpty ? x.url : host;
  }

  // The film has stopped loading for a while. Auto moves at once, to a copy on another host or a
  // lighter one, without fetching ahead first: the film is stopped anyway, and on a stuck line
  // that fetch is what wouldn't arrive. A copy chosen by hand is left as it is, with nothing
  // said: quality never puts a message over the film.
  Future<void> rescue(s.Stream current) async {
    if (!autoQuality) return;
    stuckHosts.add(hostOf(current));
    stuckCopies.add(current.url);
    final all = [
      for (final c in autoCopies)
        if (c.$1 != current && !stuckCopies.contains(c.$1.url)) c,
    ];
    final elsewhere = all.where((c) => !stuckHosts.contains(hostOf(c.$1))).toList();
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
    moveTo(order.indexOf(target));
  }

  // Asks the add-ons again: new copies join the end of the list and are checked, and copies
  // that didn't answer before are checked again, as a host can come back. At most every 5 minutes.
  Future<void> lookAgain() async {
    final m = movie;
    if (m == null || asking || DateTime.now().difference(lastAsked) < const Duration(minutes: 5)) {
      return;
    }
    asking = true;
    lastAsked = DateTime.now();
    try {
      final found = await s.findStreams(app.api, m, ep, again: true);
      if (!mounted || found.error) return;
      final known = {for (final x in order) x.url};
      final fresh = [
        for (final x in s.playOrder(found.streams, null, null, viewing: viewing))
          if (!known.contains(x.url)) x,
      ];
      for (final x in order) {
        if (answered[x.url] == false && !broken.contains(x.url)) {
          checks.remove(x.url);
          answered.remove(x.url);
        }
      }
      setState(() => order = [...order, ...fresh]);
      checkAll();
    } finally {
      asking = false;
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
        prefs.number('speed') > 1.25) {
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
    final tenBit = info.tenBit || format.contains('10') || gamma == 'pq' || gamma == 'hlg';
    if (codec != null && height != null && height > 0) {
      Decoders.tooHeavy(codec, height, tenBit, prefs);
    }
    // A copy chosen by hand stays, with nothing said; the Quality list marks it as one that may
    // stutter on this phone.
    if (!autoQuality) return;
    // Only copies plainly lighter: shorter pictures, or the same height in a much smaller file.
    final tall = height ?? info.height ?? 1080, size = info.bytes;
    final lighter = [
      for (final c in autoCopies)
        if (c.$1 != current && c.$2.height != null)
          if (c.$2.height! < tall ||
              (c.$2.height == tall && size != null && (c.$2.bytes ?? size) < size * 0.6))
            c,
    ];
    if (lighter.isEmpty) return;
    final minutes = viewing.minutes ?? 0, speed = app.netSpeed.value;
    final s.Stream? target;
    if (minutes > 0 && speed != null) {
      target = bestFor(lighter, speed, minutes, most: sharpest);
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
    unawaited(moveWhenReady(target));
  }

  // Auto doesn't switch straight away: the new copy is fetched in the background first (its
  // header, its index and the stretch from where the film is), and the switch happens once
  // that's here, so the new copy plays at once instead of stopping to load. If it doesn't
  // arrive in time, the film stays on the copy it has, and Auto tries again later.
  s.Stream? warming;

  // Auto moves quietly: the Quality list shows what's playing, and nothing pops up over the film.
  Future<void> moveWhenReady(s.Stream target) async {
    if (warming != null) return;
    warming = target;
    try {
      if (target.kind == 'file' && target.url.startsWith('http')) {
        final duration = player.state.duration.inMilliseconds;
        // A few seconds on from now, as getting ready takes a moment.
        final from = player.state.position.inMilliseconds + 8000;
        final minutes = viewing.minutes ?? 0;
        final bytes = StreamInfo.of(target).bytes;
        final ready = await FastLane.shared.warm(
          target.url,
          target.headers,
          fraction: duration > 0 ? from / duration : 0,
          bytesPerSecond: bytes != null && minutes > 0 ? bytes ~/ (minutes * 60) : 1024 * 1024,
        );
        if (!ready) return;
      }
      // Something else may have changed while it got ready; then what was fetched is let go.
      // A copy the phone has since found too heavy isn't moved to either.
      if (!mounted ||
          !autoQuality ||
          stream == target ||
          !order.contains(target) ||
          !(decodes?.call(StreamInfo.of(target)) ?? true)) {
        if (stream != target) FastLane.shared.unwarm(target.url);
        return;
      }
      moveTo(order.indexOf(target));
    } finally {
      warming = null;
    }
  }

  // The next copy, picking up at the same moment.
  void moveTo(int i) {
    keepPlace();
    save();
    arriving = 0;
    waitingSince = null;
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
  final tried = <(String, String)>[];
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
  // The next episode carries on as the last one was, fullscreen or not.
  bool fullscreen = inFullscreen;
  // Players open now: the next episode's opens before the last one closes.
  static int _open = 0;
  bool pip = false;
  Rect? windowBefore;
  Duration startAt = Duration.zero;
  double wheel = 0;
  DateTime lastClick = DateTime(2000);
  Timer? hide, stall, noticeTimer, osdTimer, ticker, saver, sleepTimer, nextTimer, errorCheck;
  int sleep = 0;
  Duration? loopA, loopB;
  double? heard, saw;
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
  // Android: the film alone, in the system's small window.
  bool androidPip = false;
  AppLifecycleListener? life;
  // A finger dragging across the picture: what it changes, from where, and to what.
  Offset? dragFrom;
  String dragging = '';
  double dragBase = 0;
  double zoomBase = 1;
  Duration? dragTo;
  double tapAt = 0;
  double light = 0.5;

  // For the parts of the page that live in their own widgets.
  void refresh(VoidCallback change) => setState(change);

  s.Stream? get stream => at < order.length ? order[at] : null;
  bool get failed => answer != null && (answer!.error || (at >= order.length && answer != null));
  Player get player => engine.player;
  // Streams that answered their check but then wouldn't play; the Quality page leaves them out.
  final broken = <String>{};
  bool gaveUp = false;

  // Nothing would play: rather than a page of errors, go back where the viewer came from and
  // say so in a line.
  void giveUp() {
    if (gaveUp || !mounted) return;
    gaveUp = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final offline = answer?.error ?? false;
    leave();
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Tone.surface3,
          content: Text(
            offline
                ? 'Couldn’t reach Watcher to find this. Check your connection and try again.'
                : 'This isn’t available to watch right now. Try again later.',
            style: textStyle(size: TypeSize.fs15, height: 1.3),
          ),
        ),
      );
  }

  List<s.Subtitle> get embedded => [
    for (final t in player.state.tracks.subtitle)
      if (t.id != 'auto' && t.id != 'no' && !t.uri && !t.data)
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

  List<AudioTrack> get audioTracks =>
      player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
  List<VideoTrack> get videoTracks =>
      player.state.tracks.video.where((t) => t.id != 'auto' && t.id != 'no').toList();

  String? get nextHref => following == null
      ? null
      : s.watchHref(widget.slug, following, {
          if (stream?.bingeGroup != null) 'binge': stream!.bingeGroup!,
        });

  @override
  void initState() {
    super.initState();
    final saved = app.store.resumeOf(saveAs);
    startAt = Duration(milliseconds: (((saved?['time'] as num?) ?? 0) * 1000).round());
    subs.addAll([
      player.stream.playing.listen((v) {
        if (!mounted) return;
        setState(() => playing = v);
        if (Platform.isAndroid) followPlaying(v);
        if (v) {
          countdown = null;
          nextTimer?.cancel();
        } else {
          keepPlace();
          save();
          // A pause is a good moment to send the place to the account at once.
          app.flushSync();
          reveal();
        }
      }),
      player.stream.duration.listen((d) {
        if (d > Duration.zero && !started) onStarted();
      }),
      // An error can arrive after the next stream has begun, so it counts only if nothing
      // has started a moment later.
      player.stream.error.listen((_) {
        // Only once this copy was handed to the engine: until then, an error is the last copy's,
        // still closing.
        if (started || answer == null || errorCheck?.isActive == true || handedOver != loads) {
          return;
        }
        // Only for the copy that was opening: another one opened since gets its own chance.
        final run = loads;
        errorCheck = Timer(_errorGrace, () {
          if (run == loads && !started && mounted && stream != null) skipStream('It wouldn’t play');
        });
      }),
      player.stream.completed.listen((done) {
        if (!done || !started) return;
        // Ending well before the credits means the connection dropped: carry on from here.
        final left = player.state.duration - player.state.position;
        if (player.state.duration > Duration.zero && left > const Duration(minutes: 3)) {
          return reconnect();
        }
        save(finished: true);
        if (nextHref != null) beginCountdown();
      }),
      player.stream.tracks.listen((_) {
        if (mounted) setState(() {});
      }),
      player.stream.buffering.listen(onBuffering),
    ]);
    // Development only: what the engine complained about, as a picture can't show it.
    if (shots.isNotEmpty) {
      subs.add(player.stream.error.listen((e) => debugPrint('watcher-player $e')));
    }
    saver = Timer.periodic(const Duration(seconds: 5), (_) {
      if (playing) save();
      unawaited(watchDrops());
      unawaited(sampleSpeed().then((_) => adapt()));
    });
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(readDetails());
      unawaited(followDevice());
      unawaited(readAudio());
      followSkips();
      // The speed keeps being measured only while the quality list shows it.
      if (tab != 'stream') app.netSpeed.stopTesting(this);
    });
    BackSteps.add(onBack);
    // Each film starts on the shape that suits this screen; a ratio chosen by hand is for one film.
    if (prefs.get<String>('fit') != 'auto' ||
        prefs.get<String>('aspect').isNotEmpty ||
        prefs.number('zoom') != 1) {
      prefs.set({'fit': 'auto', 'aspect': '', 'zoom': 1.0});
    }
    final first = _open++ == 0;
    app.playersOpen.value = _open;
    if (Platform.isAndroid) {
      // A phone opens a film sideways and fills the screen, as the streaming apps do, whatever
      // its rotation lock says; the fullscreen button turns it back upright. A tablet turns freely.
      if (first && AndroidHost.restingOrientations.isNotEmpty) {
        fullscreen = true;
        unawaited(setFullscreen(true));
      } else if (!fullscreen) {
        unawaited(SystemChrome.setPreferredOrientations(const []));
      }
      AndroidHost.pip.addListener(onAndroidPip);
      // The phone's volume buttons reach the player once they'd do nothing more on their own.
      AndroidHost.onVolumeKey = onVolumeKey;
      unawaited(AndroidHost.volumeKeys(open: true));
      life = AppLifecycleListener(onHide: onHidden);
      unawaited(AndroidHost.brightness().then((v) => light = v));
    }
    unawaited(begin());
  }

  // Android's back: the menu steps back first, then the player closes. A tablet leaves fullscreen
  // before closing; a phone, which plays fullscreen to begin with, closes straight away, to the
  // film's page as the arrow on screen does.
  bool onBack() {
    if (tab.isNotEmpty) {
      setState(() => tab = menuParent[tab] ?? '');
      return true;
    }
    if (fullscreen && !(Platform.isAndroid && AndroidHost.restingOrientations.isNotEmpty)) {
      unawaited(toggleFullscreen());
      return true;
    }
    leave();
    return true;
  }

  // While a film plays the screen stays on, and leaving the app shrinks it into a small window.
  void followPlaying(bool on) {
    final state = player.state;
    unawaited(AndroidHost.keepScreenOn(on));
    unawaited(AndroidHost.setPip(auto: on, width: state.width ?? 16, height: state.height ?? 9));
  }

  void onAndroidPip() {
    if (!mounted) return;
    setState(() {
      androidPip = AndroidHost.pip.value;
      if (androidPip) tab = '';
    });
  }

  // Gone from view without the small window, or the small window was closed: the film waits.
  void onHidden() {
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      final now = WidgetsBinding.instance.lifecycleState;
      if (mounted && !androidPip && now != AppLifecycleState.resumed) unawaited(player.pause());
    });
  }

  // Touch, as on the site: a tap shows or hides the controls, a double tap on either side skips,
  // a sideways swipe seeks, and an upright one sets the volume (right) or brightness (left).
  void onTouchTap() {
    if (tab.isNotEmpty) return setState(() => tab = '');
    if (shown && playing) {
      hide?.cancel();
      skips.controlsHidden();
      setState(() => shown = false);
    } else {
      reveal();
    }
  }

  void onTouchDoubleTap() {
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    final by = prefs.get<int>('skip');
    final part = tapAt / width;
    if (part < 1 / 3) {
      skipBy(-by);
    } else if (part > 2 / 3) {
      skipBy(by);
    } else {
      unawaited(togglePlay());
    }
  }

  // One finger seeks, or sets the volume or brightness; two fingers pinch the picture larger or
  // smaller. A second finger landing starts a new gesture, so each kind starts afresh.
  void onDragStart(ScaleStartDetails e) {
    dragFrom = e.localFocalPoint;
    // The finger left after a pinch stays a pinch until it's lifted too.
    if (dragging != 'zoom') dragging = '';
    dragTo = null;
    zoomBase = prefs.number('zoom');
  }

  void onScaleEnd(ScaleEndDetails e) {
    final pinching = dragging == 'zoom' && e.pointerCount > 0;
    onDragEnd();
    if (pinching) dragging = 'zoom';
  }

  void onScaleUpdate(ScaleUpdateDetails e) {
    if (e.pointerCount >= 2) return pinch(e.scale);
    if (dragging != 'zoom') onDragUpdate(e.localFocalPoint);
  }

  void pinch(double scale) {
    dragging = 'zoom';
    var zoom = (zoomBase * scale).clamp(_zoomLeast, _zoomMost);
    // Close to the picture's own size, it settles there.
    if ((zoom - 1).abs() < 0.05) zoom = 1.0;
    zoom = (zoom * 100).round() / 100;
    if (zoom == prefs.number('zoom')) return;
    prefs.set({'zoom': zoom});
    flash('Zoom ${(zoom * 100).round()}%');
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
      } else if (from.dx > size.width / 2) {
        dragging = 'volume';
        dragBase = loudnessLevel(prefs.number('volume'), engine.autoBoost);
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
        final by = (to - dragBase).round();
        flash('${formatClock(to.round())}  (${by < 0 ? '−' : '+'}${formatClock(by.abs())})');
      case 'volume':
        // Up past full goes on into the boost, a step at a time.
        final to = loudnessAt(((dragBase + upright) * 100).round() / 100);
        if (to.volume != prefs.number('volume') ||
            to.boost != engine.autoBoost ||
            prefs.get<bool>('muted')) {
          setLoudness(to.volume, to.boost);
        } else {
          // Already as far as it goes: still say where it is.
          flash(volumeText(to.volume, boost: to.boost, hand: prefs.number('boost')));
        }
      case 'light':
        final level = ((dragBase + upright).clamp(0.01, 1.0) * 100).round() / 100;
        if (level == light) return;
        light = level;
        unawaited(AndroidHost.setBrightness(level));
        flash('Brightness ${(level * 100).round()}%');
    }
  }

  void onDragEnd() {
    final to = dragTo;
    if (dragging == 'seek' && to != null) seekTo(to);
    dragFrom = null;
    dragging = '';
    dragTo = null;
  }

  Future<void> begin() async {
    await engine.start();
    await ask();
  }

  // Opening a stream clears its subtitles, so they go on once it's playing: the one in use, or
  // the last language chosen.
  // A track inside the file belongs to its copy: another copy numbers its tracks its own way, so
  // after a switch the same language is looked for instead.
  // English until another language is chosen, and nothing after Off. A track inside the file in
  // that language comes first, as it's made for this copy and stays in sync.
  void restoreSubtitles() {
    final language = prefs.get<bool>('subtitles') ? prefs.get<String>('subLang') : '';
    var wanted = chosen;
    s.Subtitle? inFile() {
      if (language.isEmpty) return null;
      final same = player.state.tracks.subtitle
          .where((t) => !t.uri && !t.data && sameLanguage(t.language ?? '', language))
          .firstOrNull;
      return same == null ? null : embedded.where((e) => e.id == 'track:${same.id}').firstOrNull;
    }

    if (wanted != null && wanted.id.startsWith('track:') && chosenIn != stream?.url) {
      wanted = inFile();
      setState(() => chosen = null);
    }
    if (wanted == null && language.isNotEmpty) {
      wanted =
          inFile() ??
          groups.where((g) => sameLanguage(g.lang, language)).firstOrNull?.items.firstOrNull;
    }
    if (wanted != null) unawaited(pick(wanted));
  }

  // The switch beside Subtitles. On brings back the language last chosen (English at first), or
  // the first language there is when that one isn't offered.
  void setSubtitles(bool on) {
    if (!on) {
      unawaited(pick(null));
      return;
    }
    prefs.set({'subtitles': true});
    restoreSubtitles();
    if (chosen != null) return;
    final first = groups.firstOrNull?.items.firstOrNull;
    if (first == null) return flash('No subtitles were found for this stream');
    unawaited(pick(first));
  }

  // "en", "eng" and "English" are one language; files and add-ons write it in any of these.
  static bool sameLanguage(String a, String b) {
    final x = a.trim().toLowerCase(), y = b.trim().toLowerCase();
    if (x.isEmpty || y.isEmpty || x == 'file' || x == 'own' || y == 'file' || y == 'own') {
      return false;
    }
    return x == y || x.startsWith(y) || y.startsWith(x);
  }

  Future<void> ask({bool again = false}) async {
    final m = movie;
    if (m == null) return;
    // A list asked for ahead (streams_ahead.dart), when there's one still fresh.
    final ahead = again ? null : StreamsAhead.take(m.slug, ep);
    var found = ahead == null ? await s.findStreams(app.api, m, ep, again: again) : await ahead;
    if (ahead != null && found.error) found = await s.findStreams(app.api, m, ep);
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
        subtitles: found.subtitles,
      );
    }
    await Decoders.load();
    if (!mounted) return;
    var ranked = s.playOrder(found.streams, params['pick'], params['binge'], viewing: viewing);
    // Unless a copy was picked, the film starts on the one Auto would choose, by Auto's own
    // rule; the ranking above only orders the rest, to fall back on.
    if (params['pick'] == null) {
      final start = autoStart(ranked);
      if (start != null) ranked = [start, ...ranked.where((x) => x != start)];
    }
    // The downloaded copy stays first whatever the ranking thinks of it, unless another stream
    // was picked by hand.
    if (local != null && params['pick'] == null) {
      final mine = ranked.where((x) => x.url == local.file).toList();
      ranked = [...mine, ...ranked.where((x) => x.url != local.file)];
    }
    setState(() {
      answer = found;
      order = ranked;
      at = 0;
    });
    lastAsked = DateTime.now();
    checkAll();
    unawaited(load());
  }

  // Every stream is checked at once as soon as the list arrives, so this only waits for the
  // ones ranked above the one that plays, and dead hosts cost no time of their own.
  void checkAll() {
    for (final stream in order) {
      if (checks.containsKey(stream.url)) continue;
      final check = checks[stream.url] = s.checkStream(stream);
      unawaited(
        check.then((alive) {
          if (mounted) setState(() => answered[stream.url] = alive);
        }),
      );
    }
  }

  Future<void> load() async {
    stall?.cancel();
    errorCheck?.cancel();
    torrentTimer?.cancel();
    torrentWatch = null;
    final run = ++loads;
    // Waiting on the copy before says nothing about this one.
    waitingSince = null;
    waits.clear();
    throughLane = false;
    setState(() {
      started = false;
      noSeek = false;
    });
    while (stream != null) {
      final current = stream!;
      final alive = await (checks[current.url] ??= s.checkStream(current));
      if (run != loads || !mounted) return;
      if (alive != false) break;
      tried.add((current.name, 'The host isn’t answering'));
      setState(() => at++);
    }
    final current = stream;
    if (current == null) return;
    var address = current.url;
    if (current.kind == 'torrent') {
      final helper = await Torrents.shared;
      final opened = await helper?.open(current.url, file: current.fileIdx);
      if (run != loads || !mounted) return;
      if (opened == null) return skipStream('The torrent wouldn’t open');
      address = opened;
      watchTorrent(helper!, opened, run);
    }
    // A web file comes through the fast lane, several parts at once, when its host allows.
    var headers = current.headers;
    if (current.kind == 'file' && address.startsWith('http')) {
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
      final fast = await FastLane.shared.wrap(address, headers, mirrors: mirrors);
      if (run != loads || !mounted) {
        // Another copy, or none, is wanted now: this one's parts are let go.
        FastLane.shared.discard(fast);
        return;
      }
      if (fast != address) {
        address = fast;
        headers = const {};
        throughLane = true;
        laneBefore = FastLane.shared.received;
        laneSince = DateTime.now();
      }
    }
    // One film at a time: parts kept for any other copy are let go.
    FastLane.shared.keepOnly(address);
    stall = Timer(current.kind == 'torrent' ? _torrentStalled : _stalled, () {
      if (!started && mounted) skipStream('It took too long to start');
    });
    // A new copy opens with no subtitle of ours in the player.
    inPlayer = null;
    await engine.open(address, startAt, headers: headers, audio: current.audio);
    handedOver = run;
    await engine.set('sub-delay', '${prefs.delayOf(saveAs)}');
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
    final seconds = int.tryParse(Platform.environment['WATCHER_SAMPLE'] ?? '') ?? 0;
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
        final ms = max(t.buildDuration.inMicroseconds, t.rasterDuration.inMicroseconds) ~/ 1000;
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
    final watch = torrentWatch = TorrentWatch(opened: DateTime.now(), minutes: viewing.minutes);
    var reading = false;
    torrentTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
      if (run != loads || !mounted) return timer.cancel();
      if (reading) return;
      reading = true;
      try {
        final h = await helper.health(address);
        if (h == null || run != loads || !mounted) return;
        final state = player.state;
        final why = watch.read(
          h,
          now: DateTime.now(),
          started: started,
          left: state.duration > Duration.zero ? state.duration - state.position : null,
        );
        arriving = h.speed.toDouble();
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
  bool get elsewhereToGo => order.skip(at + 1).any((x) => !broken.contains(x.url));

  Future<void> onStarted() async {
    stall?.cancel();
    setState(() => started = true);
    unawaited(findSkipTimes());
    // A place saved on a longer copy can be past this one's end.
    if (startAt >= player.state.duration) {
      startAt = Duration.zero;
      await player.seek(Duration.zero);
    }
    restoreSubtitles();
    unawaited(readChapters());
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
    if (startAt > Duration.zero) say('This host can’t skip ahead, so playing from the start.');
  }

  // The catalogue's times for this episode; a film is season 0, episode 0.
  SkipTimes? listedTimes() {
    var season = 0, number = 0;
    if (ep case final e?) {
      final [a, b] = e.split(':');
      season = int.tryParse(a) ?? 0;
      number = int.tryParse(b) ?? 0;
    }
    final found = app.catalogue.segments(widget.slug, season, number);
    if (found != null) {
      return SkipTimes(intro: found.intro, recap: found.recap, credits: found.credits);
    }
    final imdb = movie?.tconst;
    return ep == null || imdb == null ? null : app.skipStore.timesFor(imdb, season, number);
  }

  // A series' times this device doesn't have are asked of the service, which finds the whole
  // series the first time anyone plays it, answering the episode playing at once. While it's
  // still finding the rest, asked once more 20 s later; the next episode played asks again too.
  Future<void> findSkipTimes({bool again = false}) async {
    final imdb = movie?.tconst;
    if (ep == null || listed != null || imdb == null || !RegExp(r'^tt\d{7,10}$').hasMatch(imdb)) {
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
    final [season, number] = ep!.split(':').map((n) => int.tryParse(n) ?? 0).toList();
    final finding = await app.skipStore.ask(app.api, imdb, episodes, want: (season, number));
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
  }

  // In an episode's last 3 minutes, the next one's streams are asked for, so Next episode
  // starts as quickly as Play on a page left open.
  bool askedNext = false;
  void askNextAhead() {
    final m = movie, next = following;
    if (askedNext || m == null || next == null || app.offline.value) return;
    final state = player.state;
    if (state.duration == Duration.zero) return;
    if (state.duration - state.position > const Duration(minutes: 3)) return;
    askedNext = true;
    StreamsAhead.ask(app.api, m, next);
  }

  // Every second: which of the buttons the film's place calls for.
  void followSkips() {
    if (!mounted) return;
    askNextAhead();
    if (!started || !prefs.get<bool>('skipButtons') || pip) {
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
  }

  // What shows now: Skip only where the stream can skip ahead, and Next not once the up-next
  // countdown has taken over.
  Offer? get skipShown => noSeek ? null : skips.shown(skips.skip, controls: shown || !playing);
  Offer? get nextShown =>
      countdown != null ? null : skips.shown(skips.next, controls: shown || !playing);

  void skipPart() {
    final offer = skipShown;
    if (offer == null) return;
    skips.used(offer);
    seekTo(Duration(milliseconds: (offer.end * 1000).round()));
  }

  void goNext() {
    if (nextShown == null || nextHref == null) return;
    skips.used(nextShown!);
    widget.router.go(nextHref!, replace: true);
  }

  // The button's time ran out.
  void skipExpired(Offer offer) {
    if (!mounted) return;
    setState(() => skips.expire(offer, controls: shown || !playing));
  }

  void keepPlace() {
    final now = player.state.position;
    if (now > Duration.zero) startAt = now;
  }

  // Gives up on this stream, keeping why for the list if nothing plays.
  void skipStream(String why) {
    keepPlace();
    final current = stream;
    tried.add((current?.name ?? 'A stream', why));
    if (current != null) broken.add(current.url);
    setState(() => at++);
    if (stream != null) {
      // Quietly on to the next copy: the viewer only needs to know if none will play.
      unawaited(load());
    } else {
      unawaited(player.stop());
      giveUp();
    }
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
    unawaited(load());
  }

  // The copy Auto would start on: the sharpest the connection's speed carries, from the web
  // copies in the sound language wanted (and the same release as the episode before, when
  // there's one), that this device decodes. Null when the speed or the sizes aren't known yet.
  s.Stream? autoStart(List<s.Stream> ranked) {
    final speed = app.netSpeed.value, minutes = viewing.minutes;
    if (speed == null || speed <= 0 || minutes == null || minutes <= 0) return null;
    final language = prefs.get<String>('audioLang');
    final binge = params['binge'];
    var copies = [
      for (final x in ranked)
        if (x.kind != 'torrent' && x.addon != 'This device')
          if (StreamInfo.of(x) case final info
              when (decodes?.call(info) ?? true) &&
                  (language.isEmpty ||
                      info.languages.isEmpty ||
                      info.multiAudio ||
                      info.languages.contains(language)))
            (x, info),
    ];
    if (binge != null && copies.any((c) => c.$1.bingeGroup == binge)) {
      copies = copies.where((c) => c.$1.bingeGroup == binge).toList();
    }
    return bestFor(copies, speed, minutes, most: sharpest);
  }

  // A copy chosen by hand stays for this film: Auto is off until it's chosen again, or the next
  // film, which starts on Auto.
  void choose(int i) {
    autoQuality = false;
    setState(() => tab = '');
    moveTo(i);
  }

  // Auto turned on: straight to the copy this connection suits, then it keeps watching.
  void chooseAuto() {
    autoQuality = true;
    setState(() => tab = '');
    final current = stream, minutes = viewing.minutes, speed = app.netSpeed.value;
    if (current == null || minutes == null || minutes <= 0 || speed == null) return;
    if (current.addon == 'This device') return;
    final target = bestFor(autoCopies, speed, minutes, most: sharpest);
    if (target == null || target == current) return;
    lastMove = DateTime.now();
    unawaited(moveWhenReady(target));
  }

  void again() {
    setState(() {
      tried.clear();
      checks.clear();
      answer = null;
      order = const [];
      at = 0;
    });
    unawaited(ask(again: true));
  }

  void save({bool finished = false}) {
    final d = player.state.duration.inMilliseconds / 1000;
    final t = finished ? d : player.state.position.inMilliseconds / 1000;
    // A stream that can't skip ahead plays from the start; the place already saved stays until
    // this one passes it.
    if (noSeek && !finished && t < startAt.inMilliseconds / 1000) return;
    if (started) {
      app.store.saveProgress(
        saveAs,
        t,
        d,
        next: following == null ? null : '${widget.slug}/$following',
      );
    }
  }

  void say(String text) {
    setState(() => notice = text);
    noticeTimer?.cancel();
    noticeTimer = Timer(_noticeFor, () {
      if (mounted) setState(() => notice = '');
    });
  }

  void flash(String text) {
    setState(() => osd = text);
    osdTimer?.cancel();
    osdTimer = Timer(_osdFor, () {
      if (mounted) setState(() => osd = '');
    });
  }

  void reveal() {
    if (!mounted) return;
    if (!shown) setState(() => shown = true);
    hide?.cancel();
    hide = Timer(_hideAfter, () {
      if (!mounted || !playing || tab.isNotEmpty) return;
      skips.controlsHidden();
      setState(() => shown = false);
    });
  }

  void beginCountdown() {
    setState(() => countdown = _upNextSeconds);
    nextTimer?.cancel();
    nextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      final left = (countdown ?? 1) - 1;
      if (left <= 0) {
        timer.cancel();
        widget.router.go(nextHref!, replace: true);
      } else {
        setState(() => countdown = left);
      }
    });
  }

  void leave() => widget.router.leavePlayer(back);

  Future<void> togglePlay() => player.playOrPause();

  void seekTo(Duration time) {
    if (noSeek) return flash('This stream can’t skip ahead');
    final end = player.state.duration;
    final to = time < Duration.zero
        ? Duration.zero
        : (end > Duration.zero && time > end)
        ? end
        : time;
    unawaited(player.seek(to));
    flash(formatClock(to.inSeconds));
  }

  void skipBy(int seconds) => seekTo(player.state.position + Duration(seconds: seconds));

  void setSpeed(double speed) {
    prefs.set({'speed': speed});
    unawaited(player.setRate(speed));
    flash('Speed $speed×');
  }

  // A volume chosen outright, by the slider: below full there's no boost of the automatic kind.
  void setVolume(double volume) => setLoudness(volume, volume >= 1 ? engine.autoBoost : 1);

  // The volume, and the boost that turning it up past full turns on (volume_boost.dart).
  void setLoudness(double volume, double boost) {
    final level = volume.clamp(0.0, 1.0);
    engine.device.write(level: level, muted: prefs.get<bool>('muted') ? false : null);
    setBoost(boost);
    prefs.set({'volume': level, 'muted': false});
    unawaited(engine.applyVolume());
    flash(volumeText(level, boost: boost, hand: prefs.number('boost')));
  }

  // The wheel, the Up and Down keys and the phone's volume buttons: a step at a time, into the
  // boost once the volume is full and out of it first on the way down.
  void nudgeVolume(double by) {
    final next = stepVolume(
      volume: prefs.number('volume'),
      boost: engine.autoBoost,
      by: by,
      hand: prefs.number('boost'),
    );
    setLoudness(next.volume, next.boost);
  }

  // Android hands over its volume buttons while they'd do nothing: up with the phone's own
  // volume already at its top, down while the boost is on.
  void onVolumeKey(bool up) {
    if (!mounted) return;
    // The phone said its volume is full, which the once-a-second reading may not know yet.
    if (up) prefs.set({'volume': 1.0});
    nudgeVolume(up ? 0.05 : -0.05);
  }

  void setBoost(double boost) {
    if (boost == engine.autoBoost) return;
    engine.autoBoost = boost;
    unawaited(AndroidHost.volumeKeys(open: true, boosted: boost > 1));
  }

  void toggleMute() {
    final muted = !prefs.get<bool>('muted');
    engine.device.write(muted: muted);
    prefs.set({'muted': muted});
    unawaited(engine.applyVolume());
  }

  // The device's volume keys, or its own volume panel, move the player's slider too.
  Future<void> followDevice() async {
    final now = await engine.device.changed();
    if (now == null || !mounted) return;
    // Lowered on the device itself: the boost goes, as it only plays on top of full volume.
    if (now.level < 0.999 && engine.autoBoost > 1) {
      setBoost(1);
      unawaited(engine.applyVolume());
    }
    prefs.set({'volume': now.level, 'muted': now.muted});
    if (!now.muted) {
      flash(volumeText(now.level, boost: engine.autoBoost, hand: prefs.number('boost')));
    }
  }

  // The sound track actually playing. The player's own choice reads as "auto", which names no
  // track, so the engine is asked which one it took.
  String playingAudio = '';

  Future<void> readAudio() async {
    final id = await engine.read('current-tracks/audio/id');
    if (mounted && id != playingAudio) setState(() => playingAudio = id);
  }

  // One change at a time: a second press while the window is still resizing would save the
  // half-resized size as the one to go back to.
  bool _resizing = false;

  Future<void> toggleFullscreen() async {
    if (_resizing) return;
    _resizing = true;
    final next = !fullscreen;
    try {
      await setFullscreen(next);
    } finally {
      _resizing = false;
    }
    if (mounted) setState(() => fullscreen = next);
  }

  // A small window that stays on top of everything else.
  Future<void> togglePip() async {
    // Android has its own small window, which the film enters and the system leaves.
    if (Platform.isAndroid) {
      final state = player.state;
      await AndroidHost.setPip(auto: playing, width: state.width ?? 16, height: state.height ?? 9);
      if (!await AndroidHost.enterPip()) flash('Picture in picture is off for Watcher');
      return;
    }
    final next = !pip;
    if (next) {
      if (fullscreen) await toggleFullscreen();
      windowBefore = await windowManager.getBounds();
      await windowManager.setMinimumSize(const Size(240, 135));
      await windowManager.setAlwaysOnTop(true);
      await windowManager.setSize(const Size(480, 270));
      await windowManager.setAlignment(Alignment.bottomRight);
    } else {
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setMinimumSize(const Size(360, 480));
      if (windowBefore != null) await windowManager.setBounds(windowBefore!);
    }
    if (mounted) setState(() => pip = next);
  }

  void markLoop() {
    final time = player.state.position;
    setState(() {
      if (loopA == null) {
        loopA = time;
      } else if (loopB == null && time > loopA!) {
        loopB = time;
      } else {
        loopA = loopB = null;
      }
    });
    unawaited(engine.loop(loopA, loopB));
  }

  void moveSubtitles(double by) {
    final next = ((prefs.delayOf(saveAs) + by) * 1000).round() / 1000;
    prefs.setDelay(saveAs, next);
    unawaited(engine.set('sub-delay', '$next'));
    flash('Subtitles ${next > 0 ? '+' : ''}${next.toStringAsFixed(1)} s');
  }

  // Spoken line, then subtitle, in either order: the gap between them is the correction.
  void hearSee({bool? line}) {
    final now = player.state.position.inMilliseconds / 1000;
    setState(() {
      if (line == true) heard = now;
      if (line == false) saw = now;
    });
    if (heard != null && saw != null) {
      moveSubtitles(heard! - saw!);
      setState(() => heard = saw = null);
    }
  }

  // The language chosen carries on to the next film: none after Off, a track's own language for
  // one inside the file, and no change for a file of the viewer's own.
  Future<void> pick(s.Subtitle? subtitle) async {
    setState(() => chosen = subtitle);
    if (subtitle == null) {
      // Only no longer drawn (see [inPlayer]).
      prefs.set({'subtitles': false});
      return;
    }
    prefs.set({'subtitles': true});
    if (subtitle.id.startsWith('track:')) {
      final id = subtitle.id.substring(6);
      final track = player.state.tracks.subtitle.where((t) => t.id == id).firstOrNull;
      // Gone with the copy it was in.
      if (track == null) return setState(() => chosen = null);
      chosenIn = stream?.url;
      final language = track.language;
      if (language != null && language.isNotEmpty) prefs.set({'subLang': language});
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
    if (inPlayer?.id == subtitle.id) return;
    final path = await s.fetchSubtitle(app.api, subtitle);
    if (path == null) return flash('That subtitle couldn’t load');
    // A file of its own, read beside the film: the film isn't read again for it.
    inPlayer = subtitle;
    await player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: subtitle.label, language: subtitle.lang),
    );
  }

  // The subtitle keys: off, or the first on offer. With none on offer they do nothing, so the
  // language chosen for the next film stays.
  void toggleSubtitles() {
    final first = groups.firstOrNull?.items.firstOrNull;
    if (chosen == null && first == null) return;
    unawaited(pick(chosen != null ? null : first));
  }

  void addOwnSubtitle(String path, String name) {
    final entry = s.Subtitle(id: 'own-$name', url: path, lang: 'own', label: name, release: name);
    setState(() => own.insert(0, entry));
    unawaited(pick(entry));
  }

  Future<void> screenshot() async {
    final bytes = await player.screenshot(format: 'image/png');
    if (bytes == null) return flash('Nothing to save yet');
    final folder = await getDownloadsDirectory() ?? await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    await File('${folder.path}/watcher-still-$stamp.png').writeAsBytes(bytes);
    flash('Saved to ${folder.path}');
  }

  void setSleep(int minutes) {
    sleepTimer?.cancel();
    setState(() => sleep = minutes);
    if (minutes > 0) {
      sleepTimer = Timer(Duration(minutes: minutes), () => unawaited(player.pause()));
    }
  }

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
    (f) => f.$2 == prefs.get<String>('fit') && f.$3 == prefs.get<String>('aspect'),
  );

  void cycleFrame() {
    final next = frames[(frameAt + 1) % frames.length];
    prefs.set({'fit': next.$2, 'aspect': next.$3});
    flash(next.$1);
    setState(() {});
  }

  void cyclePicture(String key, List<Object> list) {
    final next = list[(list.indexOf(prefs.values[key]!) + 1) % list.length];
    prefs.set({key: next});
    flash(
      key == 'zoom'
          ? 'Zoom ${((next as num) * 100).round()}%'
          : 'Aspect ${next == '' ? 'original' : next}',
    );
  }

  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final focused = FocusManager.instance.primaryFocus;
    // Typing in a box in the menu (a subtitle search, a time to jump to) is typing, not
    // shortcuts. Escape still closes the menu from there.
    final typing = typingInBox();
    if (typing && key != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (typing) focused?.unfocus();
    // With a menu open and one of its rows chosen with the keyboard, the arrows, Space and
    // Enter move through and pick in the menu instead of seeking or pausing.
    if (tab.isNotEmpty && focused != focus && !typing && key != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    reveal();
    // A held key repeats seeking and volume; anything that switches on and off happens once.
    final held = e is KeyRepeatEvent;
    final repeats = {
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
    }.contains(key);
    if (held && !repeats) return KeyEventResult.handled;
    final keys = HardwareKeyboard.instance;
    final by = keys.isControlPressed
        ? 60
        : keys.isShiftPressed
        ? 3
        : prefs.get<int>('skip');
    final speed = prefs.number('speed');
    if (key == LogicalKeyboardKey.arrowLeft) {
      skipBy(-by);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      skipBy(by);
    } else if (key == LogicalKeyboardKey.home) {
      seekTo(Duration.zero);
    } else if (key == LogicalKeyboardKey.end) {
      seekTo(player.state.duration - const Duration(seconds: 5));
    } else if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause) {
      unawaited(togglePlay());
    } else if (key == LogicalKeyboardKey.mediaFastForward) {
      skipBy(by);
    } else if (key == LogicalKeyboardKey.mediaRewind) {
      skipBy(-by);
    } else if ((key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        (skipShown != null || nextShown != null)) {
      // A remote's select, or Enter, takes the button on screen.
      skipShown != null ? skipPart() : goNext();
    } else if (key == LogicalKeyboardKey.mediaTrackNext) {
      if (nextHref != null) widget.router.go(nextHref!, replace: true);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      nudgeVolume(0.05);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      nudgeVolume(-0.05);
    } else if (key == LogicalKeyboardKey.escape) {
      if (tab.isNotEmpty) {
        setState(() => tab = menuParent[tab] ?? '');
      } else if (fullscreen) {
        unawaited(toggleFullscreen());
      } else {
        leave();
      }
    } else {
      final Map<String, VoidCallback> actions = {
        ' ': togglePlay,
        'k': togglePlay,
        'j': () => skipBy(-10),
        'l': () => skipBy(10),
        ',': () => engine.stepFrame(-1),
        '.': () => engine.stepFrame(1),
        '<': () => setSpeed((speed - 0.25).clamp(0.25, 4)),
        '>': () => setSpeed((speed + 0.25).clamp(0.25, 4)),
        'c': toggleSubtitles,
        for (var n = 0; n <= 9; n++) '$n': () => seekTo(player.state.duration * (n / 10)),
        'f': toggleFullscreen,
        'm': toggleMute,
        'p': togglePip,
        '[': () => setSpeed((speed - 0.25).clamp(0.25, 4)),
        ']': () => setSpeed((speed + 0.25).clamp(0.25, 4)),
        '=': () => setSpeed(1),
        'e': () => engine.stepFrame(1),
        'w': () => engine.stepFrame(-1),
        'v': toggleSubtitles,
        'g': () => moveSubtitles(-0.1),
        'h': () => moveSubtitles(0.1),
        'a': () => cyclePicture('aspect', aspects),
        'z': () => cyclePicture('zoom', zooms),
        'b': markLoop,
        if (skipShown != null) 's': skipPart,
        'n': () {
          if (nextHref != null) widget.router.go(nextHref!, replace: true);
        },
        't': () => flash(formatClock(player.state.position.inSeconds)),
        '?': () => setState(() => tab = tab == 'keys' ? '' : 'keys'),
      };
      final action = actions[(e.character ?? '').toLowerCase()];
      if (action == null) return KeyEventResult.ignored;
      action();
    }
    return KeyEventResult.handled;
  }

  // A click plays or pauses at once, and a second one soon after makes it fullscreen.
  void onClick() {
    if (tab.isNotEmpty) return setState(() => tab = '');
    final now = DateTime.now();
    final twice = now.difference(lastClick) < const Duration(milliseconds: 300);
    lastClick = now;
    unawaited(togglePlay());
    if (twice) unawaited(toggleFullscreen());
  }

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

  @override
  void dispose() {
    save();
    app.flushSync();
    FastLane.shared.release();
    for (final t in [
      hide,
      stall,
      noticeTimer,
      osdTimer,
      ticker,
      saver,
      sleepTimer,
      nextTimer,
      errorCheck,
      torrentTimer,
    ]) {
      t?.cancel();
    }
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
    BackSteps.remove(onBack);
    app.netSpeed.stopTesting(this);
    if (Platform.isAndroid) {
      AndroidHost.pip.removeListener(onAndroidPip);
      life?.dispose();
      unawaited(AndroidHost.setPip(auto: false));
      unawaited(AndroidHost.keepScreenOn(false));
      unawaited(AndroidHost.setBrightness(-1));
    }
    if (pip) {
      unawaited(windowManager.setAlwaysOnTop(false));
      unawaited(windowManager.setMinimumSize(const Size(360, 480)));
      if (windowBefore != null) unawaited(windowManager.setBounds(windowBefore!));
    }
    // Back upright outside the player; the next episode's player is already open when this one
    // closes, so it keeps the screen free.
    final stillWatching = widget.router.path.startsWith('/watch/');
    _open--;
    app.playersOpen.value = _open;
    // The next episode's player, open already, has the volume buttons now.
    if (Platform.isAndroid) {
      if (AndroidHost.onVolumeKey == onVolumeKey) AndroidHost.onVolumeKey = null;
      if (_open == 0) unawaited(AndroidHost.volumeKeys(open: false));
    }
    unawaited(() async {
      // The window's own state, not this page's: a player closed while the window was still
      // going fullscreen would otherwise leave it so.
      if (inFullscreen && !stillWatching) await setFullscreen(false);
      if (Platform.isAndroid && !stillWatching) {
        await SystemChrome.setPreferredOrientations(AndroidHost.restingOrientations);
      }
    }());
    focus.dispose();
    unawaited(engine.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    if (m == null) return NotFoundPage(router: widget.router);
    // However it came to nothing playing (no copies, none answering, no connection), the viewer
    // goes back with a line saying so.
    if (failed && !gaveUp) WidgetsBinding.instance.addPostFrameCallback((_) => giveUp());
    final size = MediaQuery.sizeOf(context);
    final touch = touchOf(context);
    if (androidPip) {
      return ColoredBox(
        color: Tone.screen,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ListenableBuilder(
              listenable: prefs,
              builder: (_, _) => _Picture(page: this, size: size),
            ),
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
      stream?.name ?? (ep == null && m.year != null ? '${m.year}' : null),
    ].nonNulls.join(', ');
    // With the menu closed, the keyboard belongs to the player: a row of the menu that had it is
    // gone, and Space should play or pause rather than go nowhere.
    if (tab.isEmpty && !focus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && tab.isEmpty && !focus.hasFocus && !typingInBox()) focus.requestFocus();
      });
    }
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: onKey,
      child: MouseRegion(
        cursor: shown ? SystemMouseCursors.basic : SystemMouseCursors.none,
        onHover: (_) => reveal(),
        child: Listener(
          onPointerSignal: onWheel,
          onPointerUp: (_) {
            if (tab.isEmpty && !typingInBox()) focus.requestFocus();
          },
          child: ColoredBox(
            color: Tone.screen,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ListenableBuilder(
                  listenable: prefs,
                  builder: (_, _) => _Picture(page: this, size: size),
                ),
                if (touch)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTouchTap,
                    onDoubleTapDown: (e) => tapAt = e.localPosition.dx,
                    onDoubleTap: onTouchDoubleTap,
                    onScaleStart: onDragStart,
                    onScaleUpdate: onScaleUpdate,
                    onScaleEnd: onScaleEnd,
                  )
                else
                  GestureDetector(behavior: HitTestBehavior.opaque, onTap: onClick),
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
                      child: _TopBar(page: this, title: m.title, sub: sub),
                    ),
                    Positioned(left: 0, right: 0, bottom: 0, child: _BottomBar(page: this)),
                  ],
                ],
                if (!started && !failed) const Center(child: _Loading()),
                StreamBuilder<bool>(
                  stream: player.stream.buffering,
                  builder: (_, b) => started && (b.data ?? false)
                      ? const Center(child: _Loading())
                      : const SizedBox.shrink(),
                ),
                if (osd.isNotEmpty)
                  Positioned(
                    top: Space.s10,
                    left: 0,
                    right: 0,
                    child: Center(child: _Osd(osd)),
                  ),
                if (notice.isNotEmpty && !failed)
                  Positioned(
                    bottom: 120,
                    left: 0,
                    right: 0,
                    child: Center(child: _Toast(page: this)),
                  ),
                if (!pip && tab.isEmpty && (skipShown != null || nextShown != null))
                  Positioned.fill(
                    child: SafeArea(
                      child: Stack(children: [_SkipCorner(page: this)]),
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
        final (x, y) = pictureScale(
          zoom: p.number('zoom'),
          flipX: p.get<bool>('flipX'),
          flipY: p.get<bool>('flipY'),
          aspect: p.get<String>('aspect'),
          width: (v.dw ?? 0).toDouble(),
          height: (v.dh ?? 0).toDouble(),
        );
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..rotateZ(p.get<num>('rotate') * 3.14159265 / 180)
            ..scaleByDouble(x, y, 1, 1),
          child: Video(
            controller: page.engine.video,
            controls: NoVideoControls,
            fit: fit,
            subtitleViewConfiguration: const SubtitleViewConfiguration(visible: false),
          ),
        );
      },
    );
  }
}

class _Subtitles extends StatelessWidget {
  const _Subtitles({required this.page, required this.size});

  final WatchPageState page;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final p = page.prefs;
    final color = Color(int.parse('ff${p.get<String>('subColor')}', radix: 16));
    final back = _subtitleBacks[p.get<String>('subBack')];
    final fontSize = (size.width / 1280).clamp(0.6, 1.6) * 30 * p.number('subSize') / 100;
    return IgnorePointer(
      child: StreamBuilder<List<String>>(
        stream: page.player.stream.subtitle,
        builder: (_, snapshot) {
          final text = (snapshot.data ?? const []).where((l) => l.isNotEmpty).join('\n');
          if (text.isEmpty || page.chosen == null) return const SizedBox.shrink();
          return Align(
            alignment: Alignment(0, p.number('subLine') / 50 - 1),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.s10),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: textStyle(size: fontSize, weight: 500, color: color, height: 1.3).copyWith(
                  backgroundColor: back,
                  shadows: back == null ? const [Shadow(blurRadius: 4, color: Tone.screen)] : null,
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

  @override
  Widget build(BuildContext context) => Container(
    padding:
        const EdgeInsets.fromLTRB(Space.s6, Space.s5, Space.s6, Space.s16) +
        MediaQuery.paddingOf(context).copyWith(bottom: 0),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color.fromRGBO(0, 0, 0, 0.7), Color(0x00000000)],
      ),
    ),
    child: Stack(
      children: [
        const Positioned.fill(child: WindowDrag()),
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
                  color: hover ? Tone.print : Tone.print.withValues(alpha: 0.85),
                ),
              ),
            ),
            const SizedBox(width: Space.s4),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: textStyle(weight: 600, height: 1.25)),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.3),
                    ),
                ],
              ),
            ),
          ],
        ),
      ],
    ),
  );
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
    builder: (_, hover) => Container(
      width: 44,
      height: 44,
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

  static const _back = {5: Icons.replay_5, 10: Icons.replay_10, 30: Icons.replay_30};
  static const _forward = {5: Icons.forward_5, 10: Icons.forward_10, 30: Icons.forward_30};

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
    final phone = MediaQuery.sizeOf(context).width <= phoneWidth;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final tab = page.tab;
    final inSubtitles = const ['subtitles', 'versions', 'sublang', 'timing', 'style'].contains(tab);
    void menu(String view, bool inMenu) {
      page.refresh(() => page.tab = inMenu ? '' : view);
      page.reveal();
    }

    return Container(
      padding:
          const EdgeInsets.fromLTRB(Space.s3, Space.s16, Space.s3, Space.s3) +
          MediaQuery.paddingOf(context).copyWith(top: 0),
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
          _SeekBar(page: page),
          Row(
            children: [
              _Tool(
                icon: page.playing ? Icons.pause : Icons.play_arrow,
                label: page.playing ? 'Pause' : 'Play',
                onTap: page.togglePlay,
              ),
              if (!page.noSeek && !phone) ...[
                for (final back in const [true, false])
                  _Tool(
                    icon: Icons.replay,
                    label: '${back ? 'Back' : 'Forward'} ${page.prefs.get<num>('skip')} seconds',
                    onTap: () => page.skipBy((back ? -1 : 1) * page.prefs.get<num>('skip').toInt()),
                    child: _SkipIcon(by: page.prefs.get<num>('skip').toInt(), back: back),
                  ),
              ],
              if (page.nextHref != null)
                _Tool(
                  icon: Icons.skip_next,
                  label: 'Next episode',
                  onTap: () => page.widget.router.go(page.nextHref!, replace: true),
                ),
              _Sound(page: page, phone: phone),
              const SizedBox(width: Space.s2),
              Expanded(child: narrow ? const SizedBox.shrink() : _Times(page: page)),
              // A phone's row is full; Audio is also in the settings menu.
              if (!(phone && touchOf(context)))
                _Tool(
                  icon: Icons.graphic_eq,
                  label: 'Audio track',
                  on: tab == 'audio',
                  onTap: () => menu('audio', tab == 'audio'),
                ),
              _Tool(
                icon: Icons.aspect_ratio,
                label:
                    'Aspect ratio: ${page.frameAt < 0 ? 'Custom' : WatchPageState.frames[page.frameAt].$1}',
                on: page.frameAt > 0,
                onTap: page.cycleFrame,
              ),
              _Tool(
                icon: Icons.closed_caption_outlined,
                label: 'Subtitles',
                on: inSubtitles,
                onTap: () => menu('subtitles', inSubtitles),
              ),
              _Tool(
                icon: Icons.settings_outlined,
                label: 'Player settings',
                on: tab.isNotEmpty && !inSubtitles && tab != 'audio',
                onTap: () => menu('main', tab.isNotEmpty && !inSubtitles && tab != 'audio'),
              ),
              if (!phone || Platform.isAndroid)
                _Tool(
                  icon: Icons.picture_in_picture_alt_outlined,
                  label: 'Picture in picture',
                  onTap: page.togglePip,
                ),
              _Tool(
                icon: page.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                label: 'Fullscreen',
                onTap: page.toggleFullscreen,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Times extends StatelessWidget {
  const _Times({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    stream: page.player.stream.position,
    builder: (_, _) {
      final state = page.player.state;
      final at = state.position.inSeconds, length = state.duration.inSeconds;
      // While it loads the length isn't known yet, so there's nothing to say ("0:00 / 0:00");
      // a live stream that never has one shows only how far it's played.
      return Text(
        length > 0
            ? '${formatClock(at)} / ${formatClock(length)}'
            : at > 0
            ? formatClock(at)
            : '',
        maxLines: 1,
        overflow: TextOverflow.clip,
        style: textStyle(size: TypeSize.fs15, height: 1.2),
      );
    },
  );
}

// The volume slides out when the pointer comes to it. Under touch a tap opens it, and holding
// the speaker mutes.
class _Sound extends StatefulWidget {
  const _Sound({required this.page, required this.phone});

  final WatchPageState page;
  final bool phone;

  @override
  State<_Sound> createState() => _SoundState();
}

class _SoundState extends State<_Sound> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final page = widget.page;
    final touch = touchOf(context);
    return ListenableBuilder(
      listenable: page.prefs,
      builder: (_, _) {
        final muted = page.prefs.get<bool>('muted');
        final volume = page.prefs.number('volume');
        final icon = muted || volume == 0
            ? Icons.volume_off
            : volume < 0.5
            ? Icons.volume_down
            : Icons.volume_up;
        return MouseRegion(
          onEnter: touch ? null : (_) => setState(() => open = true),
          onExit: touch ? null : (_) => setState(() => open = false),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (touch)
                GestureDetector(
                  onLongPress: page.toggleMute,
                  child: _Tool(
                    icon: icon,
                    label: open ? 'Close volume' : 'Volume',
                    on: open,
                    onTap: () {
                      setState(() => open = !open);
                      page.reveal();
                    },
                  ),
                )
              else
                _Tool(icon: icon, label: muted ? 'Unmute' : 'Mute', onTap: page.toggleMute),
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: ease,
                width: open && (touch || !widget.phone) ? 92 : 0,
                clipBehavior: Clip.hardEdge,
                decoration: const BoxDecoration(),
                child: Material(
                  type: MaterialType.transparency,
                  child: SliderTheme(
                    data: const SliderThemeData(
                      trackHeight: 2,
                      activeTrackColor: Tone.print,
                      inactiveTrackColor: Tone.ruleStrong,
                      thumbColor: Tone.print,
                      overlayShape: RoundSliderOverlayShape(overlayRadius: 8),
                      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
                      padding: EdgeInsets.zero,
                    ),
                    child: Slider(value: muted ? 0 : volume, onChanged: page.setVolume),
                  ),
                ),
              ),
            ],
          ),
        );
      },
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

  // Under touch there's no pointer to rest on the bar, so the time shows while a finger drags it.
  void follow(double? dx) => setState(() {
    hover = dx;
    over = dx != null;
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final page = widget.page;
      final width = box.maxWidth;
      final touch = touchOf(context);
      return Opacity(
        opacity: page.noSeek ? 0.5 : 1,
        child: MouseRegion(
          cursor: page.noSeek ? SystemMouseCursors.basic : SystemMouseCursors.click,
          onEnter: (_) => setState(() => over = true),
          onHover: (e) => setState(() => hover = e.localPosition.dx),
          onExit: (_) => setState(() {
            over = false;
            hover = null;
          }),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: page.noSeek ? null : (e) => seekAt(e.localPosition.dx, width),
            onHorizontalDragStart: page.noSeek || !touch ? null : (e) => follow(e.localPosition.dx),
            onHorizontalDragUpdate: page.noSeek
                ? null
                : (e) {
                    seekAt(e.localPosition.dx, width);
                    if (!touch) return;
                    follow(e.localPosition.dx);
                    page.reveal();
                  },
            onHorizontalDragEnd: touch ? (_) => follow(null) : null,
            onHorizontalDragCancel: touch ? () => follow(null) : null,
            child: SizedBox(
              height: touch ? 32 : 22,
              child: StreamBuilder<Duration>(
                stream: page.player.stream.position,
                builder: (_, _) {
                  final state = page.player.state;
                  final total = state.duration.inMilliseconds;
                  double part(Duration d) =>
                      total == 0 ? 0 : (d.inMilliseconds / total).clamp(0.0, 1.0);
                  return CustomPaint(
                    painter: _Bar(
                      played: part(state.position),
                      loaded: part(state.buffer),
                      thick: over,
                    ),
                    child: hover == null || total == 0
                        ? null
                        : Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                left: (hover! - 28).clamp(0, width - 56),
                                top: -30,
                                child: Container(
                                  width: 56,
                                  padding: const EdgeInsets.symmetric(vertical: 3),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: const Color.fromRGBO(0, 0, 0, 0.8),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    formatClock(
                                      (state.duration.inSeconds * (hover! / width)).round(),
                                    ),
                                    style: textStyle(size: TypeSize.fs13, height: 1.2),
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
      );
    },
  );
}

class _Bar extends CustomPainter {
  _Bar({required this.played, required this.loaded, required this.thick});

  final double played, loaded;
  final bool thick;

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
    bar(played, Tone.print);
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
      old.played != played || old.loaded != loaded || old.thick != thick;
}

// The small window keeps only what it needs.
class _PipBar extends StatelessWidget {
  const _PipBar({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned(top: 0, left: 0, right: 0, height: 40, child: WindowDrag()),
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
              onTap: page.togglePip,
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
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text, style: textStyle(weight: 600, height: 1.3)),
    ),
  );
}

class _Toast extends StatelessWidget {
  const _Toast({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final better = page.noSeek
        ? page.order.indexed.where((e) => e.$1 != page.at && !e.$2.cantSeek).firstOrNull?.$1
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
            child: Text(page.notice, style: textStyle(size: TypeSize.fs15, height: 1.3)),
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

// Skip intro (or recap) and Next episode, bottom right: above the controls while they show, lower
// down when they don't, clear of the subtitles in the middle.
class _SkipCorner extends StatelessWidget {
  const _SkipCorner({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final controls = page.shown || !page.playing;
    final skip = page.skipShown, next = page.nextShown;
    return AnimatedPositioned(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: ease,
      right: edge(MediaQuery.sizeOf(context).width),
      bottom: controls ? (touchOf(context) ? 100 : 90) : Space.s10,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (skip != null)
            _SkipButton(
              key: ValueKey(skip),
              label: skip.kind == 'recap' ? 'Skip recap' : 'Skip intro',
              icon: Icons.fast_forward,
              time: _skipFor,
              running: page.playing,
              onTap: page.skipPart,
              onDone: () => page.skipExpired(skip),
            ),
          if (skip != null && next != null) const SizedBox(width: Space.s3),
          if (next != null)
            _SkipButton(
              key: ValueKey(next),
              label: 'Next episode',
              icon: Icons.skip_next,
              time: _nextFor,
              running: page.playing,
              onTap: page.goNext,
              onDone: () => page.skipExpired(next),
            ),
        ],
      ),
    );
  }
}

// A button that fills from the left in a lighter tone as its time to be used runs out, then
// tells [onDone]. The time stands still while the film is paused.
class _SkipButton extends StatefulWidget {
  const _SkipButton({
    super.key,
    required this.label,
    required this.icon,
    required this.time,
    required this.running,
    required this.onTap,
    required this.onDone,
  });

  final String label;
  final IconData icon;
  final Duration time;
  final bool running;
  final VoidCallback onTap, onDone;

  @override
  State<_SkipButton> createState() => _SkipButtonState();
}

class _SkipButtonState extends State<_SkipButton> with SingleTickerProviderStateMixin {
  late final AnimationController used = AnimationController(vsync: this, duration: widget.time)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) widget.onDone();
    });

  @override
  void initState() {
    super.initState();
    if (widget.running) used.forward();
  }

  @override
  void didUpdateWidget(_SkipButton old) {
    super.didUpdateWidget(old);
    if (widget.running == old.running) return;
    if (widget.running) {
      used.forward();
    } else {
      used.stop();
    }
  }

  @override
  void dispose() {
    used.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final seconds = widget.time.inSeconds;
    return Tap(
      onTap: widget.onTap,
      label: widget.label,
      builder: (_, hover) => Container(
        constraints: const BoxConstraints(minHeight: 40),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: hover
              ? const Color.fromRGBO(34, 34, 32, 0.92)
              : const Color.fromRGBO(0, 0, 0, 0.75),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Tone.ruleStrong),
        ),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: used,
                builder: (_, _) {
                  // With motion reduced, the fill moves a second at a time instead of gliding.
                  final part = still && seconds > 0
                      ? (used.value * seconds).floor() / seconds
                      : used.value;
                  return FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: part,
                    child: ColoredBox(color: Tone.print.withValues(alpha: 0.16)),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.s3, Space.s2, Space.s4, Space.s2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, size: 20, color: Tone.print),
                  const SizedBox(width: Space.s2),
                  Text(
                    widget.label,
                    style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.2),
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
          'Next episode starts in ${page.countdown} second${page.countdown == 1 ? '' : 's'}',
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
              label: 'Play now',
              onTap: () => page.widget.router.go(page.nextHref!, replace: true),
            ),
            LinkButton(
              label: 'Stay here',
              onTap: () {
                page.nextTimer?.cancel();
                page.refresh(() => page.countdown = null);
              },
            ),
          ],
        ),
      ],
    ),
  );
}
