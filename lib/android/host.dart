// What the app asks of Android itself, through MainActivity's "watcher/android" channel: picture
// in picture, screen brightness, the connection type, links, the downloads notification, and the
// settings a self-test build is launched with. Every call is safe anywhere: off Android, or if
// Android refuses, it does nothing.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../downloads/downloads.dart';

const _channel = MethodChannel('watcher/android');

abstract final class AndroidHost {
  // True while the film shows in Android's own small window.
  static final pip = ValueNotifier<bool>(false);
  static void Function(bool wifi)? _onNetwork;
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
      }
      return null;
    });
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
    await SystemChrome.setPreferredOrientations(restingOrientations);
  }

  // A phone stays upright outside the fullscreen player; a tablet turns freely.
  static List<DeviceOrientation> get restingOrientations {
    final views = PlatformDispatcher.instance.views;
    if (views.isEmpty) return const [];
    final view = views.first;
    final shortest = view.physicalSize.shortestSide / view.devicePixelRatio;
    return shortest < 600
        ? const [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]
        : const [];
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

  // Tells the downloads whether the phone is on Wi-Fi now, and whenever that changes.
  static Future<void> watchNetwork(void Function(bool wifi) onChange) async {
    if (!Platform.isAndroid) return;
    _onNetwork = onChange;
    onChange(await _call<bool>('wifi') ?? false);
  }

  // Keeps the notification in step with the queue, at most once a second. While anything
  // downloads, Android keeps the app running in the background.
  static void watchDownloads(Downloads downloads) {
    if (!Platform.isAndroid) return;
    Timer? soon;
    var asked = false;
    var shown = false;
    void push() {
      final active = downloads.active.toList();
      if (active.isEmpty) {
        if (shown) unawaited(_call<void>('downloads', {'active': false}));
        shown = false;
        return;
      }
      if (!asked) {
        asked = true;
        unawaited(_call<void>('askNotifications'));
      }
      final share = active.fold(0.0, (n, d) => n + d.progress) / active.length;
      final waiting = downloads.waiting.length;
      final known = active.any((d) => d.total > 0 || d.pieces > 0);
      shown = true;
      unawaited(
        _call<void>('downloads', {
          'active': true,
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
