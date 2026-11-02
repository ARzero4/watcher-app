// The player, as src/pages/WatchStream.jsx. The address holds only the title, episode and
// choice, so opening it again asks the add-ons again.
import 'dart:async';
import 'dart:io';

import 'dart:convert';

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
import 'engine.dart';
import 'player_menu.dart';
import 'prefs.dart';
import 'stream_info.dart';
import 'streams.dart' as s;
import 'torrents.dart';

const _stalled = Duration(seconds: 20); // the check found the host, so this is a slow start
const _torrentStalled = Duration(seconds: 60); // peers take a while to find
const _errorGrace = Duration(milliseconds: 1500);
const _hideAfter = Duration(seconds: 2);
const _upNextSeconds = 10;
const _noticeFor = Duration(seconds: 5);
const _osdFor = Duration(milliseconds: 1200);
const _subtitleBacks = {'none': null, 'soft': Color.fromRGBO(0, 0, 0, 0.55), 'solid': Tone.screen};
const _swipeSeconds = 90; // a swipe across the whole picture
const _dragStart = 16.0; // how far a finger moves before a drag counts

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
  late final String? ep = params['ep'];
  late final String saveAs = ep == null ? widget.slug : '${widget.slug}/$ep';
  late final String back = '/title/${widget.slug}';
  late final List<data.Season> seasons = ep == null ? const [] : app.catalogue.seasons(widget.slug);
  late final String? following = ep == null ? null : s.nextEpisode(seasons, ep!);

  final focus = FocusNode();
  final checks = <String, Future<bool?>>{};
  // What each stream's check said once it came back: false for one that didn't answer.
  final answered = <String, bool?>{};
  // The fastest a stream has arrived during this film, in bytes a second.
  double fastest = 0;

  // What "Best for you" weighs for this device: its screen, its connection so far, the sound
  // language, and how long this film or episode runs.
  Viewing get viewing {
    final display = View.of(context).display.size;
    final speed = prefs.number('netSpeed');
    return Viewing(
      language: prefs.get<String>('audioLang'),
      screen: display.shortestSide.round(),
      speed: speed > 0 ? speed : null,
      minutes: episodeMinutes ?? movie?.runtime,
    );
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
    final seen = double.tryParse(await engine.read('cache-speed')) ?? 0;
    if (seen > fastest) fastest = seen;
  }
  int loads = 0;
  final subs = <StreamSubscription<Object?>>[];
  s.StreamAnswer? answer;
  List<s.Stream> order = const [];
  int at = 0;
  final tried = <(String, String)>[];
  String notice = '';
  String osd = '';
  String tab = '';
  int? countdown;
  bool noSeek = false;
  bool started = false;
  bool playing = false;
  bool shown = true;
  bool fullscreen = false;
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
  Duration? dragTo;
  double tapAt = 0;
  double light = 0.5;

  // For the parts of the page that live in their own widgets.
  void refresh(VoidCallback change) => setState(change);

  s.Stream? get stream => at < order.length ? order[at] : null;
  bool get failed => answer != null && (answer!.error || (at >= order.length && answer != null));
  Player get player => engine.player;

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
        setState(() => playing = v);
        if (Platform.isAndroid) followPlaying(v);
        if (v) {
          countdown = null;
          nextTimer?.cancel();
        } else {
          keepPlace();
          save();
          reveal();
        }
      }),
      player.stream.duration.listen((d) {
        if (d > Duration.zero && !started) onStarted();
      }),
      // An error can arrive after the next stream has begun, so it counts only if nothing
      // has started a moment later.
      player.stream.error.listen((_) {
        if (started || answer == null || errorCheck?.isActive == true) return;
        errorCheck = Timer(_errorGrace, () {
          if (!started && mounted && stream != null) skipStream('It wouldn’t play');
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
    ]);
    // Development only: what the engine complained about, as a picture can't show it.
    if (shots.isNotEmpty) subs.add(player.stream.error.listen((e) => debugPrint('watcher-player $e')));
    saver = Timer.periodic(const Duration(seconds: 5), (_) {
      if (playing) save();
      unawaited(sampleSpeed());
    });
    ticker = Timer.periodic(const Duration(seconds: 1), (_) => readDetails());
    BackSteps.add(onBack);
    if (Platform.isAndroid) {
      AndroidHost.pip.addListener(onAndroidPip);
      life = AppLifecycleListener(onHide: onHidden);
      unawaited(AndroidHost.brightness().then((v) => light = v));
    }
    unawaited(begin());
  }

  // Android's back: the menu steps back first, then fullscreen ends, then the player closes.
  bool onBack() {
    if (tab.isNotEmpty) {
      setState(() => tab = menuParent[tab] ?? '');
      return true;
    }
    if (fullscreen) {
      unawaited(toggleFullscreen());
      return true;
    }
    return false;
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

  void onDragStart(DragStartDetails e) {
    dragFrom = e.localPosition;
    dragging = '';
    dragTo = null;
  }

  void onDragUpdate(DragUpdateDetails e) {
    final from = dragFrom;
    final size = context.size;
    if (from == null || size == null || size.isEmpty) return;
    final moved = e.localPosition - from;
    if (dragging.isEmpty) {
      if (moved.distance < _dragStart) return;
      if (moved.dx.abs() > moved.dy.abs()) {
        dragging = 'seek';
        dragBase = player.state.position.inMilliseconds / 1000;
      } else if (from.dx > size.width / 2) {
        dragging = 'volume';
        dragBase = prefs.number('volume');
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
        final level = ((dragBase + upright).clamp(0.0, 1.0) * 100).round() / 100;
        if (level != prefs.number('volume') || prefs.get<bool>('muted')) {
          setVolume(level);
        } else {
          // Already as far as it goes: still say where it is.
          flash('Volume ${(level * 100).round()}%');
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
  void restoreSubtitles() {
    final language = prefs.get<String>('subLang');
    final found = groups.where((g) => g.lang == language).firstOrNull;
    final wanted = chosen ?? found?.items.first;
    if (wanted != null) unawaited(pick(wanted));
  }

  Future<void> ask({bool again = false}) async {
    final m = movie;
    if (m == null) return;
    var found = await s.findStreams(app.api, m, ep, again: again);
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
    setState(() {
      answer = found;
      order = s.playOrder(found.streams, params['pick'], params['binge'], viewing: viewing);
      at = 0;
    });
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
    final run = ++loads;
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
    }
    stall = Timer(current.kind == 'torrent' ? _torrentStalled : _stalled, () {
      if (!started && mounted) skipStream('It took too long to start');
    });
    await engine.open(address, startAt, headers: current.headers, audio: current.audio);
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
  }

  Future<void> onStarted() async {
    stall?.cancel();
    setState(() => started = true);
    // A place saved on a longer copy can be past this one's end.
    if (startAt >= player.state.duration) {
      startAt = Duration.zero;
      await player.seek(Duration.zero);
    }
    restoreSubtitles();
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

  void keepPlace() {
    final now = player.state.position;
    if (now > Duration.zero) startAt = now;
  }

  // Gives up on this stream, keeping why for the list if nothing plays.
  void skipStream(String why) {
    keepPlace();
    final current = stream;
    tried.add((current?.name ?? 'A stream', why));
    setState(() => at++);
    if (stream != null) {
      say('$why. Trying the next stream.');
      unawaited(load());
    } else {
      unawaited(player.stop());
    }
  }

  // A stream that stopped mid-film opens again where it was; after a few drops in a row the
  // next stream gets a turn.
  int drops = 0;
  void reconnect() {
    keepPlace();
    save();
    if (++drops > 3) {
      drops = 0;
      return skipStream('The connection kept dropping');
    }
    say('The connection dropped. Picking up where it stopped…');
    unawaited(load());
  }

  void choose(int i) {
    keepPlace();
    save();
    setState(() {
      at = i;
      tab = '';
    });
    unawaited(load());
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
      if (mounted && playing && tab.isEmpty) setState(() => shown = false);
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

  void leave() => widget.router.go(back);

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

  void setVolume(double volume) {
    final level = volume.clamp(0.0, 1.0);
    prefs.set({'volume': level, 'muted': false});
    unawaited(engine.applyVolume());
    flash('Volume ${(level * 100).round()}%');
  }

  void toggleMute() {
    prefs.set({'muted': !prefs.get<bool>('muted')});
    unawaited(engine.applyVolume());
  }

  Future<void> toggleFullscreen() async {
    final next = !fullscreen;
    await setFullscreen(next);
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
      prefs.set({'subLang': ''});
      return player.setSubtitleTrack(SubtitleTrack.no());
    }
    if (subtitle.id.startsWith('track:')) {
      final id = subtitle.id.substring(6);
      final track = player.state.tracks.subtitle.firstWhere((t) => t.id == id);
      final language = track.language;
      if (language != null && language.isNotEmpty) prefs.set({'subLang': language});
      return player.setSubtitleTrack(track);
    }
    if (subtitle.lang != 'own') prefs.set({'subLang': subtitle.lang});
    final path = await s.fetchSubtitle(app.api, subtitle);
    if (path == null) return flash('That subtitle couldn’t load');
    await player.setSubtitleTrack(
      SubtitleTrack.uri(path, title: subtitle.label, language: subtitle.lang),
    );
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
    reveal();
    final key = e.logicalKey;
    final keys = HardwareKeyboard.instance;
    final by = keys.isControlPressed
        ? 60
        : keys.isShiftPressed
        ? 3
        : prefs.get<int>('skip');
    final speed = prefs.number('speed');
    final volume = prefs.number('volume');
    if (key == LogicalKeyboardKey.arrowLeft) {
      skipBy(-by);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      skipBy(by);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      setVolume(volume + 0.05);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      setVolume(volume - 0.05);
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
        'f': toggleFullscreen,
        'm': toggleMute,
        'p': togglePip,
        '[': () => setSpeed((speed - 0.25).clamp(0.25, 4)),
        ']': () => setSpeed((speed + 0.25).clamp(0.25, 4)),
        '=': () => setSpeed(1),
        'e': () => engine.stepFrame(1),
        'w': () => engine.stepFrame(-1),
        'v': () => pick(chosen != null ? null : groups.firstOrNull?.items.first),
        'g': () => moveSubtitles(-0.1),
        'h': () => moveSubtitles(0.1),
        'a': () => cyclePicture('aspect', aspects),
        'z': () => cyclePicture('zoom', zooms),
        'l': markLoop,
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
      setVolume(prefs.number('volume') - wheel.sign * 0.05);
      wheel = 0;
    });
  }

  @override
  void dispose() {
    save();
    // The connection's speed carries on to the next film, leaning on the newest.
    if (fastest > 0) {
      final before = prefs.number('netSpeed');
      prefs.set({'netSpeed': before > 0 ? before * 0.6 + fastest * 0.4 : fastest});
    }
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
    ]) {
      t?.cancel();
    }
    for (final sub in subs) {
      unawaited(sub.cancel());
    }
    BackSteps.remove(onBack);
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
    if (fullscreen) unawaited(setFullscreen(false));
    focus.dispose();
    unawaited(engine.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    if (m == null) return NotFoundPage(router: widget.router);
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
    return Focus(
      focusNode: focus,
      autofocus: true,
      onKeyEvent: onKey,
      child: MouseRegion(
        cursor: shown ? SystemMouseCursors.basic : SystemMouseCursors.none,
        onHover: (_) => reveal(),
        child: Listener(
          onPointerSignal: onWheel,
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
                    onPanStart: onDragStart,
                    onPanUpdate: onDragUpdate,
                    onPanEnd: (_) => onDragEnd(),
                    onPanCancel: onDragEnd,
                  )
                else
                  GestureDetector(behavior: HitTestBehavior.opaque, onTap: onClick),
                ListenableBuilder(
                  listenable: prefs,
                  builder: (_, _) => _Subtitles(page: this, size: size),
                ),
                if (shown || !playing) ...[
                  if (pip)
                    _PipBar(page: this)
                  else ...[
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
                if (tab.isNotEmpty) PlayerMenu(page: this),
                if (failed) _Failed(page: this),
                if (countdown != null && nextHref != null) _UpNext(page: this),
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
    final fit = switch (p.get<String>('fit')) {
      'cover' => BoxFit.cover,
      'fill' => BoxFit.fill,
      _ => BoxFit.contain,
    };
    return StreamBuilder<VideoParams>(
      stream: page.player.stream.videoParams,
      builder: (_, snapshot) {
        final v = snapshot.data ?? page.player.state.videoParams;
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
    padding: const EdgeInsets.fromLTRB(Space.s6, Space.s5, Space.s6, Space.s16),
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
          child: Text(
            '$by',
            style: textStyle(size: 8, weight: 700, height: 1),
          ),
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
    final tab = page.tab;
    final inSubtitles = const ['subtitles', 'versions', 'timing', 'style'].contains(tab);
    void menu(String view, bool inMenu) {
      page.refresh(() => page.tab = inMenu ? '' : view);
      page.reveal();
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(Space.s3, Space.s16, Space.s3, Space.s3),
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
              Expanded(child: _Times(page: page)),
              // A phone's row is full; Audio is also in the settings menu.
              if (!(phone && touchOf(context)))
                _Tool(
                  icon: Icons.graphic_eq,
                  label: 'Audio track',
                  on: tab == 'audio',
                  onTap: () => menu('audio', tab == 'audio'),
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
      return Text(
        '${formatClock(state.position.inSeconds)} / ${formatClock(state.duration.inSeconds)}',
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
            onHorizontalDragStart: page.noSeek || !touch
                ? null
                : (e) => follow(e.localPosition.dx),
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

class _Failed extends StatelessWidget {
  const _Failed({required this.page});

  final WatchPageState page;

  @override
  Widget build(BuildContext context) {
    final any = page.answer?.streams.isNotEmpty ?? false;
    return Container(
      color: const Color.fromRGBO(0, 0, 0, 0.88),
      padding: EdgeInsets.all(edge(MediaQuery.sizeOf(context).width)),
      alignment: Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'This didn’t play',
            style: const TextStyle(
              fontFamily: Face.display,
              fontSize: 64,
              fontVariations: [FontVariation.weight(700)],
              height: 0.95,
              color: Tone.print,
            ),
          ),
          const SizedBox(height: Space.s5),
          Text(
            any ? 'None of the streams for this would play.' : 'Nothing can play this here yet.',
            style: textStyle(color: Tone.silver),
          ),
          if (page.tried.isNotEmpty) ...[
            const SizedBox(height: Space.s3),
            for (final (name, why) in page.tried)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '$name: $why',
                  style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                ),
              ),
          ],
          const SizedBox(height: Space.s5),
          Wrap(
            spacing: Space.s6,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PlayButton(label: 'Try again', onTap: page.again),
              LinkButton(label: 'Choose another stream', onTap: page.leave),
            ],
          ),
        ],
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
          'Next episode starts in ${page.countdown} seconds',
          style: textStyle(size: TypeSize.fs15),
        ),
        const SizedBox(height: Space.s5),
        Text(
          s.episodeLabel(page.following!),
          style: const TextStyle(
            fontFamily: Face.display,
            fontSize: 64,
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
