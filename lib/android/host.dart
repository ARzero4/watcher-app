// What the app asks of Android itself, through MainActivity's "watcher/android" channel: picture
// in picture, screen brightness, the volume buttons, the connection type, links, the downloads
// notification, and the settings a self-test build is launched with. Every call is safe anywhere: off Android, or if
// Android refuses, it does nothing.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../downloads/downloads.dart';

const _channel = MethodChannel('watcher/android');
const _installs = MethodChannel('watcher/install');

abstract final class AndroidHost {
  // True while the film shows in Android's own small window.
  static final pip = ValueNotifier<bool>(false);
  static void Function(bool wifi)? _onNetwork;
  // Counts each time the downloads notification is tapped; the app opens Downloads when it
  // changes. A tap that started the app is counted as soon as start() runs, so whoever listens
  // later should go there at once if it's already above 0.
  static final openDownloads = ValueNotifier<int>(0);
  // The player open now, given the phone's volume buttons when they'd do nothing more on their
  // own (true for up, false for down).
  static void Function(bool up)? onVolumeKey;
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
        case 'volumeKey':
          onVolumeKey?.call(call.arguments == true);
        case 'openDownloads':
          openDownloads.value++;
      }
      return null;
    });
    // A tap on the downloads notification that started the app waited for this.
    if (await _call<bool>('downloadsAsked') ?? false) openDownloads.value++;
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
    await SystemChrome.setPreferredOrientations(restingOrientations);
  }

  static int? _smallestWidth;

  // A phone stays upright outside the fullscreen player; a tablet turns freely. Measured from the
  // window once Flutter has it, so a foldable opened since counts as a tablet.
  static List<DeviceOrientation> get restingOrientations {
    final views = PlatformDispatcher.instance.views;
    final view = views.isEmpty ? null : views.first;
    final measured = view == null || view.physicalSize.isEmpty
        ? null
        : view.physicalSize.shortestSide / view.devicePixelRatio;
    final shortest = measured ?? _smallestWidth?.toDouble();
    if (shortest == null) return const [];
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

  static Future<bool> openLink(String url) async =>
      await _call<bool>('openLink', {'url': url}) ?? false;

  // Leaving the app while a film plays shrinks it into a small window, shaped like the film.
  static Future<void> setPip({required bool auto, int width = 16, int height = 9}) =>
      _call<void>('pip', {'auto': auto, 'width': width, 'height': height});

  static Future<bool> enterPip() async => await _call<bool>('enterPip') ?? false;

  static Future<double> brightness() async => await _call<double>('brightness') ?? 0.5;

  // -1 hands the screen back to the system's own brightness.
  static Future<void> setBrightness(double value) =>
      _call<void>('setBrightness', {'value': value});

  static Future<void> keepScreenOn(bool on) => _call<void>('keepScreenOn', {'on': on});

  // While the player is open, the phone's volume-up button raises the player's boost once the
  // phone's own volume is at its top, and volume-down lowers it while it's on. Otherwise the
  // buttons work as they always do.
  static Future<void> volumeKeys({required bool open, bool boosted = false}) =>
      _call<void>('volumeKeys', {'open': open, 'boosted': boosted});

  // Tells the downloads whether the phone is on Wi-Fi now, and whenever that changes.
  static Future<void> watchNetwork(void Function(bool wifi) onChange) async {
    if (!Platform.isAndroid) return;
    _onNetwork = onChange;
    onChange(await _call<bool>('wifi') ?? false);
  }

  // Keeps the notification in step with the queue, at most once a second. While anything
  // downloads, or waits to, Android keeps the app running in the background: a download held
  // back when Wi-Fi went couldn't start the service again from the background once it's back.
  static void watchDownloads(Downloads downloads) {
    if (!Platform.isAndroid) return;
    Timer? soon;
    var asked = false;
    var shown = false;
    void push() {
      final active = downloads.active.toList();
      final waiting = downloads.waiting.length;
      if (active.isEmpty && waiting == 0) {
        if (shown) unawaited(_call<void>('downloads', {'active': false}));
        shown = false;
        return;
      }
      if (!asked) {
        asked = true;
        unawaited(_call<void>('askNotifications'));
      }
      shown = true;
      if (active.isEmpty) {
        unawaited(
          _call<void>('downloads', {
            'active': true,
            'busy': false,
            'title': waiting == 1 ? '1 film waiting' : '$waiting films waiting',
            'text': downloads.mayDownload ? 'Starting soon' : 'Waiting for Wi-Fi',
            // No bar: nothing is moving.
            'progress': -2,
          }),
        );
        return;
      }
      final share = active.fold(0.0, (n, d) => n + d.progress) / active.length;
      final known = active.any((d) => d.total > 0 || d.pieces > 0);
      unawaited(
        _call<void>('downloads', {
          'active': true,
          'busy': true,
          'title': active.length == 1 ? active.first.title : '${active.length} films downloading',
          'text': [
            if (known) '${(share * 100).round()}%',
            '${bytes(downloads.speed)}/s',
            if (waiting > 0) '$waiting waiting',
          ].join(', '),
          'progress': known ? (share * 100).round() : -1,
        }),
      );
    }

    downloads.addListener(() {
      if (soon?.isActive ?? false) return;
      soon = Timer(const Duration(seconds: 1), push);
    });
    push();
  }
}
