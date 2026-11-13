// What every screen shares.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'access/access_client.dart';
import 'android/host.dart';
import 'data/catalogue.dart';
import 'data/catalogue_file.dart';
import 'data/library.dart';
import 'data/store.dart';
import 'data/recent_searches.dart';
import 'data/view_choice.dart';
import 'downloads/downloads.dart';
import 'downloads/smart_downloads.dart';
import 'player/streams.dart' show fetchSubtitle, findStreams;
import 'player/subtitles_apart.dart' show findSubtitles;
import 'player/hosts.dart';
import 'player/net_speed.dart';
import 'player/prefs.dart';
import 'player/skip_store.dart';
import 'player/sound_order.dart';
import 'player/tester.dart';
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
  // with a tap. A phone fetches on its own only on Wi-Fi, and not under Data Saver.
  late final Updater updates = Updater(
    source: ServiceUpdates((path) async {
      final answer = await api.send('GET', path);
      return answer.ok ? answer.data : null;
    }, (path, headers) => api.open(path, headers: headers)),
  )..mayFetchAlone = () => !Platform.isAndroid || (downloads.onWifi && !network.value.dataSaver);

  // Open only once the device is signed in: that's when the file is available to it.
  Catalogue get catalogue => _catalogue ??= Catalogue(databasePath);

  // A title by its slug, or null when the catalogue can't say (not here yet, or it's gone).
  Title? _titleOf(String slug) {
    if (!file.present) return null;
    try {
      return catalogue.title(slug);
    } on Object {
      return null;
    }
  }

  late final Library library = Library(databasePath, catalogue);

  // Home's shelves for this country, some 2,500 titles, read on a thread of their own while the
  // start screen waits for the sign-in check, so Home's first frame needn't read them. Home
  // reads them itself if they aren't here by then.
  Future<void> readHomeAhead() async {
    if (!file.present) return;
    try {
      final opened = catalogue;
      final path = databasePath, region = store.region;
      if (opened.hasHome(region)) return;
      final home = await Isolate.run(() => Catalogue.readHome(path, region));
      if (!opened.closed) opened.keepHome(region, home);
    } on Object {
      // Home reads them.
    }
  }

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
    // Sound in Hindi, then English; an anime's in Japanese, then Hindi.
    ..soundFor = ((slug) => soundOrder(anime: catalogue.title(slug)?.type == 'anime').join(','))
    // What a host said to a download counts in its memory, as what it said to the player does.
    ..heard = ((url, a) => hosts.heard(url, a))
    // A film saved to a folder of the phone's own shows in gallery and file apps.
    // A finished film shows in the phone's gallery when it's somewhere the gallery looks: by
    // where the film is, not the folder chosen now, and the film alone, not its .sound file.
    ..finished = ((d) => unawaited(AndroidHost.showInGallery(d)))
    // Subtitles are saved beside each finished film, in the language the player shows them in
    // (a series' own, when one was chosen while it played), fetched as the player fetches them.
    // A service from before subtitles came apart from the streams sends them with the streams.
    ..subtitlesOf = ((d) async {
      final movie = _titleOf(d.slug);
      if (movie == null) return null;
      final apart = await findSubtitles(api, movie, d.ep);
      if (apart.isNotEmpty) return apart;
      final found = await findStreams(api, movie, d.ep);
      return found.error ? null : found.subtitles;
    })
    ..subtitleLanguage = ((slug) {
      final own = ((playerPrefs.values['seriesLangs'] as Map?)?[slug] as Map?)?['subLang'];
      return own is String && own.isNotEmpty ? own : playerPrefs.get<String>('subLang');
    })
    ..subtitleFile = ((x) => fetchSubtitle(api, x))
    // A torrent download says how many peers are sending it.
    ..peersOf = ((address) async => (await (await Torrents.shared)?.health(address))?.peers)
    // A running download shows how fast the connection can go.
    ..addListener(() => netSpeed.saw(downloads.speed));
  late final PlayerPrefs playerPrefs = PlayerPrefs(File('${store.file.parent.path}/player.json'));
  // The next episodes of a series being watched, downloaded by themselves when that's turned on.
  late final SmartDownloads smartDownloads = SmartDownloads(
    downloads: downloads,
    store: store,
    titleOf: (slug) => catalogue.title(slug),
    seasonsOf: (slug) => catalogue.seasons(slug),
    copiesOf: (movie, ep) async {
      final found = await findStreams(api, movie, ep);
      return found.error ? null : found.streams;
    },
    saver: dataSaverOn,
  );
  late final ViewChoice views = ViewChoice(File('${store.file.parent.path}/views.json'));
  late final RecentSearches searches = RecentSearches(
    File('${store.file.parent.path}/searches.json'),
  );
  late final Hosts hosts = Hosts(playerPrefs);
  late final NetSpeed netSpeed = NetSpeed(playerPrefs, hosts);
  // What each copy was found to be like lately, for the player, Auto and downloads alike.
  late final Tester tester = Tester(
    hosts: hosts,
    peek: (url) async => (await Torrents.shared)?.peek(url),
  );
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
    try {
      final hosts = await api.send('GET', '/v1/torrent-hosts');
      if (hosts.ok) Torrents.sites = (hosts.data['hosts'] as List? ?? const []).cast<String>();
      final answer = await api.send('GET', '/v1/sync');
      if (answer.ok) {
        store.merge(answer.data);
        // Not on a new device's first start, before the catalogue has come.
        if (file.present) library.rank(store.region);
        // Films downloaded while the service couldn't be reached get their subtitles now.
        unawaited(downloads.saveMissingSubtitles());
      }
    } on Object {
      // Tried again on coming back to the app; what follows must be in place regardless, or
      // nothing would be sent to the account all session.
    }
    store
      ..removeListener(_pushSoon)
      ..addListener(_pushSoon);
    // A playing film's place, saved again, is told apart from the store's other changes.
    store.progressTicks
      ..removeListener(_pushSoon)
      ..addListener(_pushSoon);
    // A TV's own Continue watching row follows this one.
    AndroidHost.watchContinue(store, _titleOf);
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
        playerPrefs.flush();
        unawaited(flushSync());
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

  // Signing out from Settings: what's waiting goes to the account first, then the service lets
  // this device's sign-in go, and the app shows the sign-in page (main.dart listens). Downloaded
  // films stay on the device.
  final signOuts = ValueNotifier<int>(0);

  Future<void> signOut() async {
    // Waited for, a few seconds at most: sent after the sign-in has gone, it would be refused.
    await flushSync().timeout(const Duration(seconds: 5), onTimeout: () {});
    await api.signOut();
    signOuts.value++;
  }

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
  // Done once the send under way (or this one) is.
  Future<void> flushSync() {
    if (_foreground == null || !store.unsent) return Future.value();
    _pending?.cancel();
    if (_sending) {
      _flush = true;
      return _pushing ?? Future.value();
    }
    return _push();
  }

  Future<void>? _pushing;

  // One send at a time, each after taking in the account's latest copy, so the PC and the phone
  // never overwrite each other. The save names the copy it was made from, and one the other
  // device changed meanwhile is refused (412): it's read and taken in again, and sent once more.
  // A change made while sending is sent next, or, when it's only progress, when its wait ends.
  Future<void> _push() => _pushing = _send();

  Future<void> _send() async {
    if (_sending) return;
    _sending = true;
    var sent = false;
    var raced = 0;
    try {
      while (store.unsent) {
        _pushed = DateTime.now();
        final latest = await api.send('GET', '/v1/sync');
        if (!latest.ok) return;
        store.merge(latest.data);
        if (!store.unsent) break;
        final sending = store.version;
        final tag = latest.tag;
        final answer = await api.send(
          'PUT',
          '/v1/sync',
          body: store.toSync(),
          headers: {HttpHeaders.ifMatchHeader: ?tag},
        );
        // The other device saved in between: its copy is taken in, and this one sent again,
        // a few times at most.
        if (answer.http == 412 && ++raced < 4) continue;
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

  // Pictures shown are kept, up to 300 MB (150 on phones and TVs) with the oldest going first
  // (picture.dart). Android may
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
    // Those that don't wait on one another are asked together.
    final (support, device, info) = await (
      getApplicationSupportDirectory(),
      ThisDevice.find(),
      PackageInfo.fromPlatform(),
    ).wait;
    final cache = await _pictureFolder(support);
    final api = Api(
      SecureVault(),
      device,
      app: '${info.version} ${device?.platform ?? Platform.operatingSystem}',
    );
    final path = Platform.environment['WATCHER_DB'] ?? '${support.path}/watcher.db';
    final file = CatalogueFile(api, path);
    await file.adoptUpdate();
    await file.dropIfBroken();
    final saved = Platform.environment['WATCHER_STORE'] ?? '${support.path}/watcher.json';
    return App._(api, Store(File(saved)), cache, path, file);
  }
}

late final App app;
