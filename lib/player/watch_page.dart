// The player, as src/pages/WatchStream.jsx. The address holds only the title, episode and
// choice, so opening it again asks the add-ons again.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max, min;
import 'dart:typed_data';

import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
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
import '../shell/note.dart' show noteText;
import '../shell/controls_page.dart';
import '../shell/portrait.dart';
import '../shell/router.dart';
import '../shell/window_bar.dart';
import '../title/title_page.dart' show NotFoundPage, formatClock;
import 'audio.dart';
import 'best_copies.dart' show GoodCopies, Weighing, fasterStart, slowStart;
import 'bottom_tools.dart';
import 'decoders.dart';
import 'engine.dart';
import 'fast_lane.dart' show FastLane;
import 'health.dart';
import 'intro_finder.dart';
import 'intro_prints.dart';
import 'lane_worker.dart';
import 'menu_parts.dart' show MenuHead;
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
// The controls go this long after the last move: longer on a TV, read from across the room.
const _hideAfter = Duration(seconds: 3);
const _hideAfterTv = Duration(milliseconds: 4500);
const _upNextSeconds = 10;
const _noticeFor = Duration(seconds: 5);
const _osdFor = Duration(milliseconds: 1200);
const _subtitleBacks = {'none': null, 'soft': Color.fromRGBO(0, 0, 0, 0.55), 'solid': Tone.screen};
const _swipeSeconds = 90; // a swipe across the whole picture
const _dragStart = 16.0; // how far a finger moves before a drag counts
const _zoomLeast = zoomLeast;
const _zoomMost = zoomMost;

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

class WatchPageState extends State<WatchPage> implements LivePlayer {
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
  // Each "Try again" starts a new attempt: checks and lists from the one before that come back
  // late are let go, rather than ruling out a copy the new attempt is opening.
  int attempt = 0;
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
    final still =
        playing &&
        !player.state.completed &&
        now.difference(_lastMove) > const Duration(milliseconds: 600);
    // The copy before, still playing while another opens, stopped too: the viewer is waiting
    // now, so the circle shows (loadingShown). Not counted as a wait of the copy opening.
    final waitingOnOld = oldPlaying && still;
    if (waitingOnOld != oldHeld) setState(() => oldHeld = waitingOnOld);
    final held = started && still;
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
      // New copies now and then (an add-on that was slow at the start, a new upload), but only
      // while the film is having trouble: one playing well needs none.
      if (autoQuality &&
          (since != null || waits.isNotEmpty) &&
          now.difference(lastAsked) >= const Duration(minutes: 15)) {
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
    final tries = attempt;
    try {
      final found = await s.findStreams(app.api, m, ep, again: true);
      if (!mounted || found.error || tries != attempt) return;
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
    // The copy it moves from: another switch meanwhile (a rescue, a copy chosen by hand) has
    // decided already.
    final from = stream;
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
          stream != from ||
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
  // Where data costs (mobile data, a phone's hotspot, Data Saver), a sixth of that.
  int testBudget = (meteredNow() ? 4 : 24) * 1024 * 1024;

  // One round of tests at a time: each spends what's left of the budget before the one before
  // has taken off its own.
  bool testingAhead = false;

  Future<void> testAhead() async {
    if (testingAhead || !started || testBudget < 256 * 1024 || app.offline.value) return;
    testingAhead = true;
    try {
      await _testAhead();
    } finally {
      testingAhead = false;
    }
  }

  Future<void> _testAhead() async {
    final minutes = viewing.minutes;
    final next = [
      for (final x in order.skip(at))
        if (!broken.contains(x.url) && x.addon != 'This device') x,
    ];
    final spent = await app.tester.ahead(
      next,
      budget: testBudget,
      need: (x) => needOf(x, minutes, app.tester.of(x.url)),
      viewing: viewing,
      // Beside the film: speeds are floors, and the copy playing is judged by how it arrives.
      alongside: true,
      playing: stream?.url,
      playingSpeed: arriving,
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
  // The title the last player opened was for, so the next episode of a series keeps its shape.
  static String? _lastSlug;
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
          content: noteText(
            Text(
              opened != null
                  ? 'This file wouldn’t play.'
                  : offline
                  ? 'Couldn’t reach Watcher to find this. Check your connection and try again.'
                  : link != null
                  ? 'This plays only on its own site.'
                  : 'This isn’t available to watch right now. Try again later.',
              style: textStyle(size: TypeSize.fs15, height: 1.3),
            ),
            action: offline || link == null ? null : 'Open in browser',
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

  // The subtitle tracks in the film's own file. mpv lists the subtitles added beside it (an
  // add-on's, the second language's, a synced file) among them, and media_kit doesn't tell them
  // apart, so those are left out by mpv's own word ([addedTracks]).
  Iterable<SubtitleTrack> get fileTracks => player.state.tracks.subtitle.where(
    (t) => t.id != 'auto' && t.id != 'no' && !t.uri && !t.data && !addedTracks.contains(t.id),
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
        if (t is Map && t['type'] == 'sub' && t['external'] == true) '${t['id']}',
    };
    if (added.length == addedTracks.length && added.containsAll(addedTracks)) return;
    setState(() => addedTracks = added);
  }

  List<s.Subtitle> get embedded => [
    for (final t in fileTracks)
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
          subtitle: ep != null ? s.episodeLabel(ep!) : (m?.year != null ? '${m!.year}' : ''),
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
        skipBy(skipSeconds);
      case MediaKey.rewind:
        skipBy(-skipSeconds);
      case MediaKey.seek:
        if (c.position != null) seekTo(c.position!);
    }
  }

  // The newest player open answers the system; the one closing behind it doesn't. Kept as a list,
  // so when the newest closes first (a full player that failed, over one in the mini player), the
  // one left answers again.
  static final _players = <WatchPageState>[];
  bool get newest => _players.isNotEmpty && identical(_players.last, this);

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
    subs.addAll([
      player.stream.playing.listen((v) {
        if (!mounted) return;
        // Going on from a pause: the time is given a moment to move before it counts as held.
        if (v) _lastMove = DateTime.now();
        setState(() => playing = v);
        tellSystem();
        if (Platform.isAndroid) followPlaying(v);
        if (v) {
          handedOff = false;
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
      // Only once this copy is the engine's: until then a length is the copy before's, still
      // playing during a switch (a live or HLS one, whose length grows).
      player.stream.duration.listen((d) {
        if (d > Duration.zero && !started && handedOver == loads && answer != null) onStarted();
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
      player.stream.height.listen((_) {
        if (!mounted) return;
        unawaited(applyEnhance());
        fitPhone();
      }),
      player.stream.tracks.listen((_) async {
        if (!mounted) return;
        setState(() {});
        await readAddedTracks();
        if (!mounted) return;
        // The file's own subtitles are known now: C pressed before there were any goes on.
        if (started && chosen == null && subtitlesAsked && subtitlesOnOffer) toggleSubtitles();
      }),
      // Before the film starts, media_kit's own word on it; once it plays, [checkStall]'s.
      player.stream.buffering.listen((b) {
        if (!started) onBuffering(b);
      }),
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
      if (Live.shared.steered && ticks % 3 == 0) tellLive();
      unawaited(followDevice());
      followSkips();
      followSleepEnd();
      health.tick(playing: playing);
      // The speed keeps being measured only while the quality list shows it.
      if (tab != 'stream') app.netSpeed.stopTesting(this);
    });
    BackSteps.add(onBack);
    // Each film starts on the shape that suits this screen; a fit, ratio or zoom chosen by hand
    // is for one film, and the episodes played on from it, as the brightness swiped to is: the
    // next episode opens while the one before is still open.
    final binge = ep != null && _open > 0 && _lastSlug == widget.slug;
    _lastSlug = widget.slug;
    // The speed too: chosen for this title.
    if (!binge &&
        (prefs.get<String>('fit') != 'auto' ||
            prefs.get<String>('aspect').isNotEmpty ||
            prefs.number('zoom') != 1 ||
            prefs.number('speed') != 1)) {
      prefs.set({'fit': 'auto', 'aspect': '', 'zoom': 1.0, 'speed': 1.0});
    }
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
    // A controller: its right stick sets a computer's volume, and while the film plays it only
    // vibrates for what was meant (input/rumble.dart).
    Controllers.shared.rightStick.addListener(onStick);
    Controllers.shared.filmPlaying = filmPlaying;
    // A computer set to open films in fullscreen (Settings > Watching).
    if (!Platform.isAndroid &&
        !Platform.isIOS &&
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
    }
    // Android 7 and before: quieter while another app's short sound plays (a notification,
    // directions), as Android 8 on does by itself.
    SystemMedia.shared.ducked.addListener(onDucked);
    // The newest player answers another device that steers this one, and follows the room.
    if (opened == null) {
      Live.shared.player = this;
      Live.shared.room.addListener(onRoom);
      subs.add(Live.shared.reactions.stream.listen(onReaction));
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
    // Touch locked, Back unlocks rather than closing the film (TouchLock does it first; this is
    // for while it isn't up, as in the system's small window).
    if (touchLocked) {
      lockTouch(false);
      return true;
    }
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
  // With "Keep playing sound with the screen off", the sound carries on and only the picture is
  // let go, until Watcher is back on screen (onShown).
  void onHidden() {
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      final now = WidgetsBinding.instance.lifecycleState;
      if (!mounted || androidPip || now == AppLifecycleState.resumed) return;
      if (BackgroundSound.offered && prefs.get<bool>('keepSound') && playing) {
        unawaited(hiddenPicture.hide());
      } else {
        unawaited(player.pause());
      }
    });
  }

  late final hiddenPicture = HiddenPicture(engine.read, engine.set);

  void onShown() => unawaited(hiddenPicture.show());

  // Touch, as on the site: a tap shows or hides the controls, a double tap on either side skips,
  // a sideways swipe seeks, and an upright one sets the volume (right) or brightness (left).
  void onTouchTap() {
    if (tab.isNotEmpty) return setState(() => tab = '');
    // A tap on the same side soon after a double tap there skips on, adding up.
    final run = tapRun, width = context.size?.width ?? 0;
    if (run != null && width > 0) {
      final part = tapAt / width;
      if (run.forward ? part > 2 / 3 : part < 1 / 3) return tapSkip(run.forward);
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
    final total = (going ? run.total : 0) + skipSeconds;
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
    if (prefs.number('speed') >= 2 && started && playing) return flash('Already at 2× or faster');
    final current = stream;
    if (!started || !playing || noSeek || current == null || current.live) return;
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
  // smaller. A second finger landing starts a new gesture, so each kind starts afresh.
  void onDragStart(ScaleStartDetails e) {
    // From the screen's edges, a swipe is the system's (the notification shade, going back), not
    // brightness or volume.
    final size = context.size;
    final edges = MediaQuery.systemGestureInsetsOf(context);
    final at = e.localFocalPoint;
    if (size != null &&
        (at.dy < max(24.0, edges.top) ||
            at.dy > size.height - max(24.0, edges.bottom) ||
            at.dx < max(16.0, edges.left) ||
            at.dx > size.width - max(16.0, edges.right))) {
      dragFrom = null;
      return;
    }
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
        showGhost(dragTo!, Duration(milliseconds: ((to - dragBase) * 1000).round()));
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
  void restoreSubtitles() {
    final language = subtitlesOn ? prefs.get<String>('subLang') : '';
    var wanted = chosen;
    if (wanted != null && wanted.id.startsWith('track:') && chosenIn != stream?.url) {
      wanted = fileTrackIn(language, full: true);
      setState(() => chosen = null);
    }
    var standing = false;
    if (wanted == null && language.isNotEmpty) {
      wanted =
          fileTrackIn(language, full: true) ??
          groups.where((g) => sameLanguage(g.lang, language)).firstOrNull?.items.firstOrNull;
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
        .where((t) => sameLanguage(t.language ?? '', language) && (!full || wholeTextTrack(t)))
        .firstOrNull;
    return same == null ? null : embedded.where((e) => e.id == 'track:${same.id}').firstOrNull;
  }

  // The subtitle C turns on, as the film's start would put it back: a track in the file in the
  // language last chosen with every line as text first, as it's made for this copy, then
  // streams.dart's choice.
  s.Subtitle? get toTurnOn {
    final language = prefs.get<String>('subLang');
    return fileTrackIn(language, full: true) ?? s.subtitlesToTurnOn(groups, language);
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
      !RegExp(r'\b(forced|signs?|songs?)\b', caseSensitive: false).hasMatch(t.title ?? '');

  // The player draws subtitles from their text; mpv draws them itself only for a picture
  // subtitle, which has none.
  Future<void> mpvDrawsSubtitles(bool on) => engine.set('sub-visibility', on ? 'yes' : 'no');

  // The switch beside Subtitles. On brings back the language last chosen (English at first), or
  // the first language there is when that one isn't offered.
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
    final tries = attempt;
    // The add-ons' subtitles are asked for beside the list, which doesn't wait for them.
    final subtitles = findSubtitles(app.api, m, ep);
    // A list asked for ahead (streams_ahead.dart), when there's one still fresh.
    final ahead = early ?? (again ? null : StreamsAhead.take(m.slug, ep));
    final wasAhead = early != null ? earlyAhead : ahead != null;
    var found = ahead == null ? await s.findStreams(app.api, m, ep, again: again) : await ahead;
    if (wasAhead && found.error) found = await s.findStreams(app.api, m, ep);
    if (!mounted || tries != attempt) return;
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
    if (!mounted || tries != attempt) return;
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
    if (!mounted || tries != attempt) return;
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
        if (!started) return;
        // The second language may be one only the add-ons offer.
        unawaited(showSecondSubtitles());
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
    final tries = attempt;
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
        if (alive == null || !mounted || tries != attempt) return;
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
    final tries = attempt;
    for (final stream in order) {
      if (checks.containsKey(stream.url)) continue;
      final done = Completer<bool?>();
      final check = checks[stream.url] = done.future;
      _checkQueue.add((stream, done));
      unawaited(
        check.then((alive) {
          if (!mounted || tries != attempt) return;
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

  // One check at a time on a debrid account (tester.dart's nextCheck): the service counts every
  // connection to it, the film's own too, and bans an account that opens too many. The checks go
  // through the fast lane, which counts them with the films' connections (FastLane.check).
  void _nextChecks() {
    while (_checking < _checksAtOnce) {
      final i = nextCheck([for (final j in _checkQueue) j.$1.url], _checkingOn);
      if (i == null) return;
      _runCheck(_checkQueue.removeAt(i));
    }
  }

  // Checks under way on each debrid account, or address whose links' landing isn't known yet.
  final _checkingOn = <String, int>{};

  void _runCheck((s.Stream, Completer<bool?>) job) {
    _checking++;
    final account = checkKey(job.$1.url);
    if (account != null) _checkingOn[account] = (_checkingOn[account] ?? 0) + 1;
    unawaited(
      checkOne(job.$1)
          .then(job.$2.complete, onError: (Object _) => job.$2.complete(null))
          .whenComplete(() {
            _checking--;
            if (account != null) _checkingOn[account] = _checkingOn[account]! - 1;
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
    ask: (uri, headers, limit) => Lane.shared.check(uri.toString(), headers, limit: limit),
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
    // A copy taking over from one that played: that one plays on while this one opens.
    final switching = playedOnce, wasNoSeek = noSeek;
    switchingCopy = switching;
    // Waiting on the copy before says nothing about this one; how it played goes to its host.
    waitingSince = null;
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
      if (run != loads || !mounted) {
        // Opened for a load no longer wanted: the helper stops fetching and sharing it, unless
        // the copy wanted now is this same torrent (its own load has it).
        if (opened != null && helper != null && (!mounted || stream?.url != current.url)) {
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
    // A Wi-Fi that costs data (a phone's hotspot, one Android calls metered) counts as mobile data.
    Lane.shared.follow(
      Listenable.merge([app.downloads, prefs, dataSaverOn, network]),
      () => laneRules(
        wifi: app.downloads.onWifi && !meteredNow(),
        mobileFull: prefs.get<bool>('mobileFull') && !dataSaverNow(),
        // Always, where it's at full speed: not on mobile data unless chosen, nor Data Saver.
        loadPaused: true,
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
          // The screen's height, no more than 720p under Data Saver.
          height: viewing.screen,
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
    // A new copy opens with no subtitle of ours in the player, and mpv draws none of its own
    // until a picture subtitle is chosen in it ([pick]): left on after one, mpv drew the next
    // copy's default track while the menu said Off.
    inPlayer = null;
    addedTracks = const {};
    unawaited(mpvDrawsSubtitles(false));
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
    // Mid-film, the place is read again now, as the copy before played on (and may have been
    // skipped about) while this one opened, rather than the place it had as the switch began.
    // One that couldn't skip ahead keeps the later place.
    if (switching && !current.live) {
      final now = player.state.position;
      if (now > Duration.zero && (!wasNoSeek || now > startAt)) startAt = now;
    }
    handedAddress = address;
    handedHeaders = headers;
    await engine.open(
      address,
      current.live ? Duration.zero : startAt,
      // Mid-film, to the exact moment: the keyframe before it would show seconds again.
      exact: switching,
      headers: headers,
      audio: current.audio,
      lane: throughLane,
      live: current.live,
      bytes: info.bytes,
      tenBit: info.tenBit,
      quickLook: !lookFully.contains(current.url) && quickLookFits(current, address),
      // Another copy asked for meanwhile (a quick skip): this one isn't opened after all.
      still: () => run == loads && mounted,
      handing: () => handedOver = run,
    );
    if (run != loads || !mounted) return;
    handedOver = run;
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
        !Platform.isAndroid &&
            !Platform.isIOS &&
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

  // A copy has played in this player, so another opening takes over mid-film.
  bool playedOnce = false;
  // Another copy taking over mid-film: the one before plays on while it opens, with a small
  // "Switching…" rather than the loading circle over it.
  bool switchingCopy = false;

  // The loading circle while a copy opens (see loadingCircle).
  bool get loadingShown =>
      loadingCircle(started: started, failed: failed, oldPlaying: oldPlaying, oldHeld: oldHeld);

  // The copy before, still playing while another opens, has stopped moving (checkStall).
  bool oldHeld = false;

  // The copy before still playing while another opens to take over from it.
  bool get oldPlaying => switchingCopy && handedOver != loads;

  // A copy is playing: this one, or the one before while this one opens. The skip buttons and
  // the health line stay for it.
  bool get underWay => started || oldPlaying;

  Future<void> onStarted() async {
    if (!mounted) return;
    if (!playedOnce) sayResumed();
    playedOnce = true;
    switchingCopy = false;
    unawaited(applyEnhance());
    if (asleep) {
      asleep = false;
      unawaited(player.pause());
    }
    stall?.cancel();
    lengthIn ??= startClock.elapsed;
    // From here the circle and the waits go by the film's time moving (checkStall).
    _lastMove = DateTime.now();
    stalled.value = false;
    onBuffering(false);
    unawaited(engine.resumed());
    startListening();
    unawaited(matchScreen());
    final run = loads;
    Future<void>.delayed(const Duration(seconds: 2), () => checkQuickLook(run));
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
    if (startAt > Duration.zero) say('This host can’t skip ahead, so playing from the start.');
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
        : SkipTimes(intro: found.intro, recap: found.recap, credits: found.credits);
    final imdb = movie?.tconst;
    if (ep == null || imdb == null) return catalogue;
    return app.skipStore.timesFor(imdb, season, number, catalogue: catalogue);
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

  // The copy's chapters, for the timeline's marks, PgUp and PgDn, and the menu's list.
  List<({String title, double start})> chapterList = const [];

  // PgDn: the next chapter; PgUp: the start of this one, or the one before within its first
  // 3 seconds.
  void toChapter(bool next) {
    final at = player.state.position.inMilliseconds / 1000;
    if (chapterList.isEmpty) return flash('This copy has no chapters');
    final to = next
        ? chapterList.where((c) => c.start > at + 0.5).firstOrNull
        : chapterList.where((c) => c.start < at - 3).lastOrNull ?? chapterList.first;
    if (to == null) return flash('This is the last chapter');
    seekTo(Duration(milliseconds: (to.start * 1000).round()), say: false);
    flash(to.title.isEmpty ? formatClock(to.start.round()) : to.title);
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
  Offer? get skipShown => noSeek || !buttonsShown ? null : skips.shown(skips.skip);
  Offer? get nextShown => countdown != null || !buttonsShown ? null : skips.shown(skips.next);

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
    if (_countedAtCredits || credits == null || nextHref == null || countdown != null) return;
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
    if (at < const Duration(seconds: 30) || inRoom || params['t'] != null || noSeek) return;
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
  ({Duration from, int total, bool forward, DateTime began, DateTime last})? seekRun;
  Timer? seekRunTimer;

  void runSeek(bool forward, int first, {required bool repeat}) {
    if (noSeek) return flash('This stream can’t skip ahead');
    final now = DateTime.now(), run = seekRun;
    if (run == null || run.forward != forward || !repeat) {
      if (run != null && run.forward != forward) endSeekRun();
      seekRun = (
        from: run != null && run.forward == forward ? run.from : player.state.position,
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

  Duration seekTarget(({Duration from, int total, bool forward, DateTime began, DateTime last}) r) {
    final end = player.state.duration;
    final to = r.from + Duration(seconds: r.forward ? r.total : -r.total);
    return to < Duration.zero ? Duration.zero : (end > Duration.zero && to > end ? end : to);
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

  // --- A phone's touch lock ---

  // Locked, touches do nothing (a film watched in bed, a child's hands). TouchLock, over
  // everything, takes them: a touch shows Unlock, and Unlock, a long hold or Back undoes it.
  bool touchLocked = false;

  void lockTouch(bool on) {
    if (on == touchLocked) return;
    hide?.cancel();
    setState(() {
      touchLocked = on;
      shown = !on;
    });
    if (!on) reveal();
    flash(
      on ? 'Touch locked. Tap the screen, then Unlock' : 'Touch unlocked',
      stay: on ? const Duration(seconds: 3) : _osdFor,
    );
  }

  // --- A phone held sideways follows the picture's shape (C11) ---

  void fitPhone() {
    if (!Platform.isAndroid || !phoneHeld || widget.mini || !fullscreen || androidPip) return;
    final v = player.state.videoParams;
    var w = v.dw ?? player.state.width ?? 16, h = v.dh ?? player.state.height ?? 9;
    if ((v.rotate ?? 0) % 180 == 90) (w, h) = (h, w);
    final upright = h > w;
    unawaited(
      SystemChrome.setPreferredOrientations(
        upright
            ? const [DeviceOrientation.portraitUp]
            : const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
      ),
    );
  }

  // Skip intro by itself (prefs' intros, 'auto'): an intro or recap is skipped as it starts playing,
  // and "Skipped intro · Undo" shows for a few seconds. Undo goes back to where it was skipped
  // from; it isn't skipped again unless the viewer goes back to before it.
  ({Duration from, String kind})? skipped;
  Timer? skippedTimer;

  void skipByItself() {
    if (prefs.intros != 'auto' || noSeek || !playing || countdown != null) return;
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
  Future<void> applyEnhance() => engine.applyEnhance(height: player.state.height);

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
    debugPrint('watcher-start the quick look missed a track; opening again with the full one');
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
      final uri = Uri.tryParse(current.url);
      final a = uri == null ? null : await askHost(uri, current.headers);
      if (!mounted || stream != current) return;
      if (a != null && const [401, 403, 410].contains(a.status)) {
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
    attempt++;
    app.tester.forget(order.map((x) => x.url));
    _checkQueue.clear();
    setState(() {
      tried.clear();
      checks.clear();
      answered.clear();
      broken.clear();
      answer = null;
      order = const [];
      at = 0;
    });
    if (opened != null) return playOpened();
    unawaited(ask(again: true));
  }

  // Played on another device (Play on): this one's place is the film's no longer, so it isn't
  // saved over the other's until it's played here again.
  bool handedOff = false;

  void save({bool finished = false}) {
    if (handedOff) return;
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
        // Finished from where the credits start, where that's known (store.dart).
        credits: knownTimes.credits?.start,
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

  void flash(String text, {Duration stay = _osdFor}) {
    setState(() => osd = text);
    osdTimer?.cancel();
    osdTimer = Timer(stay, () {
      if (mounted) setState(() => osd = '');
    });
  }

  // Where the mouse last was over the player.
  Offset _lastHover = Offset.zero;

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
      if (!playing || tab.isNotEmpty || LastInput.held > 0 || overBars) return reveal();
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
    if (ended && to < end - const Duration(seconds: 1)) setState(() => ended = false);
    // The lock screen and media controls show the new place, not the one before the jump.
    Future<void>.delayed(const Duration(milliseconds: 300), () {
      if (mounted) tellSystem();
    });
    unawaited(player.seek(to));
    tellRoom(at: to);
    if (say) flash(formatClock(to.inSeconds));
  }

  void skipBy(int seconds) => seekTo(player.state.position + Duration(seconds: seconds));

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
        ? playerSpeeds.firstWhere((v) => v > now + 1e-6, orElse: () => playerSpeeds.last)
        : playerSpeeds.lastWhere((v) => v < now - 1e-6, orElse: () => playerSpeeds.first);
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
  // Whether the film plays in the full player now: a controller then vibrates only for what was
  // meant (input/rumble.dart).
  bool filmPlaying() => mounted && !widget.mini && playing;

  // A controller's right stick, up or down, steps a computer's volume as Up and Down do, about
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
    stickVolume = Timer.periodic(const Duration(milliseconds: 150), (_) => step());
  }

  void nudgeVolume(double by) {
    final device = engine.device.level;
    final next = stepLoudness(app: engine.volume, device: device, by: by, mark: _deviceMark);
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
    final a = loopA, b = loopB;
    flash(
      a == null
          ? 'Loop off'
          : b == null
          ? 'Loop from ${formatClock(a.inSeconds)}: press B again at its end'
          : 'Looping ${formatClock(a.inSeconds)} to ${formatClock(b.inSeconds)}',
    );
  }

  // The subtitles' delay, for the second language's too (mpv keeps that apart), so the two lines
  // stay together.
  Future<void> setSubtitleDelay(double delay) async {
    await engine.set('sub-delay', '$delay');
    await engine.set('secondary-sub-delay', '$delay');
  }

  void moveSubtitles(double by) {
    final next = ((prefs.delayOf(delayKey) + by) * 1000).round() / 1000;
    prefs.setDelay(delayKey, next);
    unawaited(setSubtitleDelay(next));
    flash('Subtitles ${next > 0 ? '+' : ''}${next.toStringAsFixed(1)} s');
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
      final track = player.state.tracks.subtitle.where((t) => t.id == id).firstOrNull;
      // Gone with the copy it was in.
      if (track == null) return setState(() => chosen = null);
      unawaited(mpvDrawsSubtitles(pictureTrack(track)));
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

  void onDucked() {
    engine.duck = SystemMedia.shared.ducked.value ? 0.3 : 1;
    unawaited(engine.applyVolume());
  }

  // --- Another device steering this one, and watching together (together.dart) ---

  // Asked by another of the person's devices (its remote). Opening a title is the app's to do
  // (Live); the rest is the player's.
  @override
  void onRemote(Map<String, dynamic> c) {
    if (!mounted) return;
    noteViewer();
    switch (c['type']) {
      case 'play':
        if (countdown != null && nextHref != null) return playNextNow();
        unawaited(player.play());
        tellRoom(playing: true);
      case 'pause':
        unawaited(player.pause());
        tellRoom(playing: false);
      case 'toggle':
        unawaited(togglePlay());
      case 'seek':
        final at = (c['at'] as num?)?.toDouble();
        if (at != null) seekTo(Duration(milliseconds: (at * 1000).round()));
      case 'skip':
        final by = (c['by'] as num?)?.toInt();
        if (by != null) skipBy(by);
      case 'next':
        if (nextHref != null) playNextNow();
      case 'volume':
        final by = (c['by'] as num?)?.toDouble();
        if (by != null) nudgeVolume(by);
      case 'subtitles':
        final on = c['on'] == true;
        if (on != (chosen != null)) setSubtitles(on);
      case 'skipPart':
        skipPart();
      case 'sound':
        final t = audioTracks.where((t) => t.id == c['id']).firstOrNull;
        if (t != null) chooseSound(t);
      case 'subtitleLang':
        final lang = '${c['lang'] ?? ''}';
        if (lang.isEmpty) {
          unawaited(pick(null));
        } else {
          final g = groups.where((g) => g.lang == lang).firstOrNull;
          if (g != null && g.items.isNotEmpty) unawaited(pick(g.items.first));
        }
    }
    // The remote shows what came of it.
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (mounted) tellLive();
    });
  }

  // How this player is playing, for a device steering it.
  void tellLive() {
    if (movie == null || !started) return;
    unawaited(
      Live.shared.tell(
        DeviceStatus(
          slug: widget.slug,
          ep: ep,
          title: heading,
          position: player.state.position.inMilliseconds / 1000,
          duration: player.state.duration.inMilliseconds / 1000,
          playing: playing,
          volume: engine.volume,
          subtitles: chosen != null,
          hasNext: nextHref != null,
          skip: skipSeconds,
          skipOffer: skipShown?.kind,
          sounds: [
            for (final t in audioTracks.take(30))
              (
                id: t.id,
                label:
                    t.title ?? (t.language == null ? 'Track ${t.id}' : s.languageName(t.language!)),
              ),
          ],
          sound: playingAudio.isEmpty ? player.state.track.audio.id : playingAudio,
          subtitleLangs: [
            for (final g in groups.take(60))
              if (RegExp(r'^[A-Za-z0-9:_-]{1,40}$').hasMatch(g.lang)) (id: g.lang, label: g.name),
          ],
          subtitleLang: chosen?.lang ?? '',
        ),
      ),
    );
  }

  // This player is in the room, which plays what it plays.
  bool get inRoom {
    final r = Live.shared.room.value;
    return opened == null && r != null && r.plays(widget.slug, ep);
  }

  // The room's last change taken in here (its code and version), so each is followed once, and a
  // room joined next with the same version number still counts as new.
  String _roomSeen = '';
  // The speed the room's pace has this player at: 1, or a little off while it catches up.
  double roomRate = 1;
  bool _wasInRoom = false;

  // A player opened here while in a room: for a title the room isn't playing, it's something
  // this person chose (the next episode, another film), so the room moves to it with them.
  void joinedHere() {
    final r = Live.shared.room.value;
    if (!mounted || r == null || r.plays(widget.slug, ep) || Live.shared.player != this) return;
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
      MiniPlayer.shared.toEpisode(widget.router, s.watchHref(r.slug, r.ep), mini: widget.mini);
      return;
    }
    // Opening: taken in once it plays (keepWithRoom), not lost. During a switch the copy before,
    // still playing, follows it at once.
    if (!underWay) return;
    _roomSeen = seen;
    applyRoom(r);
  }

  // Played, paused or moved by someone in the room: the same here, once.
  void applyRoom(Room r) {
    final was = playing;
    final expected = r.placeAt(Live.shared.clock.now());
    final here = player.state.position.inMilliseconds / 1000;
    if ((here - expected).abs() > 1) {
      unawaited(player.seek(Duration(milliseconds: (expected * 1000).round())));
    }
    if (r.playing && !playing) unawaited(player.play());
    if (!r.playing && playing) unawaited(player.pause());
    // Said when someone else did it.
    final by = r.by;
    if (by != null && by != Live.shared.myName) {
      flash(
        r.playing != was
            ? '$by ${r.playing ? 'played' : 'paused'}'
            : '$by went to ${formatClock(expected.round())}',
      );
    }
  }

  // Every second in a room: closer to its place, by a little speed or a jump (room_sync.dart).
  // Playing and pausing follow the room's changes only (applyRoom), so a film paused here by
  // itself isn't started again.
  void keepWithRoom() {
    final r = Live.shared.room.value;
    if (!inRoom || !started || Live.shared.player != this) {
      if (_wasInRoom) leftRoom();
      return;
    }
    _wasInRoom = true;
    // A change made while this copy opened (or the one before it handed over) is taken in now.
    final seen = '${r!.code}:${r.version}';
    if (seen != _roomSeen) {
      _roomSeen = seen;
      applyRoom(r);
    }
    if (waitingSince != null || r.playing != playing) return;
    final step = keepInStep(
      expected: r.placeAt(Live.shared.clock.now()),
      position: player.state.position.inMilliseconds / 1000,
      playing: playing,
      rate: roomRate,
    );
    if (step.seekTo case final to?) {
      unawaited(player.seek(Duration(milliseconds: (to * 1000).round())));
    }
    roomRate = step.rate;
    if ((player.state.rate - step.rate).abs() > 0.001) unawaited(player.setRate(step.rate));
  }

  // Out of the room: the speed chosen here again.
  void leftRoom() {
    if (!_wasInRoom) return;
    _wasInRoom = false;
    roomRate = 1;
    unawaited(player.setRate(prefs.number('speed')));
  }

  // Played, paused or moved here: the room is told, so everyone does the same. Also while another
  // copy takes over, the one before still playing.
  void tellRoom({bool? playing, Duration? at}) {
    if (!inRoom || !underWay) return;
    unawaited(
      Live.shared.move(
        playing: playing ?? this.playing,
        position: (at ?? player.state.position).inMilliseconds / 1000,
      ),
    );
  }

  // Reactions in the room, showing for a few seconds each.
  final reactions = <({String name, String reaction, int id})>[];
  int _reactionIds = 0;

  void onReaction(({String name, String reaction}) r) {
    if (!mounted || !inRoom) return;
    final id = ++_reactionIds;
    setState(() => reactions.add((name: r.name, reaction: r.reaction, id: id)));
    if (reactions.length > 5) reactions.removeAt(0);
    Future<void>.delayed(const Duration(seconds: 4), () {
      if (mounted) setState(() => reactions.removeWhere((x) => x.id == id));
    });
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
  // failure isn't tried again every second.
  bool _printingOpen = false, _printingEnd = false, _printedOpen = false, _printedEnd = false;
  final _printTried = <String>{};

  ({String imdb, int season, int episode})? get printable {
    final imdb = movie?.tconst, e = ep;
    if (imdb == null || e == null || !RegExp(r'^tt\d{7,10}$').hasMatch(imdb)) return null;
    final [season, number] = e.split(':').map((n) => int.tryParse(n) ?? 0).toList();
    if (season <= 0 || number <= 0) return null;
    return (imdb: imdb, season: season, episode: number);
  }

  // Where the copy playing is read from for its fingerprints, or null when it can't be without
  // a second download: a file on this device as it is, a web file through the lane at its stills
  // address. Not an HLS or DASH stream through the lane: a segment it no longer holds would be
  // passed over, and the sound after it heard at the wrong time.
  ({String url, Map<String, String> headers, String? audio})? get printSource {
    final current = stream, address = handedAddress;
    if (current == null || address == null || current.kind == 'torrent' || current.live) {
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
    final who = printable;
    if (who == null || !started) return;
    final at = player.state.position.inSeconds, length = player.state.duration.inSeconds;
    if (length < 900) return;
    final known = chapters.or(listed);
    final url = stream?.url ?? '';
    final open = !_printedOpen && !_printingOpen && known.intro == null && at > 630;
    final end = !_printedEnd && !_printingEnd && known.credits == null && length - at < 60;
    if (!open && !end) return;
    final source = printSource;
    if (source == null) return;
    if (open && _printTried.add('open $url')) unawaited(_printOpening(who, source));
    if (end && _printTried.add('end $url')) unawaited(_printEnd(who, length, source));
  }

  static const _openFor = 600, _endFor = 420;

  Future<void> _printOpening(
    ({String imdb, int season, int episode}) who,
    ({String url, Map<String, String> headers, String? audio}) source,
  ) async {
    _printingOpen = true;
    try {
      final copy = loads;
      final sound = await decodeSound(
        source.url,
        source.headers,
        0,
        _openFor.toDouble(),
        audio: source.audio,
        still: _stillOn(copy),
      );
      // Two minutes at least: what the lane still held may end well short of ten.
      if (sound == null || sound.length < soundRate * 120 || !mounted || copy != loads) return;
      final print = await Isolate.run(() => fingerprintOf(sound, soundRate));
      if (print.isEmpty) return;
      await IntroPrints.shared.keep(who.imdb, who.season, who.episode, 'open', print);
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
        reportFound(who.imdb, who.season, who.episode, sure, intro: (found.startB, found.endB));
        reportFound(who.imdb, other.season, other.episode, sure, intro: (found.startA, found.endA));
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
      if (sound == null || sound.length < soundRate * (_endFor - 30) || !mounted || copy != loads) {
        return;
      }
      final print = await Isolate.run(() => fingerprintOf(sound, soundRate));
      if (print.isEmpty) return;
      final kept = Int32List.fromList([from * 10, ...print]);
      await IntroPrints.shared.keep(who.imdb, who.season, who.episode, 'end', kept);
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
          () => sharedStretch(before, print, least: 20, most: _endFor.toDouble()),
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
    if (mounted && mine != null && mine.season == season && mine.episode == episode) {
      setState(() => listed = listedTimes());
    }
  }

  // Marked by hand in the menu (Skip times): where the intro starts, then where it ends, and
  // where the credits start.
  double? introStartMark;
  String markNote = '';

  void markIntroStart() {
    introStartMark = player.state.position.inMilliseconds / 1000;
    setState(() => markNote = 'Intro starts at ${formatClock(introStartMark!.round())}');
  }

  void markIntroEnd() {
    final who = printable, start = introStartMark;
    final end = player.state.position.inMilliseconds / 1000;
    if (who == null) return;
    if (start == null || end - start < 5) {
      setState(() => markNote = 'Mark where the intro starts first');
      return;
    }
    reportFound(who.imdb, who.season, who.episode, 1, intro: (start, end), method: 'hand');
    introStartMark = null;
    final said = 'Intro marked, ${formatClock(start.round())} to ${formatClock(end.round())}';
    setState(() => markNote = said);
    flash(said);
  }

  void markCreditsStart() {
    final who = printable;
    if (who == null) return;
    final start = player.state.position.inMilliseconds / 1000;
    final length = player.state.duration.inMilliseconds / 1000;
    reportFound(who.imdb, who.season, who.episode, 1, credits: (start, length), method: 'hand');
    final said = 'Credits marked from ${formatClock(start.round())}';
    setState(() => markNote = said);
    flash(said);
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
  bool get retimedNow => inPlayer != null && retimedFiles.containsKey(inPlayer!.id);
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
    // Not on a debrid account: the film already holds what connections it allows, and a fourth
    // risks the account. Its sync goes by what's heard as it plays.
    if (debridOf(current.url) != null) return;
    final starts = [
      for (final f in const [0.2, 0.4, 0.6, 0.8])
        if (heardSound.loudAt(length * f + 30) == null) length * f,
    ];
    if (starts.isEmpty) return;
    tell('Listening to ${starts.length} minutes of the film ahead…');
    // Through the lane, those stretches are heard from the host itself: a second reader of the
    // lane far from the film is taken for a seek, which drops what it was fetching for the film.
    final (url, headers) = throughLane ? (current.url, current.headers) : (address, handedHeaders);
    // For this copy only, and stopped when another opens or the player closes.
    await sampleAhead(
      heardSound,
      url,
      headers,
      starts,
      audio: current.audio,
      still: _stillOn(loads),
    );
  }

  void startListening() {
    listenTimer?.cancel();
    if (!engine.listening) return;
    listenTimer = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (!mounted || !playing || waitingSince != null) return;
      final at = player.state.position.inMilliseconds / 1000;
      final loud = await engine.loudness();
      // The sound delay plays the sound that much after the picture, so what the meter hears at
      // a moment of the picture is the film's sound from that much before it.
      if (loud != null) heardSound.add(at + meterLead - prefs.number('audioDelay'), loud);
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
    // The sync belongs to the copy it was heard on: one that opened meanwhile has been heard of
    // afresh, and gets its own.
    final copy = loads;
    bool gone() => !mounted || copy != loads;
    try {
      if (asked && heardSound.seconds < 180) await listenAhead(tell);
      if (gone()) return;
      if (heardSound.seconds < 60) return tell('Listening. Ready after a minute of the film');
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
        return [for (final text in texts) text == null ? null : subFitOf(cuesOf(text), speech)];
      });
      if (gone() || chosen?.id != current.id) return;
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
      if (gone() || chosen?.id != current.id) return;
      await applySync(candidates[best], fit, text, steps: steps, asked: asked, copy: copy);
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
    required int copy,
  }) async {
    bool gone() => !mounted || copy != loads || chosen?.id != x.id;
    final before = (delay: prefs.delayOf(delayKey), subtitle: chosen!, retimed: retimedNow);
    if (x.id != chosen?.id) await pick(x);
    if (gone()) return;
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
      if (gone()) return;
      // Kept for this subtitle while the film plays, so another copy opened later shows the same
      // retimed file with the delay saved beside it ([pick]).
      retimedFiles[x.id] = file.path;
      inPlayer = x;
      await player.setSubtitleTrack(SubtitleTrack.uri(file.path, title: x.label, language: x.lang));
    } else if (retimedFiles.remove(x.id) != null) {
      // Retimed by a sync before, and now fitted as made: the file as made again, as the delay
      // found is for it.
      final path = await subtitleFile(x);
      if (path == null || gone()) return;
      inPlayer = x;
      await player.setSubtitleTrack(SubtitleTrack.uri(path, title: x.label, language: x.lang));
    }
    if (gone()) return;
    final delay = steps != null ? 0.0 : (fit.delay * 10).round() / 10;
    prefs.setDelay(delayKey, delay);
    await setSubtitleDelay(delay);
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

  // The second subtitle language (prefs' subLang2), shown under the first, smaller: a track in
  // the file in it, or the first an add-on offers, added beside the film without taking the
  // first's place, as the player's secondary subtitle. Off clears it.
  Future<void> showSecondSubtitles() async {
    final lang = prefs.get<String>('subLang2');
    if (lang.isEmpty || !started) {
      _secondShown = null;
      await engine.set('secondary-sid', 'no');
      return;
    }
    // Already showing for this copy: asked again as the add-ons answer, it isn't added twice.
    final key = '$loads $lang';
    if (_secondShown == key) return;
    final track = fileTracks.where((t) => sameLanguage(t.language ?? '', lang)).firstOrNull;
    if (track != null) {
      _secondShown = key;
      return engine.set('secondary-sid', track.id);
    }
    final sub = groups.where((g) => sameLanguage(g.lang, lang)).firstOrNull?.items.firstOrNull;
    if (sub == null) return;
    final copy = loads;
    final path = await subtitleFile(sub);
    if (path == null || !mounted || prefs.get<String>('subLang2') != lang) return;
    // Another copy opened meanwhile (it shows its own once it plays), or another call added it.
    if (copy != loads || _secondShown == key) return;
    _secondShown = key;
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

  // The copy and language the second subtitle was last shown for.
  String? _secondShown;

  // The subtitle C would turn on, put in the player ahead and not drawn (see [inPlayer]), so C
  // only starts drawing it: no download then, no reading of the film again, and the line being
  // spoken shows at once, as the player already has it. An add-on's file is fetched for it (a
  // small one), except under Data Saver, where C fetches it. A track inside the file is left to
  // the player's own choice as the file opens (Engine's slang): one chosen now would make it
  // read the film again.
  Future<void> primeSubtitles() async {
    if (!mounted || !started || chosen != null) return;
    final likely = toTurnOn;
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

  bool get subtitlesOnOffer => toTurnOn != null;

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
    if (dataSaverNow() && !subtitlesOn) return;
    final likely = chosen ?? toTurnOn;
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
    final first = toTurnOn;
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
    _sleepAt = minutes > 0 ? DateTime.now().add(Duration(minutes: minutes)) : null;
    _sleepChosen = minutes > 0 ? minutes : 0;
    if (sleepAtEnd) {
      sleepTimer?.cancel();
      setState(() => sleep = endOfEpisode);
      return;
    }
    followSleep();
  }

  // What the menu says of the sleep timer: Off, the time left, or the end of this episode.
  String get sleepLeft {
    if (sleepAtEnd) return ep != null ? 'End of this episode' : 'End of this film';
    final at = _sleepAt;
    if (at == null) return 'Off';
    final seconds = at.difference(DateTime.now()).inSeconds;
    return seconds < 60 ? 'Under a minute left' : '${(seconds / 60).ceil()} min left';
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

  // The keys that seek by being held (runSeek), forward or back.
  static final _seekKeys = {
    LogicalKeyboardKey.arrowLeft: false,
    LogicalKeyboardKey.arrowRight: true,
    LogicalKeyboardKey.mediaRewind: false,
    LogicalKeyboardKey.mediaFastForward: true,
    LogicalKeyboardKey.gameButtonLeft1: false,
    LogicalKeyboardKey.gameButtonRight1: true,
  };

  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) {
      // A seek key let go: the target built up while it was held is gone to.
      if (seekRun != null && _seekKeys.containsKey(e.logicalKey)) {
        endSeekRun();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    noteViewer();
    final key = e.logicalKey;
    final focused = FocusManager.instance.primaryFocus;
    // Typing in a box in the menu (a subtitle search, a time to jump to) is typing, not
    // shortcuts. Escape still closes the menu from there.
    final typing = typingInBox();
    if (typing && key != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (typing) focused?.unfocus();
    // With a menu open and one of its rows chosen with the keyboard, the arrows, Space and
    // Enter move through and pick in the menu instead of seeking or pausing. Esc and a
    // controller's B still step back out of it, and Start or the Menu key close it.
    if (tab.isNotEmpty && focused != focus && !typing && !_menuKeys.contains(key)) {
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
        : skipSeconds;
    // A controller's Up and Down work as a TV remote's, on every device: the menu, and the time.
    // Its right stick has the volume.
    final tvKeys = onTv || fromPad(e);
    if (key == LogicalKeyboardKey.f11 ||
        (keys.isAltPressed &&
            (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter))) {
      // F11 and Alt+Enter, as in other players, besides f.
      unawaited(toggleFullscreen());
    } else if (_seekKeys[key] case final forward?) {
      Controllers.shared.buzz(Buzz.seek, repeat: held);
      runSeek(forward, by, repeat: held);
    } else if (key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.pageUp) {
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
      // Pressing the right stick: fullscreen, on a computer.
      if (!Platform.isAndroid) unawaited(toggleFullscreen());
    } else if (key == LogicalKeyboardKey.info || key == LogicalKeyboardKey.gameButtonSelect) {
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
    } else if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.gameButtonB) {
      // A step back: out of "Next episode starts in" (staying), out of the menu; then the first
      // press pauses a playing film and the next leaves the player (fullscreen with it), so one
      // pressed once too often only pauses.
      if (countdown != null) {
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
      if (k.isControlPressed || k.isMetaPressed || k.isAltPressed) return KeyEventResult.ignored;
      final Map<String, VoidCallback> actions = {
        ' ': togglePlay,
        'k': togglePlay,
        'j': () => skipBy(-10),
        'l': () => skipBy(10),
        ',': () => stepFrame(-1),
        '.': () => stepFrame(1),
        '<': () => stepSpeed(-1),
        '>': () => stepSpeed(1),
        'c': toggleSubtitles,
        for (var n = 0; n <= 9; n++) '$n': () => seekTo(player.state.duration * (n / 10)),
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
        'e': () => stepFrame(1),
        'w': () => stepFrame(-1),
        'v': toggleSubtitles,
        'g': () => moveSubtitles(-0.1),
        'h': () => moveSubtitles(0.1),
        // The same list as the button beside the volume (frames).
        'a': cycleFrame,
        'z': () => cyclePicture('zoom', zooms),
        'b': markLoop,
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

  // The keys that work in the menu as well as on the film.
  static final _menuKeys = {
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.gameButtonB,
    LogicalKeyboardKey.gameButtonStart,
    LogicalKeyboardKey.contextMenu,
  };

  // A frame back or on (, . W E): it pauses, so a room is told, as for any pause.
  void stepFrame(int by) {
    unawaited(engine.stepFrame(by).then((_) => tellRoom(playing: false)));
  }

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
                  child: MenuHead(title: '', onClose: () => Navigator.of(context).pop()),
                ),
              ),
              const Expanded(child: SingleChildScrollView(child: ControlsPage())),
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
    flash('Subtitle size $size%');
  }

  // The sound's delay for this device's speakers or headphones (Settings > Sound).
  void delaySound(double by) {
    final next = ((prefs.number('audioDelay') + by).clamp(-1.0, 1.0) * 100).round() / 100;
    prefs.set({'audioDelay': next});
    unawaited(engine.set('audio-delay', '$next'));
    flash(next == 0 ? 'Sound in time' : 'Sound ${next > 0 ? '+' : ''}${next.toStringAsFixed(2)} s');
  }

  // --- Per title (C5, C6, C14) ---

  // Whether subtitles show for this title (a series, or a film): its own choice, or the last
  // one made anywhere for a title not chosen for yet.
  bool get subtitlesOn =>
      ((prefs.values['subtitlesFor'] as Map?)?[widget.slug] as bool?) ??
      prefs.get<bool>('subtitles');

  void setSubtitlesOn(bool on) {
    final all = {...((prefs.values['subtitlesFor'] as Map?) ?? const {})}..remove(widget.slug);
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
    final all = {...((prefs.values['soundsFor'] as Map?) ?? const {})}..remove(widget.slug);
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
    final pick = same.where((t) => (t.title ?? '') == title).firstOrNull ?? same.firstOrNull;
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
    appClosing.removeListener(closingApp);
    Live.shared.room.removeListener(onRoom);
    SystemMedia.shared.ducked.removeListener(onDucked);
    if (Live.shared.player == this) Live.shared.player = null;
    save();
    feedHealth();
    prefs.flush();
    unawaited(app.flushSync());
    healthRead.dispose();
    stallTimer?.cancel();
    stalled.dispose();
    Lane.shared.release(handedAddress);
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
      fadeTimer,
      volumeTimer,
      resumedTimer,
      seekRunTimer,
      _roomClick,
      tapRunTimer,
      skippedTimer,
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
      // Not when the next episode is opening: it matches the screen again itself, and clearing
      // it between made the TV change its picture twice, black each time.
      if (onTv && !widget.mini && !widget.router.path.startsWith('/watch/')) {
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
    if (Controllers.shared.rumble.filmPlaying == filmPlaying) Controllers.shared.filmPlaying = null;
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
    // The last player gone, or the mini player's box closed (its X, or another film taking over
    // from it): the sleep timer and the brightness swiped to were for that sitting, as with
    // leave(). The next episode in the box keeps them.
    if (_open == 0 || (widget.mini && MiniPlayer.shared.docked == null)) _carriedLight = null;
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
          loading: loadingShown || held,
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
                        child: _TopBar(page: this, title: heading, sub: sub),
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
                          child: _BottomBar(page: this),
                        ),
                      ),
                  ],
                ],
                if (loadingShown) const Center(child: _Loading()),
                // Held for 2×, or another copy taking over, said small at the top.
                if (holdingFast || (switchingCopy && !started))
                  Positioned(
                    top: 72,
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
                if (reactions.isNotEmpty) _Reactions(page: this),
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
                  builder: (_, held, _) =>
                      held ? const Center(child: _Loading()) : const SizedBox.shrink(),
                ),
                // Under the title bar while it shows, so a long one doesn't cover the title
                // and Back.
                if (osd.isNotEmpty)
                  Positioned(
                    top: (shown || !playing) && !pip
                        ? 84 + MediaQuery.paddingOf(context).top + (onTv ? tvOverscan.top : 0)
                        : Space.s10,
                    left: Space.s6,
                    right: Space.s6,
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
                // Touch locked: every touch lands here, over everything else. Keyed, so notes
                // coming and going above it in this list don't make it anew.
                if (touchLocked)
                  Positioned.fill(
                    key: const ValueKey('touchLock'),
                    child: TouchLock(onUnlock: () => lockTouch(false)),
                  ),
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
          aspect: p.get<String>('aspect'),
          width: (v.dw ?? 0).toDouble(),
          height: (v.dh ?? 0).toDouble(),
        );
        return Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()..scaleByDouble(x, y, 1, 1),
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
    const color = Color(0xFFFFFFFF);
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
          // Above the controls while they show, so a line paused on to read isn't under them.
          final lift = !small && p.number('subLine') > 50 && (page.shown || !page.playing)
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
                padding: EdgeInsets.symmetric(horizontal: small ? Space.s2 : Space.s10),
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (first.isNotEmpty) TextSpan(text: first, style: look(fontSize)),
                      if (first.isNotEmpty && second.isNotEmpty) const TextSpan(text: '\n'),
                      if (second.isNotEmpty)
                        TextSpan(
                          text: second,
                          style: look(fontSize * 0.8)
                              .copyWith(color: color.withValues(alpha: 0.85)),
                        ),
                    ],
                  ),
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

// A phone's touch lock, over the whole player: no touch gets past it. Unlock, with its name on
// it, shows as touch locks and again at any touch, for a few seconds, above the middle, clear of
// the note at the top, the loading circle, and the notes and skip buttons at the bottom. It
// unlocks, as do holding a finger anywhere for a second and Android's Back.
class TouchLock extends StatefulWidget {
  const TouchLock({super.key, required this.onUnlock});

  final VoidCallback onUnlock;

  static const showFor = Duration(seconds: 4);
  static const holdFor = Duration(seconds: 1);

  @override
  State<TouchLock> createState() => _TouchLockState();
}

class _TouchLockState extends State<TouchLock> {
  bool shown = false;
  Timer? hideTimer;

  @override
  void initState() {
    super.initState();
    // Added after the player's own step, so Back unlocks before it can close the film.
    BackSteps.add(onBack);
    show();
  }

  @override
  void dispose() {
    BackSteps.remove(onBack);
    hideTimer?.cancel();
    super.dispose();
  }

  bool onBack() {
    widget.onUnlock();
    return true;
  }

  // On the finger going down, so a swipe shows it too. The button isn't under that finger yet,
  // so a tap where it's about to appear can't unlock by chance.
  void show() {
    if (!shown) setState(() => shown = true);
    hideTimer?.cancel();
    hideTimer = Timer(TouchLock.showFor, () {
      if (mounted) setState(() => shown = false);
    });
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (_) => show(),
    child: RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(duration: TouchLock.holdFor),
              (r) => r.onLongPress = widget.onUnlock,
            ),
      },
      child: SizedBox.expand(
        child: shown
            ? SafeArea(
                child: Align(
                  alignment: const Alignment(0, -0.45),
                  child: Tap(
                    onTap: widget.onUnlock,
                    label: 'Unlock touch',
                    builder: (_, _) => Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: Space.s5),
                      decoration: BoxDecoration(
                        color: const Color.fromRGBO(0, 0, 0, 0.8),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Tone.print),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.lock_open, size: 22, color: Tone.print),
                          const SizedBox(width: Space.s2),
                          Text('Unlock', style: textStyle(weight: 600, height: 1.2)),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            : null,
      ),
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
    final inSubtitles = const [
      'subtitles',
      'versions',
      'sublang',
      'sublang2',
      'timing',
      'style',
      'audio',
    ].contains(tab);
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
                        label: '${back ? 'Back' : 'Forward'} $skipSeconds seconds',
                        onTap: () => page.skipBy((back ? -1 : 1) * skipSeconds),
                        child: _SkipIcon(by: skipSeconds, back: back),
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
                  // The sound track and the subtitles, one page of the menu (also in Options).
                  if (fit.subtitles)
                    _Tool(
                      icon: Icons.closed_caption_outlined,
                      label: 'Audio & subtitles',
                      on: inSubtitles,
                      onTap: () => menu('subtitles', inSubtitles),
                    ),
                  _Tool(
                    icon: Icons.settings_outlined,
                    label: 'Options',
                    on: tab.isNotEmpty && !inSubtitles,
                    onTap: () => menu('main', tab.isNotEmpty && !inSubtitles),
                  ),
                  if (fit.pip)
                    _Tool(
                      icon: Icons.picture_in_picture_alt_outlined,
                      // A TV keeps the system's own small window.
                      label: onTv ? 'Picture in picture' : 'Mini player',
                      onTap: page.togglePip,
                    ),
                  // A phone: touch locked.
                  if (page.phoneHeld)
                    _Tool(
                      icon: Icons.lock_outline,
                      label: 'Lock touch',
                      onTap: () => page.lockTouch(true),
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

  // Whether the line shows: only for amber or red, or while the film has stopped to load.
  static bool shownFor(Light? light, {required bool waiting}) =>
      waiting || light == Light.amber || light == Light.red;

  // Redrawn at each reading (readHealth), not with the film's place, which stands still while
  // it's paused or stopped to load.
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: page.healthRead,
    builder: (_, _) {
      if (!page.underWay || page.loadedAhead <= 0) return const SizedBox.shrink();
      final light = page.stream?.addon == 'This device' ? null : _lights[page.health.light];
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

// What the clock by the timeline says ([mode], prefs' clock): how far it's played and the
// length ("12:03 / 45:00"), the time left at the speed playing ("32:57 left"), or when it ends
// ("Ends at 23:41", or "Ends at 11:41 pm" on a 12-hour clock). While the length isn't known yet
// there's nothing to say, and a live stream, which never has one, shows how far it's played.
// The loading circle while a copy opens: not over the one before while it still plays on (a
// copy switch, said by a small "Switching…" instead), only once that one is gone (the engine has
// the new copy) or has stopped moving ([oldHeld]), when the viewer is really waiting. Once a copy
// plays, the circle goes by its time moving instead (checkStall).
bool loadingCircle({
  required bool started,
  required bool failed,
  required bool oldPlaying,
  required bool oldHeld,
}) => !started && !failed && (!oldPlaying || oldHeld);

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
      if (use24) return 'Ends at ${end.hour.toString().padLeft(2, '0')}:$minute';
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

// Reactions in the room, at the right, newest lowest, each with who sent it.
class _Reactions extends StatelessWidget {
  const _Reactions({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) => Positioned(
    right: Space.s6,
    bottom: 140,
    child: IgnorePointer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final r in page.reactions)
            Padding(
              key: ValueKey(r.id),
              padding: const EdgeInsets.only(top: Space.s2),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s1),
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(0, 0, 0, 0.6),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '${r.reaction} ',
                        style: textStyle(size: TypeSize.fs21),
                      ),
                      TextSpan(
                        text: r.name,
                        style: textStyle(size: TypeSize.fs13, color: Tone.silver),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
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
      padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s1),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(0, 0, 0, 0.6),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: Tone.print),
          const SizedBox(width: Space.s1),
          Text(text, style: textStyle(size: TypeSize.fs13, weight: 600, height: 1.3)),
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
                      style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.2),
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
                    child: Text(text, style: textStyle(size: TypeSize.fs15, height: 1.3)),
                  ),
                  Tap(
                    onTap: onAction,
                    label: action,
                    builder: (_, hover) => Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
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
                  if (shown == null || (shown.at - g.to).abs() > const Duration(seconds: 20)) {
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
                    child: Image.memory(shown.image, fit: BoxFit.cover, gaplessPlayback: true),
                  );
                },
              ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s1),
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
              Text('Skipped $kind', style: textStyle(size: TypeSize.fs15, height: 1.3)),
              Tap(
                onTap: page.undoSkip,
                label: 'Undo, and watch the $kind',
                builder: (_, hover) => Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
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
  const _Sound({required this.page, required this.phone, this.slider = sliderWidth});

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
            : _Tool(icon: icon, label: muted ? 'Unmute' : 'Mute', onTap: page.toggleMute);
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
                      child: _VolumeBar(page: page, value: page.muted ? 0 : page.engine.volume),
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
  const _VolumeCard({required this.label, required this.child, this.device, this.lift = 0});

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
      padding: const EdgeInsets.symmetric(vertical: Space.s2, horizontal: Space.s1),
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
                    child: SizedBox(width: 36, child: _VolumeBar(value: system, device: true)),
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
                style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.2),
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
      onIncrease: () => page.setVolume(value + volumeStep),
      onDecrease: () => page.setVolume(value - volumeStep),
      child: LayoutBuilder(
        builder: (_, box) {
          final height = max(1.0, box.maxHeight - _edge * 2);
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (e) {
              final at = (1 - (e.localPosition.dy - _edge) / height).clamp(0.0, 1.0);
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
    final height = size.height - edge * 2, middle = size.width / 2, bottom = edge + height;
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
    canvas.drawCircle(Offset(middle, at), second ? 8 : 7, Paint()..color = Tone.print);
  }

  @override
  bool shouldRepaint(_VolumeLayers old) => old.value != value || old.device != device;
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
    if (part != null && !cancelled) widget.page.seekTo(widget.page.player.state.duration * part);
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
              page.skipBy((wheel.sign > 0 ? -1 : 1) * skipSeconds);
              wheel = 0;
              page.reveal();
            });
          },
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
              onHorizontalDragStart: page.noSeek
                  ? null
                  : (e) => dragTo(e.localPosition.dx, width, touch: touch),
              onHorizontalDragUpdate: page.noSeek
                  ? null
                  : (e) => dragTo(e.localPosition.dx, width, touch: touch),
              onHorizontalDragEnd: page.noSeek ? null : (_) => dragEnd(touch: touch),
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
                    double part(Duration d) =>
                        total == 0 ? 0 : (d.inMilliseconds / total).clamp(0.0, 1.0);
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
                                for (final span in [times.recap, times.intro]) ?span,
                                if (times.credits case final c?)
                                  (start: c.start, end: c.end.isFinite ? c.end : total / 1000),
                              ].map((x) => (part(_ms(x.start)), part(_ms(x.end)))).toList(),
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
        ),
      );
    },
  );
}

Duration _ms(double seconds) => Duration(milliseconds: (seconds * 1000).round());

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
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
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
