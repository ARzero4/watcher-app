// What every screen shares.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:path_provider/path_provider.dart';

import 'access/access_client.dart';
import 'data/catalogue.dart';
import 'data/catalogue_file.dart';
import 'data/library.dart';
import 'data/store.dart';
import 'downloads/downloads.dart';
import 'player/prefs.dart';
import 'player/torrents.dart';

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

  // Open only once the device is signed in: that's when the file is available to it.
  Catalogue get catalogue => _catalogue ??= Catalogue(databasePath);
  late final Library library = Library(databasePath, catalogue);
  late final Downloads downloads = Downloads(File('${store.file.parent.path}/downloads.json'))
    ..language = playerPrefs.get<String>('audioLang');
  late final PlayerPrefs playerPrefs = PlayerPrefs(File('${store.file.parent.path}/player.json'));

  // The account's copy of the list and progress. A failure waits for the next change or start.
  Timer? _pending;

  Future<void> pullSync() async {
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
    _pushSoon();
  }

  void _pushSoon() {
    if (!store.unsent) return;
    _pending?.cancel();
    _pending = Timer(const Duration(seconds: 3), () async {
      final sending = store.version;
      final answer = await api.send('PUT', '/v1/sync', body: store.toSync());
      if (answer.ok && sending == store.version) store.markSent();
    });
  }

  static Future<App> start() async {
    final support = await getApplicationSupportDirectory();
    final cache = Directory('${(await getApplicationCacheDirectory()).path}/images');
    await cache.create(recursive: true);
    final api = Api(SecureVault(), await ThisDevice.find());
    final path = Platform.environment['WATCHER_DB'] ?? '${support.path}/watcher.db';
    final file = CatalogueFile(api, path);
    await file.adoptUpdate();
    final saved = Platform.environment['WATCHER_STORE'] ?? '${support.path}/watcher.json';
    return App._(api, Store(File(saved)), cache, path, file);
  }
}

late final App app;
