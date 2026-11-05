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
import 'player/net_speed.dart';
import 'player/prefs.dart';
import 'player/skip_store.dart';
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
  // Watcher updating itself from the service: found, fetched in the background and installed
  // with a tap. A phone fetches on its own only on Wi-Fi.
  late final Updater updates = Updater(
    source: ServiceUpdates((path) async {
      final answer = await api.send('GET', path);
      return answer.ok ? answer.data : null;
    }, (path, headers) => api.open(path, headers: headers)),
  )..mayFetchAlone = () => !Platform.isAndroid || downloads.onWifi;

  // Open only once the device is signed in: that's when the file is available to it.
  Catalogue get catalogue => _catalogue ??= Catalogue(databasePath);
  late final Library library = Library(databasePath, catalogue);

  // Counts newer catalogues taken over while the app is open, so pages read them again.
  final catalogueChanged = ValueNotifier<int>(0);
  // What the last look for a newer catalogue in Settings came to. Kept here, as taking one over
  // rebuilds the page and with it the row that asked.
  final catalogueNote = ValueNotifier<String?>(null);

  // Puts a downloaded catalogue in place now rather than at the next start. False if the file
  // couldn't be swapped (another program holding it); then it waits for the next start.
  Future<bool> useNewCatalogue() async {
    if (!file.ready) return false;
    // Closed, swapped and opened again with no pause between: a page drawn in a pause would
    // open the old file again and hold it, and the library would rank from a closed one.
    _catalogue?.close();
    _catalogue = null;
    file.adoptUpdateSync();
    library.swap(catalogue);
    catalogueChanged.value++;
    return !file.ready;
  }

  late final Downloads downloads = Downloads(File('${store.file.parent.path}/downloads.json'))
    ..language = playerPrefs.get<String>('audioLang')
    // A running download shows how fast the connection can go.
    ..addListener(() => netSpeed.saw(downloads.speed));
  late final PlayerPrefs playerPrefs = PlayerPrefs(File('${store.file.parent.path}/player.json'))
    // Downloads planned from now on keep the sound language chosen in the player.
    ..addListener(() => downloads.language = playerPrefs.get<String>('audioLang'));
  late final NetSpeed netSpeed = NetSpeed(playerPrefs);
  // Skip times found for series beyond the catalogue's, asked of the service per series.
  late final SkipStore skipStore = SkipStore(File('${store.file.parent.path}/skips.json'));

  // The account's copy of the list and progress. A failure waits for the next change or start.
  Timer? _pending;
  bool _sending = false;
  // Asked to send now while a send was under way: the change it was waiting for goes too.
  bool _flush = false;
  AppLifecycleListener? _foreground;
  DateTime _pulled = DateTime(2000);
  DateTime _pushed = DateTime(2000);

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
          updates.again();
        }
        lookForCatalogue();
      },
      // Leaving the app sends what's waiting: it may not come back for a long time.
      onHide: () {
        flushSync();
        takeCatalogueIfFree();
      },
    );
    _catalogueTimer ??= Timer.periodic(const Duration(minutes: 30), (_) => lookForCatalogue());
    _pushSoon();
  }

  // A newer catalogue is looked for every 30 minutes while the app is open, and on coming back
  // to it. Asking is one small request; a new catalogue downloads quietly (usually as a patch)
  // and takes over by itself, so nobody needs the Catalogue button in Settings.
  Timer? _catalogueTimer;
  DateTime _lookedForCatalogue = DateTime.fromMillisecondsSinceEpoch(0);

  void lookForCatalogue() {
    // Not before the first copy (the start screen fetches that), not twice for one waiting
    // to take over, not while Watcher can't be reached, and not more than every 5 minutes.
    if (!file.present || file.ready || offline.value) return;
    final now = DateTime.now();
    if (now.difference(_lookedForCatalogue) < const Duration(minutes: 5)) return;
    _lookedForCatalogue = now;
    unawaited(updateCatalogue());
  }

  // A newer catalogue downloads quietly and takes over soon after, with no restart: at the next
  // page opened (main.dart), or when Watcher goes to the background, but never mid-page (it
  // redraws the page) or while a film plays (the player reads it for episodes and skip times).
  final playersOpen = ValueNotifier<int>(0);

  Future<void> updateCatalogue() async {
    await file.update();
  }

  void takeCatalogueIfFree() {
    if (playersOpen.value == 0 && file.ready) unawaited(useNewCatalogue());
  }

  void _pushSoon() {
    if (!store.unsent) return;
    // Progress alone keeps an earlier wait rather than starting it again, so a film that
    // saves its place every few seconds still reaches the account about once a minute.
    if (store.onlyProgress && (_pending?.isActive ?? false)) return;
    _pending?.cancel();
    _pending = Timer(
      syncDelay(
        onlyProgress: store.onlyProgress,
        sinceLastSend: DateTime.now().difference(_pushed),
      ),
      _push,
    );
  }

  // Sends any change the account hasn't got yet now, rather than when its wait ends. The player
  // calls it when a film is paused and when it closes; leaving the app does too.
  void flushSync() {
    if (_foreground == null || !store.unsent) return;
    _pending?.cancel();
    if (_sending) {
      _flush = true;
      return;
    }
    unawaited(_push());
  }

  // One send at a time, each after taking in the account's latest copy, so the PC and the phone
  // never overwrite each other. A change made while sending is sent next, or, when it's only
  // progress, when its wait ends.
  Future<void> _push() async {
    if (_sending) return;
    _sending = true;
    var sent = false;
    try {
      while (store.unsent) {
        _pushed = DateTime.now();
        final latest = await api.send('GET', '/v1/sync');
        if (!latest.ok) return;
        store.merge(latest.data);
        if (!store.unsent) break;
        final sending = store.version;
        final answer = await api.send('PUT', '/v1/sync', body: store.toSync());
        if (!answer.ok) return;
        if (sending == store.version) store.markSent();
        sent = true;
        if (store.onlyProgress && !_flush) break;
        _flush = false;
      }
    } finally {
      _sending = false;
      _flush = false;
      if (sent) _pushSoon();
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

  // Pictures shown are kept, up to 300 MB with the oldest going first (picture.dart). Android may
  // empty an app's cache folder when space runs low, so there they live with the app's own
  // files, moved there once.
  static Future<Directory> _pictureFolder(Directory support) async {
    final cached = Directory('${(await getApplicationCacheDirectory()).path}/images');
    if (!Platform.isAndroid) return cached.create(recursive: true);
    final kept = Directory('${support.path}/images');
    if (!kept.existsSync() && cached.existsSync()) {
      try {
        await cached.rename(kept.path);
      } on FileSystemException {
        // Started afresh; the old ones go with the cache.
      }
    }
    return kept.create(recursive: true);
  }

  static Future<App> start() async {
    final support = await getApplicationSupportDirectory();
    final cache = await _pictureFolder(support);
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
