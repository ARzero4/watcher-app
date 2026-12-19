// What the app asks of Android itself, through MainActivity's "watcher/android" channel: picture
// in picture, screen brightness, the volume buttons, the connection type, links, the downloads
// notification, video files other apps open Watcher with, whether the screen shows HDR, a TV's
// refresh rate matched to the film, the TV's Continue watching row, and the settings a self-test
// build is launched with. Every call is safe anywhere: off Android, or if
// Android refuses, it does nothing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:path_provider/path_provider.dart';

import '../data/catalogue.dart' as data;
import '../data/series_alerts.dart';
import '../data/store.dart';
import '../design/tokens.dart' show onTv;
import '../downloads/downloads.dart';
import '../player/net_speed.dart' show NetworkNow, network;
import '../player/opened_file.dart';
import '../player/streams.dart' show watchHref;
import 'new_episodes.dart';
import 'notify_ask.dart';
import 'watch_next.dart';

// The daily job's own entry point when Watcher isn't running (EpisodeJob.kt), exported so it's
// built into the app with everything else.
export 'episode_check.dart' show episodeCheck;

const _channel = MethodChannel('watcher/android');
const _installs = MethodChannel('watcher/install');

abstract final class AndroidHost {
  // True while the film shows in Android's own small window.
  static final pip = ValueNotifier<bool>(false);
  static void Function(bool wifi)? _onNetwork;
  // A press of the downloads notification's Pause all ('pause') or Resume ('resume').
  static void Function(String what)? _onDownloadsButton;
  // Android's daily job asks for a look for new episodes (watchNewEpisodes).
  static Future<void> Function()? _onCheckEpisodes;
  // True while a VPN that says it's metered hides which network is under it: downloads waiting
  // for Wi-Fi say the VPN is why.
  static final vpnMetered = ValueNotifier<bool>(false);
  // Counts each time the downloads notification is tapped; the app opens Downloads when it
  // changes. A tap that started the app is counted as soon as start() runs, so whoever listens
  // later should go there at once if it's already above 0.
  static final openDownloads = ValueNotifier<int>(0);
  // A place in Watcher to go to (a film's player, say), from a tap on the TV's Continue watching
  // row, checked to be one of Watcher's own (watch_next.dart). Whoever goes there sets it back
  // to null; one that started the app is set as soon as start() runs.
  static final openPlace = ValueNotifier<String?>(null);

  // A place for the shell.
  static void _place(String? place) {
    if (place == null) return;
    openPlace.value = place;
  }

  // The player open now, given the phone's volume buttons when they'd do nothing more on their
  // own (true for up, false for down).
  static void Function(bool up)? onVolumeKey;
  // Whether something here opens a web link (a trailer): false on a TV with no browser or
  // YouTube app, where trailer buttons are left out. Known from start().
  static bool linksOpen = true;
  // The WATCHER_ settings a self-test build was launched with (adb shell am start --es ...).
  static Map<String, String> launchSettings = const {};

  static Future<T?> _call<T>(String method, [Map<String, Object?>? args]) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  // Called once at the start, before anything reads the launch settings.
  static Future<void> start({required bool selfTest}) async {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'pip':
          pip.value = call.arguments == true;
        case 'network':
          _onNetwork?.call(call.arguments == true);
        case 'networkInfo':
          _heardNetwork(call.arguments);
        case 'volumeKey':
          onVolumeKey?.call(call.arguments == true);
        case 'openDownloads':
          openDownloads.value++;
        case 'openPlace':
          _place(placeFrom(call.arguments));
        case 'openFile':
          OpenedFiles.heard(call.arguments);
        case 'checkEpisodes':
          await _onCheckEpisodes?.call();
        case 'downloadsButton':
          if (call.arguments case final String what) _onDownloadsButton?.call(what);
      }
      return null;
    });
    // A tap on the downloads notification that started the app waited for this.
    if (await _call<bool>('downloadsAsked') ?? false) openDownloads.value++;
    // So did a title tapped in the TV's Continue watching row.
    _place(placeFrom(await _call<String>('placeAsked')));
    // So did a video file another app opened Watcher with; the shell plays it once it's up.
    OpenedFiles.closer = (id) => unawaited(_call<void>('closeFile', {'id': id}));
    OpenedFiles.heard(await _call<Object?>('openedFile'));
    if (selfTest) {
      final found = await _call<Map<Object?, Object?>>('launchSettings') ?? const {};
      launchSettings = {for (final e in found.entries) '${e.key}': '${e.value}'};
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Color(0x00000000),
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Color(0x00000000),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
    // Before the first frame Flutter may not have measured its window yet, and a tablet read as
    // 0 wide would be held upright. Android's own setting is known from the start.
    _smallestWidth = await _call<int>('smallestWidth');
    await measure();
    onTv = await _call<bool>('isTv') ?? false;
    // Whether notifications are on, for Settings' line; nothing is asked here.
    NotifyAsk.shared.watch();
    linksOpen = await _call<bool>('linksOpen') ?? true;
    await SystemChrome.setPreferredOrientations(restingOrientations);
  }

  static int? _smallestWidth;
  // The whole screen's short side in dp, which split screen and picture in picture don't shrink.
  static double? _deviceShortest;

  // Measures the whole screen again, as a foldable may have been opened or closed since.
  static Future<void> measure() async {
    final dp = await _call<int>('deviceSmallestWidth');
    if (dp != null && dp > 0) _deviceShortest = dp.toDouble();
  }

  // A phone stays upright outside the fullscreen player; a tablet turns freely. Told by the whole
  // screen, not the window: a tablet's player left from split screen or the small window would
  // otherwise measure as a phone and hold the tablet upright.
  static List<DeviceOrientation> get restingOrientations =>
      orientationsFor(shortest: _deviceShortest ?? _displayShortest ?? _smallestWidth?.toDouble());

  // The screen Flutter is drawn on, whole, before the device has been asked.
  static double? get _displayShortest {
    try {
      final views = PlatformDispatcher.instance.views;
      if (views.isEmpty) return null;
      final display = views.first.display;
      if (display.size.isEmpty || display.devicePixelRatio <= 0) return null;
      return display.size.shortestSide / display.devicePixelRatio;
    } on Object {
      // Not told of its screen yet.
      return null;
    }
  }

  @visibleForTesting
  static List<DeviceOrientation> orientationsFor({required double? shortest}) {
    // A TV is as it's set up; it never turns.
    if (shortest == null || onTv) return const [];
    return shortest < 600
        ? const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]
        : const [];
  }

  // Back on Home puts Watcher in the background rather than closing it, so downloads carry on.
  static Future<bool> toBack() async => await _call<bool>('toBack') ?? false;

  // Tells MainActivity that Dart now listens for install answers (lib/shell/update_check.dart
  // sets that up), so one that arrived as the app started is handed over.
  static Future<void> installsReady() async {
    if (!Platform.isAndroid) return;
    try {
      await _installs.invokeMethod<void>('ready');
    } on PlatformException {
      // Nothing waiting.
    } on MissingPluginException {
      // Nothing waiting.
    }
  }

  static Future<String?> nativeLibraryDir() => _call<String>('nativeLibraryDir');

  // A folder for downloads from Android's folder picker: its path, '' for one that isn't on
  // the phone or its SD card (a cloud's), or null when none was chosen. [onCard] when the folder
  // chosen was on an SD card before Android 11, which lets Watcher write only in its own folder
  // there: that folder is given instead.
  static Future<({String path, bool onCard})?> chooseFolder() async {
    final said = await _call<String>('chooseFolder');
    if (said == null) return null;
    const card = 'card:';
    return said.startsWith(card)
        ? (path: said.substring(card.length), onCard: true)
        : (path: said, onCard: false);
  }

  // Asks for access to write outside Watcher's own storage (the storage permission, or "All
  // files access" from Android 11): true once it's held.
  static Future<bool> askStorage() async => await _call<bool>('askStorage') ?? false;

  // Whether Watcher's notifications show, and whether Android would ask for them (13 on, not
  // granted yet). Null off Android.
  static Future<({bool on, bool canAsk})?> notifications() async {
    final said = await _call<Map<Object?, Object?>>('notifications');
    if (said == null) return null;
    return (on: said['on'] == true, canAsk: said['canAsk'] == true);
  }

  // Android's own question: 'granted', 'denied', or 'blocked' when Android won't ask any more.
  static Future<String?> askNotifications() => _call<String>('askNotifications');

  // Watcher's page in Android's notification settings: false when none opened.
  static Future<bool> notificationSettings() async =>
      await _call<bool>('notificationSettings') ?? false;

  // Lets gallery and file apps see a finished download.
  static void scanFile(String path) => unawaited(_call<void>('scanFile', {'path': path}));

  // Shows a finished download in gallery and file apps, when it was saved to a folder of the
  // phone's own: by where it is, not where downloads go now. Only the film: a sound saved beside
  // it would show as a video with no picture.
  static Future<void> showInGallery(Download d) async {
    if (!Platform.isAndroid || await Downloads.inOwnStorage(d.file)) return;
    scanFile(d.file);
  }

  static Future<bool> openLink(String url) async =>
      await _call<bool>('openLink', {'url': url}) ?? false;

  // Leaving the app while a film plays shrinks it into a small window, shaped like the film.
  static Future<void> setPip({required bool auto, int width = 16, int height = 9}) =>
      _call<void>('pip', {'auto': auto, 'width': width, 'height': height});

  static Future<bool> enterPip() async => await _call<bool>('enterPip') ?? false;

  static Future<double> brightness() async => await _call<double>('brightness') ?? 0.5;

  // Whether this screen shows HDR (player/screen_hdr.dart).
  static Future<bool> hdrScreen() async => await _call<bool>('hdrScreen') ?? false;

  // -1 hands the screen back to the system's own brightness.
  static Future<void> setBrightness(double value) => _call<void>('setBrightness', {'value': value});

  // The screen switched to a refresh rate the film's frames fit (24 Hz on a TV, 120 rather than
  // 90 on a phone, for a film at 24 frames a second), as the device's own setting for matching
  // the content's frame rate allows (Android 11 on). True when the screen fits the film now, or
  // will once it has switched; on a TV the switch can leave the screen black for a moment.
  // [clearFrameRate] hands the screen back to the system's mode. Outside a film the app asks for
  // no rate of its own.
  static Future<bool> matchFrameRate(double fps) async {
    if (!Platform.isAndroid || !fps.isFinite || fps <= 0) return false;
    return await _call<bool>('matchFrameRate', {'fps': fps}) ?? false;
  }

  static Future<void> clearFrameRate() async {
    if (!Platform.isAndroid) return;
    await _call<void>('clearFrameRate');
  }

  // [network]: the film comes over the network, so Wi-Fi is also kept out of power saving while
  // it plays. A downloaded film only keeps the screen on.
  static Future<void> keepScreenOn(bool on, {bool network = true}) =>
      _call<void>('keepScreenOn', {'on': on, 'network': network});

  // While the player is open and [boosted] (the player's own volume is in use), the phone's
  // volume buttons step the player's own volume first (volume_boost.dart), and the phone's only
  // past its ends; without it, volume-up goes to the player once the phone's own volume is at
  // its top. With the player closed the buttons work as they always do.
  static Future<void> volumeKeys({required bool open, bool boosted = false}) =>
      _call<void>('volumeKeys', {'open': open, 'boosted': boosted});

  // Tells the downloads whether the phone is on Wi-Fi now, and whenever that changes. The player
  // hears more (net_speed.dart's network): which network it is, whether Android counts it as
  // metered, whether Data Saver is on for Watcher there, and Android's own estimate of its speed.
  static Future<void> watchNetwork(void Function(bool wifi) onChange) async {
    if (!Platform.isAndroid) return;
    _onNetwork = onChange;
    onChange(await _call<bool>('wifi') ?? false);
    _heardNetwork(await _call<Object?>('networkInfo'));
  }

  static void _heardNetwork(Object? info) {
    if (info is! Map || info['key'] is! String) return;
    final down = info['down'];
    network.value = NetworkNow(
      key: info['key'] as String,
      metered: info['metered'] == true,
      // Android says kilobits a second; the player counts bytes.
      down: down is num && down > 0 ? down * 1000 / 8 : null,
      known: true,
      dataSaver: info['dataSaver'] == true,
    );
    vpnMetered.value = info['vpnMetered'] == true;
  }

  static bool _watchingContinue = false;
  static void Function()? _pushContinue;

  // On a TV, the TV's own Continue watching row on its home screen keeps in step with Watcher's:
  // a title is added or moved on as its place is saved, and goes once it's finished or cleared.
  // A film playing saves its place every few seconds, which reaches the TV at most every half
  // minute; anything else that changes the list, or a newer catalogue ([catalogueChanged]), a
  // moment after. Signing out empties it, as a TV is often shared, and it stays empty until
  // someone signs in again ([signedIn] says). Called once signed in; again, it only looks again.
  static void watchContinue(
    Store store,
    data.Title? Function(String slug) titleOf, {
    Listenable? signOuts,
    bool Function()? signedIn,
    Listenable? catalogueChanged,
  }) {
    if (!Platform.isAndroid || !onTv) return;
    if (_watchingContinue) {
      _pushContinue?.call();
      return;
    }
    _watchingContinue = true;
    Timer? soon;
    String? sent;
    void push() {
      soon = null;
      final out = signedIn != null && !signedIn();
      final watching = out ? const <Map<String, dynamic>>[] : store.continueWatching;
      final entries = watchNextEntries(watching, titleOf);
      // None known while there's something to continue: the catalogue can't be read just now,
      // and the TV's row is left as it was rather than emptied.
      if (entries.isEmpty && watching.isNotEmpty) return;
      final now = jsonEncode(entries);
      if (now == sent) return;
      sent = now;
      unawaited(_call<void>('watchNext', {'entries': entries}));
    }

    void after(Duration wait) {
      if (soon?.isActive ?? false) return;
      soon = Timer(wait, push);
    }

    _pushContinue = push;
    store.addListener(() {
      // A change to the list itself goes soon, even when a playing film's wait is under way.
      soon?.cancel();
      soon = null;
      after(const Duration(seconds: 2));
    });
    store.progressTicks.addListener(() => after(const Duration(seconds: 30)));
    catalogueChanged?.addListener(() => after(const Duration(seconds: 2)));
    // Signed out: the row empties at once.
    signOuts?.addListener(() {
      soon?.cancel();
      push();
    });
    push();
  }

  static bool _watchingEpisodes = false;
  static NewEpisodeAlerts? _episodeAlerts;

  // Another account signed in here: its own record of the episodes told (App.belongTo), not
  // the last one's. [empty]: that file couldn't be put aside, and is still the last one's.
  static void reloadEpisodeAlerts({bool empty = false}) => _episodeAlerts?.reload(empty: empty);

  // On a phone or tablet, a notification for new episodes of the series followed
  // (new_episodes.dart), looked for when a newer catalogue takes over and once a day by Android's
  // job while Watcher runs in the background, never while it's on screen. [refresh] fetches a
  // newer catalogue and puts it in place if it can. Called once signed in; again does nothing.
  // Android's daily job runs only while the alerts are on and someone is signed in.
  static void watchNewEpisodes(
    Store store,
    data.Catalogue Function() catalogue,
    Listenable catalogueChanged, {
    required Future<void> Function() refresh,
    Listenable? signOuts,
    bool Function()? signedIn,
  }) {
    if (!Platform.isAndroid || onTv) return;
    bool still() => signedIn?.call() ?? true;
    // Signed in (again): the job is wanted if the alerts are on.
    _episodeJob(SeriesAlerts.shared.on);
    if (_watchingEpisodes) return;
    _watchingEpisodes = true;
    // Alerts turned on while signed out wait for the next sign-in.
    SeriesAlerts.shared.addListener(() => _episodeJob(SeriesAlerts.shared.on && still()));
    // Signed out, or this device refused (App.stopSync): no daily look until someone signs in.
    signOuts?.addListener(() => _episodeJob(false));
    final alerts = _episodeAlerts = NewEpisodeAlerts(
      File('${store.file.parent.path}/episode-alerts.json'),
    );
    void look() {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
      // Nothing is told for an account gone from here (the job may still wake before it's let go).
      if (!still()) return;
      final EpisodeNote? note;
      try {
        note = alerts.look(store, catalogue());
      } on Object {
        // The catalogue can't be read just now: looked at next time.
        return;
      }
      // Turned off in Settings: what came is counted as told all the same, so turning it on
      // again doesn't bring a backlog.
      if (note == null || !SeriesAlerts.shared.on) return;
      unawaited(
        _call<void>('newEpisodes', {'title': note.title, 'text': note.text, 'place': note.place}),
      );
    }

    catalogueChanged.addListener(look);
    _onCheckEpisodes = () async {
      if (!still()) return;
      try {
        await refresh().timeout(const Duration(minutes: 2));
      } on Object {
        // No newer catalogue: the one here is looked at.
      }
      // A newer one takes over a moment after it's here, and is looked at then too.
      await Future<void>.delayed(const Duration(seconds: 5));
      look();
    };
    // The first look notes the time, so only episodes from then on are told. Notifications are
    // never asked for here: only right after Notify or a download (notify_ask.dart).
    void start() {
      if (alerts.since == null) {
        try {
          alerts.look(store, catalogue());
        } on Object {
          // Noted next time.
        }
      }
    }

    store.addListener(start);
    start();
  }

  static bool? _jobOn;

  static void _episodeJob(bool on) {
    if (_jobOn == on) return;
    _jobOn = on;
    unawaited(_call<void>(on ? 'watchEpisodes' : 'stopEpisodes'));
  }

  // A change to the downloads notification's speed alone is said at most this often; the same
  // notification is told again after [_sayAgain].
  static const _speedEvery = Duration(seconds: 3);
  static const _sayAgain = Duration(seconds: 60);

  // Why Android stopped the downloads, from the note DownloadService or DownloadJob left.
  @visibleForTesting
  static String heldReason(String note) => note.trim() == 'user'
      ? 'Downloads were stopped from Android’s list of running apps. Resume them to carry on.'
      : 'Android stopped downloads after six hours in the background today. Resume them to carry on.';

  // Keeps the notification in step with the queue, at most once a second, and only when what it
  // says changes: the percentage or the count at once, the speed alone at most every few
  // seconds, as rebuilding the notification each second costs Android more than it shows. While
  // anything downloads, or waits to (a failed one waiting to be tried again by itself too),
  // Android keeps the app running in the background: from Android 12 the service can't be started
  // again from the background once there's something to do. Waiting for Wi-Fi is the exception
  // from Android 15, which counts the six hours while the service waits as well
  // (DownloadService). From Android 14 a job the viewer started does the service's part instead
  // (DownloadJob): no daily limit, and it waits for Wi-Fi itself, starting again once Wi-Fi is
  // back.
  static void watchDownloads(Downloads downloads) {
    if (!Platform.isAndroid) return;
    Timer? soon;
    var shown = false;
    // What the notification was last told, that without its speed, and when.
    Map<String, Object?>? sent;
    String? sentRest;
    final since = Stopwatch();
    // Everything was paused from the notification's Pause all: it stays, with Resume, until
    // something moves again.
    var pausedThere = false;
    Map<String, Object?>? pausedNote;
    _onDownloadsButton = (what) {
      if (what == 'pause') {
        pausedThere = true;
        downloads.pauseAll();
      } else if (what == 'resume') {
        pausedThere = false;
        downloads.resumeAll();
      }
    };
    // Resume on the "paused" notification, which outlives the app, opens it: they're resumed
    // once they're here.
    unawaited(
      _call<bool>('resumeAsked').then((asked) {
        if (asked ?? false) _onDownloadsButton?.call('resume');
      }),
    );
    // Downloads finished before now, so only one that finishes from here on is told.
    final told = {
      for (final d in downloads.items)
        if (d.state == DownloadState.done) d.id,
    };
    // [rest] is what it says leaving out the speed. When only the speed changed, that's said
    // every few seconds; anything else that changed is said at once. The same is told again after
    // a minute all the same, which also has Android take its locks again should they have lapsed.
    void send(Map<String, Object?> now, {required String rest}) {
      final elapsed = since.elapsed;
      if (sent != null && elapsed < _sayAgain) {
        if (mapEquals(sent, now) || rest == sentRest && elapsed < _speedEvery) return;
      }
      sent = now;
      sentRest = rest;
      since
        ..reset()
        ..start();
      unawaited(_call<void>('downloads', now));
    }

    // Android 15 gives the downloads' service six hours a day in the background. When they're up,
    // DownloadService stops and leaves this note in the app's files (its onTimeout), and the
    // queue pauses with the reason, rather than carrying on unseen until Android stops the app.
    // The downloads' job (Android 14 on) leaves "user" in it when the viewer stopped it from
    // Android's list of running apps. One left from before this start is old news: opening the
    // app gives the hours back.
    File? timedOut;
    unawaited(
      getApplicationSupportDirectory().then((dir) {
        final note = File('${dir.path}/downloads-timed-out');
        try {
          note.deleteSync();
        } on FileSystemException {
          // None left.
        }
        timedOut = note;
      }, onError: (Object _) {}),
    );
    void push() {
      // A film that finished while Watcher was away from the screen is told in a notification
      // that opens it. On screen, the Downloads page says so.
      for (final d in downloads.items) {
        if (d.state != DownloadState.done || !told.add(d.id)) continue;
        if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) continue;
        unawaited(
          _call<void>('downloadDone', {
            'key': d.id,
            'title': d.ep == null ? d.title : '${d.title}, ${d.label.split(', ').first}',
            'place': watchHref(d.slug, d.ep),
          }),
        );
      }
      if (timedOut case final note? when note.existsSync()) {
        var said = '';
        try {
          said = note.readAsStringSync();
          note.deleteSync();
        } on FileSystemException {
          // Seen once is enough.
        }
        downloads.holdFor(heldReason(said));
      }
      final active = downloads.active.toList();
      final queued = downloads.waiting.length;
      final waiting = queued + downloads.retrying.length;
      // Nothing can move until Wi-Fi, or any connection, is back. Android starts the downloads'
      // job again by itself once its network is there (Android 14 on).
      final stuck = !downloads.mayDownload || !downloads.online;
      if (active.isEmpty && waiting == 0) {
        final paused = downloads.items.where((d) => d.state == DownloadState.paused).length;
        if (pausedThere && paused > 0) {
          final now = <String, Object?>{
            'active': false,
            'paused': true,
            'title': paused == 1 ? '1 download paused' : '$paused downloads paused',
            'text': 'Resume carries on where they stopped',
          };
          if (!mapEquals(now, pausedNote)) unawaited(_call<void>('downloads', now));
          pausedNote = now;
        } else if (shown || pausedNote != null) {
          unawaited(_call<void>('downloads', {'active': false}));
          pausedNote = null;
        }
        shown = false;
        sent = null;
        return;
      }
      pausedThere = false;
      pausedNote = null;
      shown = true;
      if (active.isEmpty) {
        final now = <String, Object?>{
          'active': true,
          'busy': false,
          'title': waiting == 1 ? '1 film waiting' : '$waiting films waiting',
          'text': !downloads.mayDownload
              ? (downloads.vpnMetered
                    ? 'Waiting for Wi-Fi (VPN counted as mobile data)'
                    : 'Waiting for Wi-Fi')
              : !downloads.online
              ? 'Waiting for a connection'
              : queued > 0
              ? 'Starting soon'
              : 'Trying again soon',
          // No bar: nothing is moving.
          'progress': -2,
          'idle': stuck,
          'wifiOnly': downloads.wifiOnly,
          'pause': queued > 0,
        };
        send(now, rest: '$now');
        return;
      }
      final share = active.fold(0.0, (n, d) => n + d.progress) / active.length;
      final known = active.any((d) => d.total > 0 || d.pieces > 0);
      String text({required bool speed}) => [
        if (known) '${(share * 100).round()}%',
        if (speed) '${bytes(downloads.speed)}/s',
        if (waiting > 0) '$waiting waiting',
      ].join(', ');
      final now = <String, Object?>{
        'active': true,
        'busy': true,
        'title': active.length == 1 ? active.first.title : '${active.length} films downloading',
        'text': text(speed: true),
        'progress': known ? (share * 100).round() : -1,
        'wifiOnly': downloads.wifiOnly,
        'pause': true,
      };
      send(now, rest: '${{...now, 'text': text(speed: false)}}');
    }

    downloads.addListener(() {
      if (soon?.isActive ?? false) return;
      soon = Timer(const Duration(seconds: 1), push);
    });
    // Whether there's a connection at all, as Android says (watchNetwork): downloads wait for one
    // rather than use up their tries, and go again as soon as it's back.
    void connection() {
      if (network.value.known) downloads.setConnection(network.value.key);
    }

    network.addListener(connection);
    connection();
    void vpn() => downloads.setVpnMetered(vpnMetered.value);
    vpnMetered.addListener(vpn);
    vpn();
    push();
  }
}
