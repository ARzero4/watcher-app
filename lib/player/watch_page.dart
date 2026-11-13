// The player, as src/pages/WatchStream.jsx. The address holds only the title, episode and
// choice, so opening it again asks the add-ons again.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max, min;

import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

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
import 'best_copies.dart' show GoodCopies, Weighing, fasterStart, slowStart;
import 'bottom_tools.dart';
import 'decoders.dart';
import 'engine.dart';
import 'health.dart';
import 'lane_worker.dart';
import 'mini_player.dart';
import 'net_speed.dart' show aimFor, dataSaverOn, saverHeight;
import 'opened_file.dart';
import 'player_menu.dart';
import 'prefs.dart';
import 'probe.dart';
import 'seek_preview.dart';
import 'screen_hdr.dart';
import 'segments.dart';
import 'sound_sampler.dart';
import 'stream_info.dart';
import 'streams.dart' as s;
import 'streams_ahead.dart';
import 'subtitle_sync.dart';
import 'subtitles_apart.dart';
import 'system_media.dart';
import 'tester.dart';
import 'torrents.dart';
import 'volume_boost.dart';

const _stalled = Duration(seconds: 20); // the check found the host, so this is a slow start
// How long a copy's check is waited for before the film opens anyway. A clear no that comes
// later, before the film has started, still moves on to the next copy.
const _quickLook = Duration(milliseconds: 1500);
const _torrentStalled = Duration(seconds: 60); // peers take a while to find
const _errorGrace = Duration(milliseconds: 1500);
const _hideAfter = Duration(seconds: 2);
const _upNextSeconds = 10;
const _noticeFor = Duration(seconds: 5);
const _osdFor = Duration(milliseconds: 1200);
const _subtitleBacks = {'none': null, 'soft': Color.fromRGBO(0, 0, 0, 0.55), 'solid': Tone.screen};
const _swipeSeconds = 90; // a swipe across the whole picture
const _dragStart = 16.0; // how far a finger moves before a drag counts
const _zoomLeast = 0.5;
const _zoomMost = 4.0;

class WatchPage extends StatefulWidget {
  const WatchPage({super.key, required this.address, required this.router, this.mini = false});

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

class WatchPageState extends State<WatchPage> {
  late final Map<String, String> params = widget.address.queryParameters;
  // A video file another app opened Watcher with (opened_file.dart), rather than a title from
  // the catalogue: it plays alone, as a copy on this device.
  late final OpenedFile? opened = widget.slug == OpenedFiles.slug
      ? OpenedFiles.byId(int.tryParse(params['f'] ?? ''))
      : null;
  late final data.Title? movie = opened != null ? null : app.catalogue.title(widget.slug);
  late final PlayerPrefs prefs = app.playerPrefs;
  late final Engine engine = Engine(prefs);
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
  late final List<data.Season> seasons = ep == null ? const [] : app.catalogue.seasons(widget.slug);
  late final String? following = ep == null ? null : s.nextEpisode(seasons, ep!);
  late final String? before = ep == null ? null : s.previousEpisode(seasons, ep!);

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
    if (Decoders.here == null) return dataSaverNow() ? saverHeight : null;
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
    // The lane fetching as hard as it can (every connection busy) and still short of what it
    // holds ahead: that is the line's own speed now, which may be lower than it was.
    if (throughLane && Lane.shared.flatOut) {
      app.netSpeed.flatOut(seen);
    } else {
      app.netSpeed.saw(seen);
    }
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

  // How the film is doing (health.dart): the time to its first picture, its stops to load, and
  // the light by the health line.
  final health = PlayHealth();

  // Whether the film is held up, waiting for more of it: meant to be playing, under way, and its
  // time hasn't moved for 0.6 s. This, not media_kit's "buffering", shows the loading circle
  // once a film plays: media_kit's follows mpv's core-idle, which is also on while a track or a
  // copy starts, after a seek, and in moments the picture goes on moving, so the circle often
  // sat over a playing film.
  final stalled = ValueNotifier<bool>(false);
  Duration _lastPos = Duration.zero;
  DateTime _lastMove = DateTime.now();
  Timer? stallTimer;

  void checkStall() {
    if (!mounted) return;
    final now = DateTime.now(), at = player.state.position;
    if (at != _lastPos) {
      _lastPos = at;
      _lastMove = now;
    }
    final held =
        started &&
        playing &&
        !player.state.completed &&
        now.difference(_lastMove) > const Duration(milliseconds: 600);
    if (held == stalled.value) return;
    stalled.value = held;
    onBuffering(held);
  }

  void onBuffering(bool waiting) {
    health.waiting(waiting);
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
    // Moving copy stays rare (tester.dart's Moves): not with plenty loaded, not soon after the
    // copy started or after the last move. A film stopped to load is the exception.
    if (!stuck && !keepingUp.moves.may(ahead: loadedAhead, forSpeed: struggling)) return;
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
      final loaded = await readAhead() ?? 0;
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
    keepingUp.moved();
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
    app.hosts.stuck(current.url);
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
    keepingUp.moved();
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
          app.tester.forget([x.url]);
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
    keepingUp.moved();
    unawaited(moveWhenReady(target));
  }

  // Auto doesn't switch straight away: the new copy is fetched in the background first (its
  // header, its index and the stretch from where the film is), and the switch happens once
  // that's here, so the new copy plays at once instead of stopping to load. If it doesn't
  // arrive in time, the film stays on the copy it has, and Auto tries again later.
  s.Stream? warming;

  // Auto moves quietly: the Quality list shows what's playing, and nothing pops up over the film.
  // [why], when given, is said as the move is made.
  Future<void> moveWhenReady(s.Stream target, {String? why}) async {
    if (warming != null) return;
    warming = target;
    try {
      if (target.kind == 'file' && target.url.startsWith('http')) {
        final duration = player.state.duration.inMilliseconds;
        // A few seconds on from now, as getting ready takes a moment.
        final from = player.state.position.inMilliseconds + 8000;
        final minutes = viewing.minutes ?? 0;
        final bytes = StreamInfo.of(target).bytes;
        final ready = await Lane.shared.warm(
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
        if (stream != target) Lane.shared.unwarm(target.url);
        return;
      }
      moveTo(order.indexOf(target));
      if (why != null) say(why);
    } finally {
      warming = null;
    }
  }

  // What the copies are like, tested beside the film (tester.dart): this one and the next few,
  // within what one film may spend on tests. The film never waits on them, and nothing is tested
  // while a copy opens: they share its line. Each test reads what its copy's need calls for.
  // Under Data Saver, a sixth of that.
  int testBudget = (dataSaverNow() ? 4 : 24) * 1024 * 1024;

  Future<void> testAhead() async {
    if (!started || testBudget < 256 * 1024 || app.offline.value) return;
    final minutes = viewing.minutes;
    final next = [
      for (final x in order.skip(at))
        if (!broken.contains(x.url) && x.addon != 'This device') x,
    ];
    final spent = await app.tester.ahead(
      next,
      budget: testBudget,
      need: (x) => needOf(x, minutes, app.tester.of(x.url)),
    );
    testBudget -= spent;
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
    final duration = double.tryParse(await engine.read('demuxer-cache-duration'));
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
      moveWhenReady(target, why: 'This copy couldn’t keep up. Carrying on from a faster one…'),
    );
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
  // The window's own state (window_bar.dart), so the next episode carries on as the last one
  // was, fullscreen or in the small window, and the system's own fullscreen is followed.
  bool get fullscreen => inFullscreen;
  bool get pip => inPip;
  // A phone (an Android device that stays upright outside the player): its player is always
  // sideways and fills the screen, with no fullscreen button. A tablet or TV isn't one.
  bool get phoneHeld => Platform.isAndroid && !onTv && AndroidHost.restingOrientations.isNotEmpty;
  // Players open now: the next episode's opens before the last one closes. And of those, the
  // ones in the full window rather than the mini player.
  static int _open = 0;
  static int _full = 0;
  Duration startAt = Duration.zero;
  double wheel = 0;
  final clicks = DoubleClick();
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
  // Android: the film alone, in the system's small window. The next episode opens in it too.
  bool androidPip = AndroidHost.pip.value;
  AppLifecycleListener? life;
  // A finger dragging across the picture: what it changes, from where, and to what.
  Offset? dragFrom;
  String dragging = '';
  double dragBase = 0;
  double zoomBase = 1;
  Duration? dragTo;
  double tapAt = 0;
  double light = 0.5;
  // Whether the brightness was set by a swipe, so it comes back after the mini player.
  bool lightSet = false;
  // A brightness swiped to, kept for the next episode until the player is closed.
  static double? _carriedLight;
  // The screen's changes for the mini player and back, one after another.
  Future<void> _screenSteps = Future.value();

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
    // Nothing plays here, but an add-on offered it as a link (a web page, a YouTube video): that
    // opens in the browser.
    final link = answer?.streams
        .where((x) => x.kind == 'link' && x.externalUrl != null)
        .firstOrNull
        ?.externalUrl;
    leave();
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: Tone.surface3,
          content: Text(
            opened != null
                ? 'This file wouldn’t play.'
                : offline
                ? 'Couldn’t reach Watcher to find this. Check your connection and try again.'
                : link != null
                ? 'This plays only on its own site.'
                : 'This isn’t available to watch right now. Try again later.',
            style: textStyle(size: TypeSize.fs15, height: 1.3),
          ),
          action: offline || link == null
              ? null
              : SnackBarAction(
                  label: 'Open in browser',
                  onPressed: () => unawaited(openLink(link)),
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

  String? get previousHref => before == null ? null : s.watchHref(widget.slug, before);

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
          subtitle: ep != null ? s.episodeLabel(ep!) : (m?.year != null ? '${m!.year}' : ''),
          duration: player.state.duration,
          position: player.state.position,
          playing: playing,
          hasNext: nextHref != null,
          hasPrevious: previousHref != null,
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
      case MediaKey.pause:
        unawaited(player.pause());
      case MediaKey.toggle:
        unawaited(togglePlay());
      case MediaKey.next:
        toEpisode(true);
      case MediaKey.previous:
        toEpisode(false);
      case MediaKey.forward:
        skipBy(prefs.get<int>('skip'));
      case MediaKey.rewind:
        skipBy(-prefs.get<int>('skip'));
      case MediaKey.seek:
        if (c.position != null) seekTo(c.position!);
    }
  }

  // The newest player on screen answers the system; the one closing behind it doesn't.
  static int _newest = 0;
  final int _myTurn = ++_newest;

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
    final place = file != null
        ? OpenedFiles.placeOf(prefs, file)
        : (app.store.resumeOf(saveAs)?['time'] as num?)?.toDouble();
    startAt = Duration(milliseconds: ((place ?? 0) * 1000).round());
    savedLength = file != null
        ? null
        : (app.store.resumeOf(saveAs)?['duration'] as num?)?.toDouble();
    subs.addAll([
      player.stream.playing.listen((v) {
        if (!mounted) return;
        // Going on from a pause: the time is given a moment to move before it counts as held.
        if (v) _lastMove = DateTime.now();
        setState(() => playing = v);
        tellSystem();
        if (Platform.isAndroid) followPlaying(v);
        if (v) {
          countdown = null;
          askStill = false;
          nextTimer?.cancel();
        } else {
          keepPlace();
          save();
          // A pause is a good moment to send the place to the account at once.
          unawaited(app.flushSync());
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
        if (!mounted) return;
        setState(() {});
        // The file's own subtitles are known now: C pressed before there were any goes on.
        if (started && chosen == null && subtitlesAsked && subtitlesOnOffer) toggleSubtitles();
      }),
      // Before the film starts, media_kit's own word on it; once it plays, [checkStall]'s.
      player.stream.buffering.listen((b) {
        if (!started) onBuffering(b);
      }),
      SystemMedia.shared.commands.listen((c) {
        if (_myTurn == _newest) onSystemCommand(c);
      }),
      // Headphones out, or the speakers changed: pause, and stay paused.
      SystemMedia.shared.headphonesOut.listen((_) {
        if (mounted && _myTurn == _newest && playing) {
          unawaited(player.pause());
          flash('Paused: the headphones were taken out');
        }
      }),
    ]);
    // Development only: what the engine complained about, as a picture can't show it.
    if (shots.isNotEmpty) {
      subs.add(player.stream.error.listen((e) => debugPrint('watcher-player $e')));
    }
    saver = Timer.periodic(const Duration(seconds: 5), (_) {
      if (playing) save();
      tellSystem();
      unawaited(watchDrops());
      unawaited(sampleSpeed().then((_) => adapt()).then((_) => keepUp()));
    });
    stallTimer = Timer.periodic(const Duration(milliseconds: 200), (_) => checkStall());
    var ticks = 0;
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      syncTick();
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
      unawaited(followDevice());
      followSkips();
      health.tick(playing: playing);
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
    // The first player in the full window: one in the mini player doesn't count, so a film
    // started while another is in the box opens as any film does.
    final first = _full == 0;
    _open++;
    if (!widget.mini) _full++;
    app.playersOpen.value = _open;
    windowModes.addListener(onWindowMode);
    LastInput.watch();
    // A brightness swiped to during the episode before carries on here (after the one before
    // has gone, which gives the screen back as it closes).
    final carried = _carriedLight;
    if (Platform.isAndroid && !widget.mini && carried != null) {
      light = carried;
      lightSet = true;
      Future<void>.delayed(const Duration(milliseconds: 500), () {
        if (mounted && _carriedLight == carried) unawaited(AndroidHost.setBrightness(carried));
      });
    }
    // A sleep timer set during the episode before carries on here.
    if (_sleepAt != null) WidgetsBinding.instance.addPostFrameCallback((_) => followSleep());
    HardwareKeyboard.instance.addHandler(onMiniKey);
    HardwareKeyboard.instance.addHandler(onLostKey);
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
      // The phone's volume buttons reach the player once they'd do nothing more on their own. A
      // TV's volume stays the TV's.
      if (!onTv) {
        AndroidHost.onVolumeKey = onVolumeKey;
        unawaited(AndroidHost.volumeKeys(open: true));
      }
      life = AppLifecycleListener(onHide: onHidden);
      unawaited(AndroidHost.brightness().then((v) => light = v));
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
    unawaited(AndroidHost.keepScreenOn(on, network: stream?.addon != 'This device'));
    unawaited(
      AndroidHost.setPip(
        auto: on && !widget.mini,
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
  }

  // The window went in or out of fullscreen or the small window, asked here or by the system.
  void onWindowMode() {
    if (mounted) setState(() {});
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
    prefs.set({'zoom': zoom}, soon: true);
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
        lightSet = true;
        _carriedLight = level;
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

  // The list is asked for while the engine starts, so neither waits on the other: one asked for
  // ahead (streams_ahead.dart) when there's one still fresh, or a new one now.
  Future<void> begin() async {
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

  // [early]: the list already asked for (begin); [earlyAhead], whether it was asked ahead, so a
  // failure there is asked again.
  Future<void> ask({
    bool again = false,
    Future<s.StreamAnswer>? early,
    bool earlyAhead = false,
  }) async {
    final m = movie;
    if (m == null) return;
    // The add-ons' subtitles are asked for beside the list, which doesn't wait for them.
    final subtitles = findSubtitles(app.api, m, ep);
    // A list asked for ahead (streams_ahead.dart), when there's one still fresh.
    final ahead = early ?? (again ? null : StreamsAhead.take(m.slug, ep));
    final wasAhead = early != null ? earlyAhead : ahead != null;
    var found = ahead == null ? await s.findStreams(app.api, m, ep, again: again) : await ahead;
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
    // lately, or the best one tested and found good; failing those, the one Auto would choose,
    // by Auto's own rule. The ranking above only orders the rest, to fall back on.
    if (params['pick'] == null) {
      final start = weighing.startOn(ranked, binge: params['binge']) ?? autoStart(ranked);
      if (start != null) ranked = [start, ...ranked.where((x) => x != start)];
      // Copies on hosts that failed twice in a row lately go after the rest.
      ranked = app.hosts.order(ranked, (x) => x.url);
    }
    // The downloaded copy stays first whatever the ranking thinks of it, unless another stream
    // was picked by hand.
    if (local != null && params['pick'] == null) {
      final mine = ranked.where((x) => x.url == local.file).toList();
      ranked = [...mine, ...ranked.where((x) => x.url != local.file)];
    }
    // Nothing known yet of the copies Play would start on: the best few race (raceStart).
    if (params['pick'] == null && local == null) ranked = await raceStart(ranked);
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
        if (!started || chosen != null) return;
        if (subtitlesAsked) return toggleSubtitles();
        restoreSubtitles();
        unawaited(primeSubtitles());
        unawaited(showSecondSubtitles());
      }),
    );
  }

  // Play pressed with nothing known of the copies it would start on (none tested before Play):
  // the best two or three (two where data costs) are asked, a quarter second apart, and the first
  // to answer well plays (tester.dart's race). Their answers count as their checks. A web file
  // is asked through the fast lane, as it would open: the winner's connection and first part are
  // then the ones it plays from, not asked for again, and the others' are let go. A list (HLS,
  // DASH) is asked for a quick read. Gives the order with the winner first, or as it was.
  Future<List<s.Stream>> raceStart(List<s.Stream> ranked) async {
    final first = ranked.firstOrNull;
    if (first == null || app.offline.value || !Tester.testable(first)) return ranked;
    if (app.tester.of(first.url)?.alive == true) return ranked;
    final top = [
      for (final x in ranked.take(meteredNow() ? 2 : 3))
        if (Tester.testable(x) && !app.tester.knownDead(x.url)) x,
    ];
    if (top.length < 2) return ranked;
    // The lane's addresses of the files raced, and, once the race is over, the copy kept.
    final opened = <String, String>{};
    var over = false;
    String? kept;
    final resume = resumeFraction;
    Future<Verdict> look(s.Stream x) async {
      if (x.kind != 'file' || !x.url.startsWith('http') || x.live) return quickRead(x);
      final lane = await Lane.shared.open(x.url, x.headers, resume: resume);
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

    final winner = await race(
      top,
      look,
      found: (x, v) {
        app.tester.raced(x, v);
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
    if (winner == null) return ranked;
    return [winner, ...ranked.where((x) => x != winner)];
  }

  // Every stream is checked as soon as the list arrives, all at once (a first byte each), so
  // dead hosts cost no time of their own. [_checksAtOnce] only guards against a list of
  // hundreds; past it they go in the player's order, the copy opening ahead of the rest.
  static const _checksAtOnce = 64;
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
          if (alive == false && !started && this.stream?.url == stream.url && opening) {
            skipStream('The host isn’t answering');
          }
        }),
      );
    }
    _nextChecks();
  }

  void _nextChecks() {
    while (_checking < _checksAtOnce && _checkQueue.isNotEmpty) {
      _runCheck(_checkQueue.removeAt(0));
    }
  }

  void _runCheck((s.Stream, Completer<bool?>) job) {
    _checking++;
    unawaited(
      checkOne(job.$1)
          .then(job.$2.complete, onError: (Object _) => job.$2.complete(null))
          .whenComplete(() {
            _checking--;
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
    heard: (a) {
      heardFrom[x.url] = a;
      app.hosts.heard(x.url, a);
      app.tester.answered(x.url, a, kind: x.kind);
    },
  );

  // A copy is opening, not yet playing.
  bool opening = false;

  Future<void> load() async {
    stall?.cancel();
    errorCheck?.cancel();
    torrentTimer?.cancel();
    torrentWatch = null;
    final run = ++loads;
    // Waiting on the copy before says nothing about this one; how it played goes to its host.
    waitingSince = null;
    waits.clear();
    throughLane = false;
    feedHealth();
    health.opening();
    // The line over the timeline speaks of this copy only.
    loadedAhead = 0;
    neededSpeed = null;
    setState(() {
      started = false;
      noSeek = false;
    });
    opening = false;
    while (stream != null) {
      final current = stream!;
      // A copy found to be one the player can't show (a protected stream) isn't tried.
      if (!current.playsHere) {
        tried.add((current.name, 'It’s protected, so it can’t play here'));
        setState(() => at++);
        continue;
      }
      // A copy found dead in the last few minutes (by its check, a test, or a torrent no one
      // shares) is passed over at once; one found to answer opens at once, with no check of its
      // own (the fast lane's opening request is its check).
      final known = app.tester.of(current.url);
      if (known?.dead ?? false) {
        tried.add((current.name, 'The host isn’t answering'));
        setState(() => at++);
        continue;
      }
      if (known?.alive == true) break;
      // A web file goes to the fast lane, whose first request is its check (load() below):
      // nothing waits on a separate one.
      if (current.kind == 'file' && current.url.startsWith('http') && !current.live) break;
      final check = checkNow(current);
      // A host in trouble lately is heard out; any other opens after a quick look, the check
      // going on beside it, so a slow answer doesn't hold the film up.
      final alive = app.hosts.troubled(current.url)
          ? await check
          : await check.timeout(_quickLook, onTimeout: () => null);
      if (run != loads || !mounted) return;
      if (alive != false) break;
      tried.add((current.name, 'The host isn’t answering'));
      setState(() => at++);
    }
    final current = stream;
    if (current == null) return;
    var address = current.url;
    // Moving off a torrent to another kind of copy: the helper stops fetching and sharing the
    // one before (opening another torrent lets it go by itself).
    if (current.kind != 'torrent') stopTorrent();
    if (current.kind == 'torrent') {
      final helper = await Torrents.shared;
      // The film's length lets the helper size how far ahead it reads.
      final minutes = viewing.minutes;
      final opened = await helper?.open(
        current.url,
        file: current.fileIdx,
        minutes: minutes,
        // Where it resumes comes with its start and end.
        at: startAt,
      );
      if (run != loads || !mounted) return;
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
      final hasArchive = (await engine.read('protocol-list')).split(',').contains('archive');
      if (run != loads || !mounted) return;
      if (!hasArchive || head == null || s.storedArchive(head) != true) {
        return skipStream('It needs downloading before it can play');
      }
      address = s.archiveAddress(address, current.filename);
    }
    // A web file comes through the fast lane, several parts at once, when its host allows. At
    // full speed on Wi-Fi; on a phone's mobile data only when chosen in Settings; never under
    // Data Saver, which also stops it loading ahead while paused.
    Lane.shared.follow(
      Listenable.merge([app.downloads, prefs, dataSaverOn]),
      () => laneRules(
        wifi: app.downloads.onWifi && !dataSaverNow(),
        mobileFull: prefs.get<bool>('mobileFull') && !dataSaverNow(),
        loadPaused: prefs.get<bool>('loadPaused'),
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
      // One request opens the copy and checks it: the lane asks for its first part, and the
      // answer says whether it's there, its size and whether it sends parts.
      final lane = await Lane.shared.open(
        address,
        headers,
        mirrors: mirrors,
        known: s.laneKnows(heardFrom[current.url] ?? app.tester.of(current.url)?.answer),
        // Where the film resumes, so that stretch comes with the start.
        resume: resumeFraction,
      );
      final fast = lane.address;
      final heard = lane.heard;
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
      if (fast == address && heard != null && (heard.gone || heard.html || heard.timedOut)) {
        answered[current.url] = false;
        return skipStream('The host isn’t answering');
      }
      if (fast != address) {
        address = fast;
        headers = const {};
        throughLane = true;
        laneBefore = Lane.shared.received;
        laneSince = DateTime.now();
      }
    } else if ((current.kind == 'hls' || current.kind == 'dash') && address.startsWith('http')) {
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
          height: View.of(context).display.size.shortestSide.round(),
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
    // One film at a time: parts kept for any other copy are let go.
    Lane.shared.keepOnly(address);
    stall = Timer(current.kind == 'torrent' ? _torrentStalled : _stalled, () {
      if (!started && mounted) skipStream('It took too long to start');
    });
    // A slow start isn't waited out when a tested copy is faster (switchIfSlow).
    Timer(slowStart, () => switchIfSlow(run));
    // A new copy opens with no subtitle of ours in the player.
    inPlayer = null;
    // What was heard belongs to the copy it came from: another may be another cut.
    heardSound.clear();
    syncedId = null;
    beforeSync = null;
    nextSyncAt = _firstSync;
    syncNote = '';
    // A bigger first fill on a connection slower than the copy needs.
    final need = needOf(current, viewing.minutes, app.tester.of(current.url));
    await engineReady;
    if (run != loads || !mounted) return;
    await engine.firstFill(slow: Engine.slowFor(need, app.netSpeed.value));
    // The store sized for how it comes (engine.dart): in memory through the lane, which keeps
    // parts on disk itself. A live stream starts at its live edge, not a saved place.
    final info = StreamInfo.of(current);
    if (openIn == null) {
      openIn = startClock.elapsed;
      // The first frame drawn (once a player's), the moment a viewer feels the film start.
      unawaited(
        engine.video.waitUntilFirstFrameRendered.then((_) {
          if (!mounted || pictureIn != null) return;
          setState(() => pictureIn = startClock.elapsed);
          logStart();
        }),
      );
    }
    handedAddress = address;
    handedHeaders = headers;
    await engine.open(
      address,
      current.live ? Duration.zero : startAt,
      headers: headers,
      audio: current.audio,
      lane: throughLane,
      live: current.live,
      bytes: info.bytes,
      tenBit: info.tenBit,
      quickLook: !lookFully.contains(current.url) && quickLookFits(current, address),
    );
    handedOver = run;
    // Stills for the timeline, on a computer, from what's already on this device. None under
    // Data Saver.
    unawaited(preview?.dispose());
    preview =
        !Platform.isAndroid &&
            !Platform.isIOS &&
            !onTv &&
            !dataSaverNow() &&
            // A live stream has no stills to show.
            !current.live &&
            SeekPreview.fits(address)
        ? SeekPreview(address, headers)
        : null;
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
    final current = stream!;
    final watch = torrentWatch = TorrentWatch(opened: DateTime.now(), minutes: viewing.minutes);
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
          left: state.duration > Duration.zero ? state.duration - state.position : null,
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
  bool get elsewhereToGo => order.skip(at + 1).any((x) => !broken.contains(x.url));

  Future<void> onStarted() async {
    if (!mounted) return;
    stall?.cancel();
    lengthIn ??= startClock.elapsed;
    // From here the circle and the waits go by the film's time moving (checkStall).
    _lastMove = DateTime.now();
    stalled.value = false;
    onBuffering(false);
    unawaited(engine.resumed());
    startListening();
    unawaited(matchScreen());
    Future<void>.delayed(const Duration(seconds: 2), checkQuickLook);
    setState(() => started = true);
    keepingUp.started();
    health.pictured();
    healthOf = stream?.url;
    // Once the film is under way, this copy and the next few are tested beside it.
    Future<void>.delayed(const Duration(seconds: 5), () {
      if (mounted && started) unawaited(testAhead());
    });
    // On a computer: whether its graphics decoded this codec, for ranking 4K copies next time.
    if (Decoders.here == null && !Platform.isAndroid) {
      Future<void>.delayed(const Duration(seconds: 3), learnDecoding);
    }
    unawaited(findSkipTimes());
    // A place saved on a longer copy can be past this one's end.
    if (startAt >= player.state.duration) {
      startAt = Duration.zero;
      await player.seek(Duration.zero);
    }
    // C pressed before any subtitles were on offer: those that came meanwhile (or the file's own)
    // go on now. Otherwise the one in use, and the one C would turn on, made ready unseen.
    if (subtitlesAsked && chosen == null && subtitlesOnOffer) {
      toggleSubtitles();
    } else {
      restoreSubtitles();
      unawaited(primeSubtitles());
    }
    unawaited(showSecondSubtitles());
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
    if (opened != null) return null;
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
    if (!started || !prefs.get<bool>('skipButtons') || pip || widget.mini) {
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
  Offer? get skipShown => noSeek ? null : skips.shown(skips.skip);
  Offer? get nextShown => countdown != null ? null : skips.shown(skips.next);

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
  Duration? listIn, openIn, lengthIn, pictureIn;

  static String _ms(Duration? d) => d == null ? '-' : '${d.inMilliseconds} ms';

  String get startSummary =>
      '${_ms(pictureIn ?? lengthIn)} (list ${_ms(listIn)}, opening ${_ms(openIn)}, length '
      '${_ms(lengthIn)})';

  void logStart() => debugPrint(
    'watcher-start ${_ms(pictureIn)} to the first frame: list ${_ms(listIn)}, opening '
    '${_ms(openIn)}, length ${_ms(lengthIn)}, ${stream?.kind ?? '?'} from '
    '${Uri.tryParse(stream?.url ?? '')?.host ?? '?'}, ${throughLane ? 'through the lane' : 'direct'}',
  );

  // The length of the copy last played, saved with the place; how far in the place is goes by
  // it before the catalogue's running time, which can differ from a copy's by minutes.
  double? savedLength;

  double? get resumeFraction {
    if (startAt <= Duration.zero) return null;
    final s = startAt.inSeconds, length = savedLength, minutes = viewing.minutes ?? 0;
    if (length != null && length > s) return s / length;
    return minutes > 0 ? s / (minutes * 60) : null;
  }

  // On a TV, the screen switches to a rate that shows each of the film's frames a whole number
  // of times (24 fps at 24 Hz rather than 60), as the TV's own setting allows; given back as
  // the player closes or shrinks. Again for each copy and episode.
  Future<void> matchScreen() async {
    if (!Platform.isAndroid || !onTv || widget.mini) return;
    final fps =
        double.tryParse(await engine.read('container-fps')) ??
        double.tryParse(await engine.read('estimated-vf-fps')) ??
        0;
    if (fps > 0 && mounted) await AndroidHost.matchFrameRate(fps);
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

  static bool quickLookFits(s.Stream x, String address) {
    if (x.kind == 'hls' || x.kind == 'dash') return true;
    final path = (Uri.tryParse(x.url)?.path ?? '').toLowerCase();
    return RegExp(r'\.(ts|m2ts|mts|avi)$').hasMatch(path);
  }

  // A copy opened with the quick look that came with a picture and no sound (or the other way
  // round): the look was too short to find a track that starts later, so it opens again, from
  // here, with the full one. Once a copy.
  void checkQuickLook() {
    final current = stream;
    if (!mounted || current == null || !engine.lookedQuickly || lookFully.contains(current.url)) {
      return;
    }
    final tracks = player.state.tracks;
    bool real(String id) => id != 'auto' && id != 'no';
    final sound = tracks.audio.any((t) => real(t.id));
    final picture = tracks.video.any((t) => real(t.id));
    if (sound && picture) return;
    lookFully.add(current.url);
    debugPrint('watcher-start the quick look missed a track; opening again with the full one');
    reconnect();
  }

  void keepPlace() {
    final now = player.state.position;
    // A copy that can't skip ahead plays from the start: until it passes the place it was to
    // resume at, that place stays (a pause at 1:00 would otherwise save over 40:00).
    if (noSeek && now < startAt) return;
    if (now > Duration.zero) startAt = now;
  }

  // Gives up on this stream, keeping why for the list if nothing plays.
  void skipStream(String why) {
    keepPlace();
    final current = stream;
    tried.add((current?.name ?? 'A stream', why));
    if (current != null) {
      broken.add(current.url);
      // A copy remembered as good that didn't play this time isn't tried first again.
      GoodCopies.shared.failed(widget.slug, ep, current);
    }
    setState(() => at++);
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
  void switchIfSlow(int run) {
    final current = stream;
    if (!mounted || run != loads || started || current == null || !autoQuality) return;
    if (current.addon == 'This device' || s.streamKey(current.url) == params['pick']) return;
    if (leftSlow.length >= 2) return;
    final weighing = Weighing.here(widget.slug, ep, viewing: viewing);
    final others = [
      for (final x in order)
        if (x != current && !broken.contains(x.url) && answered[x.url] != false) x,
    ];
    final target = fasterStart(others, current, weighing, left: leftSlow);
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
        (last == null || DateTime.now().difference(last) > const Duration(minutes: 2))) {
      final a = await askHost(Uri.parse(current.url), current.headers);
      if (!mounted || stream != current) return;
      if (const [401, 403, 410].contains(a.status)) {
        final found = await s.findStreams(app.api, m, ep, again: true);
        if (!mounted || stream != current) return;
        final fresh = found.error ? null : s.sameFileIn(found.streams, current);
        if (fresh != null) {
          renewed[fresh.url] = DateTime.now();
          app.tester.forget([current.url, fresh.url]);
          checks.remove(fresh.url);
          setState(() => order = [...order.take(at), fresh, ...order.skip(at + 1)]);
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
    Decoders.decodedOnComputer(codec!, tenBit, used.isNotEmpty && used != 'no', prefs);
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
    );
  }

  // The copy Auto would start on: the sharpest the connection's speed carries, from the web
  // copies in the sound language wanted (and the same release as the episode before, when
  // there's one), that this device decodes. Null when the speed or the sizes aren't known yet.
  s.Stream? autoStart(List<s.Stream> ranked) {
    final speed = app.netSpeed.value, minutes = viewing.minutes;
    if (speed == null || speed <= 0 || minutes == null || minutes <= 0) return null;
    final wanted = viewing;
    final binge = params['binge'];
    var copies = [
      for (final x in ranked)
        if (x.kind != 'torrent' && x.addon != 'This device')
          if (StreamInfo.of(x) case final info
              when (decodes?.call(info) ?? true) && heardWell(info, wanted))
            (x, info),
    ];
    if (binge != null && copies.any((c) => c.$1.bingeGroup == binge)) {
      copies = copies.where((c) => c.$1.bingeGroup == binge).toList();
    }
    return bestFor(copies, speed, minutes, most: sharpest);
  }

  // A copy chosen by hand stays for this film: Auto is off until it's chosen again, or the next
  // film, which starts on Auto. The copy already playing, chosen again, stays as it is (kept
  // over Auto) rather than opening again.
  void choose(int i) {
    autoQuality = false;
    setState(() => tab = '');
    if (i == at && started && !broken.contains(stream?.url)) return;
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
    app.tester.forget(order.map((x) => x.url));
    _checkQueue.clear();
    setState(() {
      tried.clear();
      checks.clear();
      answer = null;
      order = const [];
      at = 0;
    });
    if (opened != null) return playOpened();
    unawaited(ask(again: true));
  }

  void save({bool finished = false}) {
    final d = player.state.duration.inMilliseconds / 1000;
    final t = finished ? d : player.state.position.inMilliseconds / 1000;
    // A stream that can't skip ahead plays from the start; the place already saved stays until
    // this one passes it.
    if (noSeek && !finished && t < startAt.inMilliseconds / 1000) return;
    final file = opened;
    if (started && file != null) return OpenedFiles.savePlace(prefs, file, t, d);
    if (started) {
      app.store.saveProgress(
        saveAs,
        t,
        d,
        next: following == null ? null : '${widget.slug}/$following',
      );
      // A copy that carries the film most of the way is tried first next time (best_copies.dart).
      final current = stream;
      if (current != null) GoodCopies.shared.played(widget.slug, ep, current, t, d);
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

  // Where the mouse last was over the player.
  Offset _lastHover = Offset.zero;

  void reveal() {
    if (!mounted) return;
    if (!shown) setState(() => shown = true);
    hide?.cancel();
    hide = Timer(_hideAfter, () {
      if (!mounted) return;
      // Paused, the menu open, or a button or finger still held (dragging the timeline or the
      // volume): the controls stay, and are looked at again a moment later. Giving up here left
      // them up for good after a pause ended by a key, the remote or the system's controls,
      // with the mouse still.
      if (!playing || tab.isNotEmpty || LastInput.held > 0) return reveal();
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
    // A sleep timer is for this sitting: closing the player ends it, and the brightness swiped
    // to.
    _sleepAt = null;
    _carriedLight = null;
    widget.mini ? MiniPlayer.shared.close() : widget.router.leavePlayer(back);
  }

  // Play or pause, however asked (Space, k, the button, a media key, the mini player). On "Next
  // episode starts in" or "Still watching?", that's the next episode: playing would start the
  // finished one again from the beginning.
  Future<void> togglePlay() async {
    if (countdown != null && nextHref != null) return playNextNow();
    await player.playOrPause();
  }

  void seekTo(Duration time) {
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
    // The lock screen and media controls show the new place, not the one before the jump.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (mounted) tellSystem();
    });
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
    prefs.set({'volume': level, 'muted': false}, soon: true);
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
      await AndroidHost.setPip(auto: playing, width: state.width ?? 16, height: state.height ?? 9);
      if (!await AndroidHost.enterPip()) flash('Picture in picture is off for Watcher');
      return;
    }
    await toggleSmallWindow();
  }

  // The whole Watcher window made small, with only the film, on top of other apps.
  Future<void> toggleSmallWindow() async {
    final next = !pip;
    if (next && windowHost.wayland) {
      flash('Wayland keeps the small window where it is, and may not keep it on top');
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
    await SystemChrome.setPreferredOrientations(AndroidHost.restingOrientations);
    await AndroidHost.setBrightness(-1);
  }

  // Back in the full window, the player's own again: a phone sideways and filling the screen as
  // a film opens, the brightness swiped to, and the system's small window on leaving the app.
  Future<void> screenForFull() async {
    if (!Platform.isAndroid || !mounted || widget.mini) return;
    followPlaying(playing);
    if (AndroidHost.restingOrientations.isNotEmpty) {
      await setFullscreen(true);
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
      if (!inside || tab.isNotEmpty || !_arrows.contains(e.logicalKey)) return false;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true) || typingInBox()) return false;
    focus.requestFocus();
    return onKey(focus, e) == KeyEventResult.handled;
  }

  static final _arrows = {
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
  };

  // The mini player has no keyboard of its own, so the page keeps it. Only on a Mac, whose media
  // keys reach no system controls, they still play and pause the film in the box.
  bool onMiniKey(KeyEvent e) {
    if (!widget.mini || !Platform.isMacOS || e is! KeyDownEvent || !mounted) return false;
    final key = e.logicalKey;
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
    final copy = loads;
    // Fetched already (as the film started), or being: that file, not a second fetch.
    final path = await subtitleFile(subtitle);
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
  bool retimedNow = false;
  bool syncing = false;
  // What the sync did last, for the menu.
  String syncNote = '';
  // The address and headers the player was given for the copy playing (through the lane, the
  // lane's), for hearing stretches ahead.
  String? handedAddress;
  Map<String, String> handedHeaders = const {};

  // Asked for with little of the film heard yet: four minutes of it heard ahead, from a fifth,
  // two, three and four fifths of the way in (not those already heard), where data doesn't cost
  // and the copy isn't a torrent (its helper would fetch those stretches first, ahead of the
  // film). Says it's listening meanwhile.
  Future<void> listenAhead(void Function(String) tell) async {
    final address = handedAddress, current = stream;
    final length = player.state.duration.inMilliseconds / 1000;
    if (address == null || current == null || current.kind == 'torrent' || length < 600) return;
    if (meteredNow() || dataSaverNow()) return;
    final starts = [
      for (final f in const [0.2, 0.4, 0.6, 0.8])
        if (heardSound.loudAt(length * f + 30) == null) length * f,
    ];
    if (starts.isEmpty) return;
    tell('Listening to ${starts.length} minutes of the film ahead…');
    await sampleAhead(heardSound, address, handedHeaders, starts);
  }

  void startListening() {
    listenTimer?.cancel();
    if (!engine.listening) return;
    listenTimer = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (!mounted || !playing || waitingSince != null) return;
      final at = player.state.position.inMilliseconds / 1000;
      final loud = await engine.loudness();
      if (loud != null) heardSound.add(at + meterLead, loud);
    });
  }

  static bool syncable(s.Subtitle x) => !x.id.startsWith('track:');

  void syncTick() {
    final c = chosen;
    if (syncing || c == null || !syncable(c) || syncedId == c.id) return;
    if (!prefs.get<bool>('syncSubtitles')) return;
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
    if (!syncable(current)) return tell('Subtitles inside the file are made for it already');
    if (!engine.listening) {
      return tell(
        prefs.surround == Surround.receiver
            ? 'The sound goes to the receiver untouched, so it can’t be listened to here'
            : 'This player can’t listen to the sound to sync by',
      );
    }
    if (syncing) return;
    setState(() {
      syncing = true;
      syncNote = 'Syncing…';
    });
    try {
      if (asked && heardSound.seconds < 180) await listenAhead(tell);
      if (!mounted) return;
      if (heardSound.seconds < 60) return tell('Listening. Ready after a minute of the film');
      final others = dataSaverNow()
          ? const <s.Subtitle>[]
          : [
              for (final g in groups)
                if (g.lang == current.lang)
                  ...g.items.where((x) => x.id != current.id && syncable(x)),
            ].take(5);
      final candidates = [current, ...others];
      final texts = <String?>[];
      for (final x in candidates) {
        texts.add(await _subtitleText(x));
        if (!mounted) return;
      }
      final loud = heardSound.copy();
      final fits = await Isolate.run(() {
        final speech = loud.speech();
        return [for (final text in texts) text == null ? null : subFitOf(cuesOf(text), speech)];
      });
      if (!mounted || chosen?.id != current.id) return;
      var best = 0;
      for (var i = 1; i < fits.length; i++) {
        if (!sure(fits[i])) continue;
        if (!sure(fits[best]) || fits[i]!.fit > fits[best]!.fit + (best == 0 ? 0.08 : 0)) {
          best = i;
        }
      }
      final fit = fits[best];
      if (!sure(fit)) return tell('Can’t tell yet. Listening on');
      // A delay that changes part way, where enough was heard apart to tell.
      final text = texts[best]!;
      final whole = fit!;
      final steps = await Isolate.run(() => stepsOf(cuesOf(text), loud.speech(), whole));
      if (!mounted || chosen?.id != current.id) return;
      await applySync(candidates[best], fit, text, steps: steps, asked: asked);
    } finally {
      if (mounted) setState(() => syncing = false);
    }
  }

  Future<String?> _subtitleText(s.Subtitle x) async {
    try {
      final path = await subtitleFile(x);
      if (path == null) return null;
      final u = Uri.tryParse(path);
      final bytes = await (u != null && u.isScheme('file') ? File.fromUri(u) : File(path))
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
  }) async {
    final before = (delay: prefs.delayOf(saveAs), subtitle: chosen!, retimed: retimedNow);
    if (x.id != chosen?.id) await pick(x);
    if (!mounted || chosen?.id != x.id) return;
    if (fit.ratio != 1.0 || steps != null) {
      // Made for another frame rate, or for a cut whose delay changes part way: its times moved
      // to this copy's, as a file of its own (a delay that changes is in the file itself).
      final ratio = steps?.ratio ?? fit.ratio;
      final folder = await getTemporaryDirectory();
      final kind = text.trimLeft().startsWith('WEBVTT') ? 'vtt' : 'srt';
      final file = File('${folder.path}/watcher-sub-synced-${s.streamKey(x.url)}.$kind');
      await file.writeAsString(
        steps == null
            ? retimed(text, ratio)
            : retimedBy(text, (c) {
                final at = c * ratio;
                return at + delayAt(steps.steps, at + steps.steps.first.delay);
              }),
      );
      if (!mounted || chosen?.id != x.id) return;
      await player.setSubtitleTrack(SubtitleTrack.uri(file.path, title: x.label, language: x.lang));
      retimedNow = true;
    }
    final delay = steps != null ? 0.0 : (fit.delay * 10).round() / 10;
    prefs.setDelay(saveAs, delay);
    await engine.set('sub-delay', '$delay');
    syncedId = x.id;
    beforeSync = before;
    final same = delay == before.delay && fit.ratio == 1.0 && x.id == before.subtitle.id;
    final moved = same
        ? 'already in time'
        : steps != null
        ? 'moved in ${steps.steps.length} parts, '
              '${steps.steps.map((p) => '${p.delay.toStringAsFixed(1)} s').join(', then ')}'
        : delay == 0
        ? 'moved'
        : 'moved ${delay.abs().toStringAsFixed(1)} s ${delay > 0 ? 'later' : 'earlier'}';
    final other = x.id != before.subtitle.id ? ', to another that fits better' : '';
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
      inPlayer = null;
      retimedNow = false;
      await pick(u.subtitle);
    }
    prefs.setDelay(saveAs, u.delay);
    await engine.set('sub-delay', '${u.delay}');
    if (!mounted) return;
    setState(() => syncNote = 'Sync undone');
    flash('Subtitles back as they were');
  }

  // The second subtitle language (prefs' subLang2), shown under the first, smaller: a track in
  // the file in it, or the first an add-on offers, added beside the film without taking the
  // first's place, as the player's secondary subtitle. Off clears it.
  Future<void> showSecondSubtitles() async {
    final lang = prefs.get<String>('subLang2');
    if (lang.isEmpty || !started) {
      await engine.set('secondary-sid', 'no');
      return;
    }
    final track = player.state.tracks.subtitle
        .where((t) => !t.uri && !t.data && sameLanguage(t.language ?? '', lang))
        .firstOrNull;
    if (track != null) return engine.set('secondary-sid', track.id);
    final sub = groups.where((g) => sameLanguage(g.lang, lang)).firstOrNull?.items.firstOrNull;
    if (sub == null) return;
    final path = await subtitleFile(sub);
    if (path == null || !mounted || prefs.get<String>('subLang2') != lang) return;
    try {
      await engine.native.command(['sub-add', path, 'auto', sub.label ?? lang, sub.lang]);
    } on Object {
      return;
    }
    // Its number among the tracks, found by its file.
    try {
      final list = jsonDecode(await engine.read('track-list')) as List;
      final added = list
          .cast<Map<String, dynamic>>()
          .where((t) => t['type'] == 'sub' && t['external-filename'] == path)
          .lastOrNull;
      if (added != null) await engine.set('secondary-sid', '${added['id']}');
    } on Object {
      // The engine didn't say: only the first language shows.
    }
  }

  // The subtitle C would turn on, put in the player ahead and not drawn (see [inPlayer]), so C
  // only starts drawing it: no download then, no reading of the film again, and the line being
  // spoken shows at once, as the player already has it. An add-on's file is fetched for it (a
  // small one), except under Data Saver, where C fetches it. A track inside the file is left to
  // the player's own choice as the file opens (Engine's slang): one chosen now would make it
  // read the film again.
  Future<void> primeSubtitles() async {
    if (!mounted || !started || chosen != null) return;
    final likely = s.subtitlesToTurnOn(groups, prefs.get<String>('subLang'));
    if (likely == null || inPlayer?.id == likely.id || likely.id.startsWith('track:')) return;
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
    if (!mounted || path == null || chosen != null || inPlayer != null || copy != loads) return;
    inPlayer = likely;
    await player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: likely.label, language: likely.lang),
    );
  }

  bool get subtitlesOnOffer => s.subtitlesToTurnOn(groups, prefs.get<String>('subLang')) != null;

  // The subtitle [primeSubtitles] is putting in the player.
  String? _priming;

  // Each add-on subtitle's file on this device, fetched once for the film (by id): C, the
  // language put back at the start, another copy, the second language and the syncer all use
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
  // the film will show (the one in use, or the one C turns on) and the second language's are
  // fetched, so they show with the first line rather than a moment after the film starts. Not
  // under Data Saver unless subtitles are on (then they're needed anyway).
  void fetchSubtitlesAhead() {
    if (dataSaverNow() && !prefs.get<bool>('subtitles')) return;
    final likely = chosen ?? s.subtitlesToTurnOn(groups, prefs.get<String>('subLang'));
    final second = prefs.get<String>('subLang2');
    final also = second.isEmpty
        ? null
        : groups.where((g) => sameLanguage(g.lang, second)).firstOrNull?.items.firstOrNull;
    for (final x in [likely, also].nonNulls) {
      if (!x.id.startsWith('track:')) unawaited(subtitleFile(x));
    }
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
    final first = s.subtitlesToTurnOn(groups, prefs.get<String>('subLang'));
    if (first == null) {
      subtitlesAsked = true;
      return flash('No subtitles yet. They’ll go on if some arrive');
    }
    subtitlesAsked = false;
    final name = first.lang == 'file' || first.lang == 'own'
        ? first.label
        : s.languageName(first.lang);
    flash(name == null || name.isEmpty ? 'Subtitles on' : 'Subtitles on, $name');
    unawaited(pick(first));
  }

  // C was pressed before any subtitles were on offer.
  bool subtitlesAsked = false;

  void addOwnSubtitle(String path, String name) {
    final entry = s.Subtitle(id: 'own-$name', url: path, lang: 'own', label: name, release: name);
    setState(() => own.insert(0, entry));
    unawaited(pick(entry));
  }

  Future<void> screenshot() async {
    final bytes = await player.screenshot(format: 'image/png');
    if (!mounted) return;
    if (bytes == null) return flash('Nothing to save yet');
    final folder = await getDownloadsDirectory() ?? await getTemporaryDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    await File('${folder.path}/watcher-still-$stamp.png').writeAsBytes(bytes);
    if (mounted) flash('Saved to ${folder.path}');
  }

  // When the sleep timer set last runs out, for the whole app: the next episode keeps counting
  // down to the same moment rather than losing it.
  static DateTime? _sleepAt;
  static int _sleepChosen = 0;

  void setSleep(int minutes) {
    _sleepAt = minutes > 0 ? DateTime.now().add(Duration(minutes: minutes)) : null;
    _sleepChosen = minutes;
    followSleep();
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
    sleepTimer = Timer(left, () {
      _sleepAt = null;
      if (!mounted) return;
      unawaited(player.pause());
      setState(() => sleep = 0);
      flash('Sleep timer: paused');
    });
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
    noteViewer();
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
    // Windows' media controls hear the media keys themselves; acting here too would do each
    // press twice.
    if (SystemMedia.shared.takesMediaKeys && _mediaKeys.contains(key)) {
      return KeyEventResult.handled;
    }
    reveal();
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
        : prefs.get<int>('skip');
    final speed = prefs.number('speed');
    if (key == LogicalKeyboardKey.f11 ||
        (keys.isAltPressed &&
            (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter))) {
      // F11 and Alt+Enter, as in other players, besides f.
      unawaited(toggleFullscreen());
    } else if (key == LogicalKeyboardKey.arrowLeft) {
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
    } else if (key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.gameButtonRight1) {
      skipBy(by);
    } else if (key == LogicalKeyboardKey.mediaRewind || key == LogicalKeyboardKey.gameButtonLeft1) {
      skipBy(-by);
    } else if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA) {
      // A remote's OK, or Enter, takes the button on screen; with none, it plays or pauses. On
      // "Next episode starts in" or "Still watching?", that's the next episode: playing would
      // start the finished one again from the beginning.
      if (countdown != null && nextHref != null) {
        playNextNow();
      } else if (skipShown != null) {
        skipPart();
      } else if (nextShown != null) {
        goNext();
      } else {
        unawaited(togglePlay());
      }
    } else if (key == LogicalKeyboardKey.gameButtonX) {
      unawaited(togglePlay());
    } else if (key == LogicalKeyboardKey.mediaTrackNext || key == LogicalKeyboardKey.channelUp) {
      toEpisode(true);
    } else if (key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.channelDown) {
      toEpisode(false);
    } else if (key == LogicalKeyboardKey.closedCaptionToggle) {
      toggleSubtitles();
    } else if (key == LogicalKeyboardKey.mediaAudioTrack) {
      nextSound();
    } else if (key == LogicalKeyboardKey.info) {
      flash(
        [
          if (heading.isNotEmpty) heading,
          if (ep != null) s.episodeLabel(ep!),
          '${formatClock(player.state.position.inSeconds)} of '
              '${formatClock(player.state.duration.inSeconds)}',
        ].nonNulls.join(', '),
      );
    } else if (key == LogicalKeyboardKey.gameButtonStart ||
        key == LogicalKeyboardKey.contextMenu ||
        (onTv && key == LogicalKeyboardKey.arrowUp)) {
      // A TV's Up, Menu or a controller's Start: the player's menu, worked with the arrows.
      setState(() => tab = tab.isEmpty ? 'main' : '');
    } else if (onTv && key == LogicalKeyboardKey.arrowDown) {
      // Down on a TV shows the time and the controls; the TV keeps its own volume.
      flash(formatClock(player.state.position.inSeconds));
    } else if (key == LogicalKeyboardKey.arrowUp) {
      nudgeVolume(0.05);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      nudgeVolume(-0.05);
    } else if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.gameButtonB) {
      // A step back: out of "Next episode starts in" (staying), out of the menu, out of
      // fullscreen or the small window, then the film.
      if (countdown != null) {
        stayHere();
      } else if (tab.isNotEmpty) {
        setState(() => tab = menuParent[tab] ?? '');
      } else if (fullscreen || pip) {
        unawaited(toggleFullscreen());
      } else {
        leave();
      }
    } else {
      // Ctrl, Cmd or Alt with a letter is the system's or the window's (Ctrl+C, Cmd+W), not the
      // letter's own shortcut.
      final k = HardwareKeyboard.instance;
      if (k.isControlPressed || k.isMetaPressed || k.isAltPressed) return KeyEventResult.ignored;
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
          if (nextHref != null) goEpisode(nextHref!);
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

  // The remote's Audio key: the next sound track, named as it changes.
  void nextSound() {
    final tracks = audioTracks;
    if (tracks.length < 2) return flash('This stream has one sound track');
    final now = player.state.track.audio;
    final at = tracks.indexWhere((t) => t.id == now.id);
    final next = tracks[(at + 1) % tracks.length];
    player.setAudioTrack(next);
    if (next.language != null) prefs.set({'audioLang': next.language});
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
    appClosing.removeListener(closingApp);
    save();
    feedHealth();
    prefs.flush();
    unawaited(app.flushSync());
    healthRead.dispose();
    stallTimer?.cancel();
    stalled.dispose();
    Lane.shared.release();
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
      if (onTv && !widget.mini) unawaited(AndroidHost.clearFrameRate());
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
    // Back upright outside the player; the next episode's player is already open when this one
    // closes, so it keeps the screen free, and the window fullscreen or small as it was. A film
    // in the mini player wants the window and the screen as the pages have them, so a player
    // closing while one is in the box (the next episode there, or the box closed) leaves them so
    // too; and one in the box closing as another film opens in full leaves them to that one.
    final stillWatching = widget.router.path.startsWith('/watch/');
    _open--;
    if (!widget.mini) _full--;
    app.playersOpen.value = _open;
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
      if (AndroidHost.onVolumeKey == onVolumeKey) AndroidHost.onVolumeKey = null;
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
        await SystemChrome.setPreferredOrientations(AndroidHost.restingOrientations);
      }
    }());
    focus.dispose();
    unawaited(preview?.dispose());
    // An opened file is let go once the engine has stopped reading it.
    final file = opened;
    unawaited(engine.dispose().whenComplete(() => file == null ? null : OpenedFiles.close(file)));
    super.dispose();
  }

  // The film's picture keeps its place as the player moves into the mini player and back, so the
  // video isn't set up again.
  final pictureKey = GlobalKey();

  Widget picture(Size size) => KeyedSubtree(
    key: pictureKey,
    child: ListenableBuilder(
      listenable: prefs,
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
                builder: (_, _) => _Subtitles(page: this, size: area, small: true),
              ),
              // "Next episode starts in" and "Still watching?" in the box too, small.
              if (countdown != null && nextHref != null) _MiniUpNext(page: this),
            ],
          ),
          progress: StreamBuilder<Duration>(
            stream: player.stream.position,
            builder: (_, _) {
              final state = player.state;
              final total = state.duration.inMilliseconds;
              return MiniProgress(part: total == 0 ? 0 : state.position.inMilliseconds / total);
            },
          ),
          playing: playing,
          loading: (!started && !failed) || held,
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
      return widget.mini ? const SizedBox.shrink() : NotFoundPage(router: widget.router);
    }
    // However it came to nothing playing (no copies, none answering, no connection), the viewer
    // goes back with a line saying so.
    if (failed && !gaveUp) WidgetsBinding.instance.addPostFrameCallback((_) => giveUp());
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
        if (mounted && tab.isEmpty && !focus.hasFocus && !typingInBox()) focus.requestFocus();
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
          noteViewer();
          reveal();
        },
        child: Listener(
          onPointerSignal: onWheel,
          onPointerDown: (_) => noteViewer(),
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
                      child: _TopBar(page: this, title: heading, sub: sub),
                    ),
                    Positioned(left: 0, right: 0, bottom: 0, child: _BottomBar(page: this)),
                  ],
                ],
                if (!started && !failed) const Center(child: _Loading()),
                ValueListenableBuilder<bool>(
                  valueListenable: stalled,
                  builder: (_, held, _) =>
                      held ? const Center(child: _Loading()) : const SizedBox.shrink(),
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
                // Keyed, and kept while the small window, or the menu on a phone, hides it, so the
                // controls coming and going above it in this list don't make the buttons anew.
                // Off a phone they move beside the menu while it's open.
                if (skipShown != null || nextShown != null)
                  Positioned.fill(
                    key: const ValueKey('skips'),
                    child: Visibility(
                      visible: !pip && (tab.isEmpty || !phoneLayout(MediaQuery.sizeOf(context))),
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
  const _Subtitles({required this.page, required this.size, this.small = false});

  final WatchPageState page;
  final Size size;
  // In the mini player: small, but still big enough to read.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final p = page.prefs;
    final color = Color(int.parse('ff${p.get<String>('subColor')}', radix: 16));
    final back = _subtitleBacks[p.get<String>('subBack')];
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
          // The second language's line, under the first and smaller.
          final second = lines.length > 1 ? lines[1] : '';
          if ((first.isEmpty && second.isEmpty) || page.chosen == null) {
            return const SizedBox.shrink();
          }
          TextStyle look(double size) =>
              textStyle(size: size, weight: 500, color: color, height: 1.3).copyWith(
                backgroundColor: back,
                shadows: back == null ? const [Shadow(blurRadius: 4, color: Tone.screen)] : null,
              );
          return Align(
            alignment: Alignment(0, p.number('subLine') / 50 - 1),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: small ? Space.s2 : Space.s10),
              child: Text.rich(
                TextSpan(
                  children: [
                    if (first.isNotEmpty) TextSpan(text: first, style: look(fontSize)),
                    if (first.isNotEmpty && second.isNotEmpty) const TextSpan(text: '\n'),
                    if (second.isNotEmpty)
                      TextSpan(
                        text: second,
                        style: look(fontSize * 0.8).copyWith(color: color.withValues(alpha: 0.85)),
                      ),
                  ],
                ),
                textAlign: TextAlign.center,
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
    final phone = phoneLayout(MediaQuery.sizeOf(context));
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
                            '${back ? 'Back' : 'Forward'} ${page.prefs.get<num>('skip')} seconds',
                        onTap: () =>
                            page.skipBy((back ? -1 : 1) * page.prefs.get<num>('skip').toInt()),
                        child: _SkipIcon(by: page.prefs.get<num>('skip').toInt(), back: back),
                      ),
                  ],
                  if (fit.next)
                    _Tool(
                      icon: Icons.skip_next,
                      label: 'Next episode',
                      onTap: () => page.goEpisode(page.nextHref!),
                    ),
                  if (fit.sound) _Sound(page: page, phone: phone, slider: fit.slider),
                  const SizedBox(width: Space.s2),
                  Expanded(child: narrow ? const SizedBox.shrink() : _Times(page: page)),
                  // Audio is also in the settings menu.
                  if (fit.audio)
                    _Tool(
                      icon: Icons.graphic_eq,
                      label: 'Audio track',
                      on: tab == 'audio',
                      onTap: () => menu('audio', tab == 'audio'),
                    ),
                  if (fit.aspect)
                    _Tool(
                      icon: Icons.aspect_ratio,
                      label:
                          'Aspect ratio: ${page.frameAt < 0 ? 'Custom' : WatchPageState.frames[page.frameAt].$1}',
                      on: page.frameAt > 0,
                      onTap: page.cycleFrame,
                    ),
                  if (fit.subtitles)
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
                  if (fit.pip)
                    _Tool(
                      icon: Icons.picture_in_picture_alt_outlined,
                      // A TV keeps the system's own small window.
                      label: onTv ? 'Picture in picture' : 'Mini player',
                      onTap: page.togglePip,
                    ),
                  if (!page.phoneHeld)
                    _Tool(
                      icon: page.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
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
    final loaded = ahead >= 90 ? '${(ahead / 60).round()} min loaded' : '${ahead.round()} s loaded';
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

  // Redrawn at each reading (readHealth), not with the film's place, which stands still while
  // it's paused or stopped to load.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: page.healthRead,
    builder: (_, _) {
      if (!page.started || page.loadedAhead <= 0) return const SizedBox.shrink();
      final light = page.stream?.addon == 'This device' ? null : _lights[page.health.light];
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
                style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.2),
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
                    decoration: BoxDecoration(color: light.$1, shape: BoxShape.circle),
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
// the speaker mutes. With no room in the row for the slider ([slider] 0), a tap mutes.
class _Sound extends StatefulWidget {
  const _Sound({required this.page, required this.phone, this.slider = sliderWidth});

  final WatchPageState page;
  final bool phone;
  final double slider;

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
              if (touch && widget.slider > 0)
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
                width: open && (touch || !widget.phone) ? widget.slider : 0,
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

  // A still from the film over the time, where the point is in what's already loaded.
  Widget? still(PlayerState state, double at, double width) {
    final preview = widget.page.preview;
    if (preview == null) return null;
    final time = state.duration * at;
    final loaded = time <= state.buffer && time >= state.position - const Duration(minutes: 5);
    if (!loaded) return null;
    preview.want(time);
    return Positioned(
      left: (hover! - 80).clamp(0, width - 160),
      top: -30 - 96,
      child: ValueListenableBuilder(
        valueListenable: preview.shown,
        builder: (_, shown, _) {
          if (shown == null || (shown.at - time).abs() > const Duration(seconds: 20)) {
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
                              ?still(state, (hover! / width).clamp(0.0, 1.0), width),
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
                    child: ColoredBox(color: Tone.print.withValues(alpha: 0.16)),
                  );
                },
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(Space.s3 * k, Space.s2 * k, Space.s4 * k, Space.s2 * k),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 20 * k, color: Tone.print),
                  SizedBox(width: Space.s2 * k),
                  Text(label, style: textStyle(size: TypeSize.fs15 * k, weight: 600, height: 1.2)),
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
                page.askStill ? 'Still watching?' : 'Next episode in ${page.countdown}',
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
                  LinkButton(label: page.askStill ? 'Stop' : 'Stay', onTap: page.stayHere),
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
            LinkButton(label: page.askStill ? 'Stop here' : 'Stay here', onTap: page.stayHere),
          ],
        ),
      ],
    ),
  );
}
