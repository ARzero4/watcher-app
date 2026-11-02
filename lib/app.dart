// What every screen shares.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'access/access_client.dart';
import 'data/catalogue.dart';
import 'data/catalogue_file.dart';
import 'data/library.dart';
import 'data/store.dart';
import 'downloads/downloads.dart';
import 'player/prefs.dart';
import 'player/torrents.dart';
import 'shell/update_check.dart';

class App {
  App._(this.api, this.store, this.imageCache, this.databasePath, this.file);

  final Api api;
  final Store store;
  final Directory imageCache;
  final String databasePath;
  final CatalogueFile file;
  Catalogue? _catalogue;
  // True while a signed-in device can't reach Watcher. Downloads keep playing, with no time
  // limit, and the app reconnects by itself.
  final offline = ValueNotifier<bool>(false);
  // Whether a newer Watcher has been released; looked up at most once a day.
  final updates = UpdateCheck();

  // Open only once the device is signed in: that's when the file is available to it.
  Catalogue get catalogue => _catalogue ??= Catalogue(databasePath);
  late final Library library = Library(databasePath, catalogue);
  late final Downloads downloads = Downloads(File('${store.file.parent.path}/downloads.json'))
    ..language = playerPrefs.get<String>('audioLang');
  late final PlayerPrefs playerPrefs = PlayerPrefs(File('${store.file.parent.path}/player.json'));

  // The account's copy of the list and progress. A failure waits for the next change or start.
  Timer? _pending;
  bool _sending = false;
  AppLifecycleListener? _foreground;
  DateTime _pulled = DateTime(2000);

  Future<void> pullSync() async {
    _pulled = DateTime.now();
    final hosts = await api.send('GET', '/v1/torrent-hosts');
    if (hosts.ok) Torrents.sites = (hosts.data['hosts'] as List? ?? const []).cast<String>();
    final answer = await api.send('GET', '/v1/sync');
    if (answer.ok) {
      store.merge(answer.data);
      library.rank(store.region);
    }
    store
      ..removeListener(_pushSoon)
      ..addListener(_pushSoon);
    // Coming back to the app takes in what the other device did meanwhile.
    _foreground ??= AppLifecycleListener(
      onResume: () {
        if (DateTime.now().difference(_pulled) > const Duration(seconds: 30)) {
          unawaited(pullSync());
        }
      },
    );
    _pushSoon();
  }

  void _pushSoon() {
    if (!store.unsent) return;
    _pending?.cancel();
    _pending = Timer(const Duration(seconds: 3), _push);
  }

  // One send at a time, each after taking in the account's latest copy, so the PC and the phone
  // never overwrite each other. A change made while sending is sent next.
  Future<void> _push() async {
    if (_sending) return;
    _sending = true;
    try {
      while (store.unsent) {
        final latest = await api.send('GET', '/v1/sync');
        if (!latest.ok) return;
        store.merge(latest.data);
        if (!store.unsent) return;
        final sending = store.version;
        final answer = await api.send('PUT', '/v1/sync', body: store.toSync());
        if (!answer.ok) return;
        if (sending == store.version) store.markSent();
      }
    } finally {
      _sending = false;
    }
  }

  // The Windows uninstaller runs `watcher.exe --uninstall`, so downloaded films and everything
  // else Watcher kept go with the app, as they do on a phone. Only files Watcher saved itself
  // are deleted, never a folder someone chose for downloads.
  static Future<void> removeEverything() async {
    final support = await getApplicationSupportDirectory();
    final cache = await getApplicationCacheDirectory();
    try {
      final saved = jsonDecode(await File('${support.path}/downloads.json').readAsString());
      for (final j in ((saved as Map<String, dynamic>)['items'] as List? ?? const [])) {
        await Downloads.deleteFiles(Download.fromJson(j as Map<String, dynamic>));
      }
      final films = (await getDownloadsDirectory())?.path;
      if (films != null) await _deleteIfEmpty(Directory('$films${Platform.pathSeparator}Watcher'));
    } on Object {
      // Nothing was downloaded, or the list can't be read: the films stay where they are.
    }
    for (final dir in [
      support,
      cache,
      Directory('${(await getTemporaryDirectory()).path}/watcher-torrents'),
    ]) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // Already gone.
      }
    }
    // The company folders above them (dev.abhiman), when nothing else is inside.
    await _deleteIfEmpty(support.parent);
    await _deleteIfEmpty(cache.parent);
  }

  static Future<void> _deleteIfEmpty(Directory dir) async {
    try {
      if (await dir.list().isEmpty) await dir.delete();
    } on FileSystemException {
      // Missing, or still in use.
    }
  }

  static Future<App> start() async {
    final support = await getApplicationSupportDirectory();
    final cache = Directory('${(await getApplicationCacheDirectory()).path}/images');
    await cache.create(recursive: true);
    final device = await ThisDevice.find();
    final info = await PackageInfo.fromPlatform();
    final api = Api(
      SecureVault(),
      device,
      app: '${info.version} ${device?.platform ?? Platform.operatingSystem}',
    );
    final path = Platform.environment['WATCHER_DB'] ?? '${support.path}/watcher.db';
    final file = CatalogueFile(api, path);
    await file.adoptUpdate();
    final saved = Platform.environment['WATCHER_STORE'] ?? '${support.path}/watcher.json';
    return App._(api, Store(File(saved)), cache, path, file);
  }
}

late final App app;
