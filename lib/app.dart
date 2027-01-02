// What every screen shares.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'access/access_client.dart';
import 'android/host.dart';
import 'data/account_files.dart';
import 'data/catalogue.dart';
import 'data/catalogue_file.dart';
import 'data/series_alerts.dart';
import 'data/hidden.dart';
import 'data/source_checks.dart';
import 'data/library.dart';
import 'data/store.dart';
import 'data/tidy.dart';
import 'data/recent_searches.dart';
import 'data/ui_memory.dart';
import 'data/view_choice.dart';
import 'design/stars.dart' show StarClock;
import 'downloads/downloads.dart';
import 'downloads/free_space.dart' as room;
import 'downloads/save_best.dart' show findCopyLike;
import 'player/streams.dart' show fetchSubtitle, findStreams;
import 'player/subtitles_apart.dart' show findSubtitles;
import 'player/hosts.dart';
import 'player/net_speed.dart';
import 'player/prefs.dart';
import 'player/mini_player.dart' show MiniPlayer;
import 'player/skip_store.dart';
import 'player/start_log.dart';
import 'player/sound_order.dart';
import 'player/tester.dart';
import 'player/torrents.dart';
import 'shell/update_check.dart';

// Whether Watcher may fetch something big by itself (not asked for this moment): anywhere but a
// phone, always; on a phone, on Wi-Fi, or on mobile data with "Use freely"; never under Data Saver.
bool fetchAloneAllowed({
  required bool android,
  required bool onWifi,
  required MobileData mobileData,
  required bool dataSaver,
}) => !android || (!dataSaver && (onWifi || mobileData == MobileData.free));

class App {
  App._(this.api, this.store, this.imageCache, this.databasePath, this.file) {
    Torrents.morePeers = playerPrefs.get<bool>('morePeers');
    // The stars hold still while a film fills the window (design/stars.dart); one in the mini
    // player leaves the pages as they always are.
    StarClock.shared.holdWhilePlaying(filmsInFront);
    void count() =>
        filmsInFront.value = max(0, playersOpen.value - (MiniPlayer.shared.docked != null ? 1 : 0));
    playersOpen.addListener(count);
    MiniPlayer.shared.addListener(count);
    // A computer's downloads follow whether Watcher is in reach (Android says so itself).
    offline.addListener(() {
      if (!Platform.isAndroid) downloads.serviceReached(!offline.value);
    });
  }

  // Whether a computer has a network at all: the service, or the download's own host, takes a
  // connection within a few seconds. Nothing is sent.
  static Future<bool> _reachable(Uri? download) async {
    Future<bool> knock(String host, int port) async {
      try {
        final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
        socket.destroy();
        return true;
      } on Object {
        return false;
      }
    }

    if (await knock(Uri.parse(apiAddress).host, 443)) return true;
    if (download == null || download.host.isEmpty) return false;
    return knock(download.host, download.port > 0 ? download.port : 443);
  }

  // An app over these, for tests of what it does with them.
  @visibleForTesting
  App.over(this.api, this.store, this.imageCache, this.databasePath, this.file);

  final Api api;
  final Store store;
  final Directory imageCache;
  final String databasePath;
  final CatalogueFile file;
  Catalogue? _catalogue;
  // True while a signed-in device can't reach Watcher. Downloads keep playing, with no time
  // limit, and the app reconnects by itself.
  final offline = ValueNotifier<bool>(false);
  bool get _fastTransfers =>
      !network.value.dataSaver &&
      ((downloads.onWifi && !network.value.metered) || downloads.mobileData == MobileData.free);

  // Background updates follow mayFetchAlone, including on Android.
  late final Updater updates = Updater(
    source: ServiceUpdates((path) async {
      final answer = await api.send('GET', path);
      return answer.ok ? answer.data : null;
    }, (path, headers) => api.open(path, headers: headers), fullSpeed: () => _fastTransfers),
  )..mayFetchAlone = () => mayFetchAlone;

  // What Watcher fetches by itself (its updates, newer catalogues): on a phone only on Wi-Fi,
  // or on mobile data when Settings' Mobile data says "Use freely", and never under Data Saver.
  bool get mayFetchAlone =>
      fetchAloneForTests?.call() ??
      fetchAloneAllowed(
        android: Platform.isAndroid,
        onWifi: downloads.onWifi,
        mobileData: downloads.mobileData,
        dataSaver: network.value.dataSaver,
      );
  @visibleForTesting
  bool Function()? fetchAloneForTests;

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

  // Puts a downloaded catalogue in place now rather than at the next start. False if the file
  // couldn't be swapped (another program holding it); then it's tried again a few minutes on,
  // or at the next start.
  Future<bool> useNewCatalogue() async {
    if (!file.ready) return false;
    // Closed, swapped and opened again with no pause between: a page drawn in a pause would
    // open the old file again and hold it, and the library would rank from a closed one.
    _catalogue?.close();
    _catalogue = null;
    final taken = file.adoptUpdateSync();
    if (!taken) {
      // The same file opened again: the rows already read stay, and the pages as they are.
      library.catalogue = catalogue;
      _swapFailed = DateTime.now();
      return false;
    }
    library.swap(catalogue);
    catalogueChanged.value++;
    return true;
  }

  DateTime? _swapFailed;

  late final Downloads downloads = Downloads(File('${store.file.parent.path}/downloads.json'))
    ..fullSpeed = (() => _fastTransfers)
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
    // An episode queued with its season or series finds its copy as it comes to start.
    ..copyFinder = findCopyLike
    // A torrent download says how many peers are sending it.
    ..peersOf = ((address) async => (await (await Torrents.shared)?.health(address))?.peers)
    // A computer looks at its network when a download fails for no reason the host gave.
    ..reachable = Platform.isAndroid ? null : _reachable
    // A running download shows how fast the connection can go.
    ..addListener(() => netSpeed.saw(downloads.speed));
  late final PlayerPrefs playerPrefs = PlayerPrefs(File('${store.file.parent.path}/player.json'));

  // Settings' one "Mobile data" choice is kept with the downloads (downloads.dart, MobileData);
  // the player's lane reads it through its older setting, kept in step here: full speed on
  // mobile data only with "Use freely" (lane_worker.dart's laneRules, which also loads ahead
  // while paused only at full speed). A player's "full speed on mobile data" from before the
  // choice existed becomes "Use freely".
  void keepMobileDataInStep() {
    if (!Platform.isAndroid) return;
    if (!downloads.mobileDataChosen && playerPrefs.get<bool>('mobileFull')) {
      downloads.setSettings(mobileData: MobileData.free);
    }
    _mobileDataFromPlayer();
    downloads
      ..removeListener(_mobileDataFromPlayer)
      ..addListener(_mobileDataFromPlayer);
  }

  void _mobileDataFromPlayer() {
    if (!Platform.isAndroid) return;
    final free = downloads.mobileData == MobileData.free;
    if (playerPrefs.get<bool>('mobileFull') != free) playerPrefs.set({'mobileFull': free});
  }

  // How the pages were left, and what the top of Home shows (ui_memory.dart).
  late final UiMemory memory = UiMemory(File('${store.file.parent.path}/ui.json'));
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
  // How films started on this device lately (player/start_log.dart).
  late final StartLog startLog = StartLog(File('${store.file.parent.path}/starts.json'));

  // The account's copy of the list and progress. A failure is tried again, 5 seconds on at
  // first, then twice as long each time, up to 5 minutes.
  Timer? _pending;
  Timer? _retry;
  int _failures = 0;
  // Requests to the account that found no connection, in a row: at two, the offline note shows
  // until one gets through.
  int _unreachable = 0;
  bool _sending = false;
  // Asked to send now while a send was under way: the change it was waiting for goes too.
  bool _flush = false;
  AppLifecycleListener? _foreground;
  DateTime _pulled = DateTime(2000);
  DateTime _pushed = DateTime(2000);

  Future<void> pullSync() async {
    // Signed out, or refused: nothing is read or sent, and nothing set going, until someone signs
    // in again (belongTo). A start that couldn't reach Watcher has no session yet but is still
    // signed in on this device (offline).
    if (_out || (!api.signedIn && !offline.value)) return;
    _pulled = DateTime.now();
    keepMobileDataInStep();
    try {
      final hosts = await api.send('GET', '/v1/torrent-hosts');
      if (hosts.ok) Torrents.sites = (hosts.data['hosts'] as List? ?? const []).cast<String>();
      if (!await _pull()) _tryAgainLater();
    } on Object {
      // Tried again soon; what follows must be in place regardless, or nothing would be sent to
      // the account all session.
      _tryAgainLater();
    }
    store
      ..removeListener(_pushSoon)
      ..addListener(_pushSoon)
      // The country changed (here, or by the other device in any merge): the lists are ranked
      // for it at once.
      ..removeListener(_rankForRegion)
      ..addListener(_rankForRegion);
    // A playing film's place, saved again, is told apart from the store's other changes.
    store.progressTicks
      ..removeListener(_pushSoon)
      ..addListener(_pushSoon);
    // A TV's own Continue watching row follows this one.
    AndroidHost.watchContinue(
      store,
      _titleOf,
      signOuts: _gone,
      // Not after stopSync, which comes before the session itself goes (signOut).
      signedIn: () => api.signedIn && !_out,
      catalogueChanged: catalogueChanged,
    );
    // And a phone's notifications of new episodes (lib/android/new_episodes.dart).
    AndroidHost.watchNewEpisodes(
      store,
      () => catalogue,
      catalogueChanged,
      refresh: _freshen,
      signOuts: _gone,
      signedIn: () => !_out,
    );
    // Titles with no source, as the service says now (data/hidden.dart): fetched now (and so on
    // coming back to the app, which pulls again), when the live stream says it changed, and
    // every 6 hours. A change takes those titles out of (or back into) everything offered.
    HiddenTitles.shared
      ..removeListener(_refilter)
      ..addListener(_refilter)
      ..begin((headers) => api.send('GET', '/v1/hidden', headers: headers));
    // Titles about to be shown are checked for a source by the service (data/source_checks.dart).
    SourceChecks.shared.begin(
      (slugs) => api.send('POST', '/v1/sources/check', body: {'slugs': slugs}),
    );
    // Coming back to the app takes in what the other device did meanwhile.
    _foreground ??= AppLifecycleListener(
      onResume: () {
        if (_out) return;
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

  // A newer catalogue is looked for once signed in, every 30 minutes while the app is open, on
  // coming back to it and on reaching Watcher again. Asking is one small request; a new catalogue
  // downloads quietly (usually as a patch) and takes over by itself. Every look Watcher makes by
  // itself comes through here; only the first copy, which the start screen waits for, doesn't.
  Timer? _catalogueTimer;
  DateTime _lookedForCatalogue = DateTime.fromMillisecondsSinceEpoch(0);

  // Not before the first copy (the start screen fetches that), not twice for one waiting to take
  // over, not while Watcher can't be reached, and not on a phone's mobile data or under Data
  // Saver (mayFetchAlone).
  bool get _mayLookForCatalogue => file.present && !file.ready && !offline.value && mayFetchAlone;

  // And not more than every 5 minutes. Done once the look (and any download) is.
  Future<void> lookForCatalogue() async {
    if (!_mayLookForCatalogue) return;
    final now = DateTime.now();
    if (now.difference(_lookedForCatalogue) < const Duration(minutes: 5)) return;
    // Out of room last time: a while longer each time before looking again.
    if (file.waitingForRoom(now)) return;
    _lookedForCatalogue = now;
    await file.update();
  }

  // A newer catalogue downloads quietly and takes over soon after, with no restart: at the next
  // page opened (main.dart), or when Watcher goes to the background, but never mid-page (it
  // redraws the page) or while a film plays (the player reads it for episodes and skip times).
  final playersOpen = ValueNotifier<int>(0);
  // Of those, the ones filling the window, not in the mini player: the pages under a film in the
  // mini player go on as they always do (asked 16 Dec).
  final filmsInFront = ValueNotifier<int>(0);

  // Signing out from Settings: what's waiting goes to the account first, then the service lets
  // this device's sign-in go, and the app shows the sign-in page (main.dart listens). Downloaded
  // films stay on the device.
  final signOuts = ValueNotifier<int>(0);

  Future<void> signOut() async {
    // Waited for, a few seconds at most: sent after the sign-in has gone, it would be refused.
    await flushSync().timeout(const Duration(seconds: 5), onTimeout: () {});
    stopSync();
    await api.signOut();
    signOuts.value++;
  }

  // The account is gone from here (signed out, or the service refused this device): a send
  // still under way stops at its next step rather than take this account's copy into the next
  // one's (_send), and nothing is tried again or sent later without a session. Every way back to
  // the sign-in page comes here (signOut, and main.dart's refusals), so the work begun at sign-in
  // stops too: coming back to the app pulls nothing, no newer catalogue or hidden titles are
  // looked for, a TV's Continue watching row empties, and a phone's daily look is let go.
  void stopSync() {
    _signIns++;
    _out = true;
    _retry?.cancel();
    _retry = null;
    _pending?.cancel();
    _failures = 0;
    _foreground?.dispose();
    _foreground = null;
    _catalogueTimer?.cancel();
    _catalogueTimer = null;
    HiddenTitles.shared.stop();
    SourceChecks.shared.stop();
    store.leave();
    _gone.value++;
  }

  // Counts every stopSync, refusals too (signOuts counts only Settings' Sign out): a TV's own
  // Continue watching row empties, and a phone's daily look is let go.
  final _gone = ValueNotifier<int>(0);

  // Signed out (stopSync) and no one signed in since (belongTo).
  bool _out = false;

  // Counts sign-outs, so a send begun for one account never carries on into the next.
  int _signIns = 0;

  // Signed in as [username]: the list and progress become theirs (Store.belongTo), and so do the
  // files each person keeps on this device (account_files.dart), read again from there.
  void belongTo(String? username) {
    _out = false;
    final from = store.owner;
    store.belongTo(username);
    if (username == null || from == null || from == username) return;
    // Those that couldn't be put aside are still the last account's: this one starts without.
    var stuck = const <String>{};
    try {
      stuck = parkAccountFiles(
        store.file.parent.path,
        from: from,
        to: username,
        prefs: playerPrefs,
      );
    } on Object {
      // A folder that can't be made: the files stay as they are, the last account's.
      stuck = accountFiles.toSet();
    }
    searches.reload(empty: stuck.contains('searches.json'));
    memory.reload(empty: stuck.contains('ui.json'));
    views.reload(empty: stuck.contains('views.json'));
    SeriesAlerts.shared.reload(empty: stuck.contains('series-alerts.json'));
    AndroidHost.reloadEpisodeAlerts(empty: stuck.contains('episode-alerts.json'));
  }

  // Not at every page opened after a swap that couldn't happen: a few minutes on.
  void takeCatalogueIfFree() {
    final failed = _swapFailed;
    if (failed != null && DateTime.now().difference(failed) < const Duration(minutes: 3)) return;
    if (playersOpen.value == 0 && file.ready) unawaited(useNewCatalogue());
  }

  // For Android's daily look for new episodes: a newer catalogue, put in place if it can be,
  // fetched only where Watcher may fetch by itself (mayFetchAlone).
  Future<void> _freshen() async {
    if (_mayLookForCatalogue && !file.waitingForRoom()) await file.update();
    takeCatalogueIfFree();
  }

  // Not before the catalogue has come (a new device's first start signs in, and so begins here,
  // before it has one): the library would open a file that isn't there yet.
  void _refilter() {
    if (file.present) library.refilter();
  }

  // Not on a new device's first start, before the catalogue has come. Nothing when the country
  // is the one ranked for already (Library.rank).
  void _rankForRegion() {
    if (file.present) library.rank(store.region);
  }

  // Takes in the account's copy. False when it couldn't be read.
  Future<bool> _pull() async {
    final answer = await api.send('GET', '/v1/sync');
    _heard(answer);
    if (!answer.ok) return false;
    store.merge(answer.data);
    _rankForRegion();
    // Films downloaded while the service couldn't be reached get their subtitles now.
    unawaited(downloads.saveMissingSubtitles());
    return true;
  }

  // Whether the account answered: losing the connection mid-session shows the offline note, and
  // the first answer after it takes the note away again.
  void _heard(Answer answer) {
    if (answer.http == 0) {
      if (++_unreachable >= 2 && !offline.value) offline.value = true;
      return;
    }
    _unreachable = 0;
    if (answer.ok && offline.value) {
      offline.value = false;
      lookForCatalogue();
    }
  }

  // A send or read that failed is tried again by itself, waiting longer after each failure.
  void _tryAgainLater() {
    // Not for an account gone from here: a 401 would be tried again for ever.
    if (_out || (_retry?.isActive ?? false)) return;
    final wait = Duration(seconds: min(300, 5 << min(_failures, 6)));
    _failures++;
    _retry = Timer(wait, () async {
      try {
        if (store.unsent) {
          await _push();
        } else if (await _pull()) {
          _failures = 0;
        } else {
          _tryAgainLater();
        }
      } on Object {
        _tryAgainLater();
      }
    });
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
  // A send asked for while one is under way (a wait ending mid-send) is that one: a flush or
  // sign-out waiting on it then waits for the send still going, not one that returned at once.
  Future<void> _push() => _sending ? (_pushing ?? Future.value()) : (_pushing = _send());

  @visibleForTesting
  Future<void> pushNow() => _push();

  Future<void> _send() async {
    if (_sending) return;
    _sending = true;
    var sent = false;
    var failed = false;
    var raced = 0;
    // The account this send is for: signed out meanwhile, it stops, rather than take the old
    // account's copy into the next one's store or send under the next one's sign-in.
    final account = _signIns, owner = store.owner;
    bool gone() => account != _signIns || store.owner != owner;
    try {
      while (store.unsent) {
        _pushed = DateTime.now();
        final latest = await api.send('GET', '/v1/sync');
        if (gone()) return;
        _heard(latest);
        if (!latest.ok) {
          failed = true;
          return;
        }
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
        if (gone()) return;
        _heard(answer);
        // The other device saved in between: its copy is taken in, and this one sent again,
        // a few times at most.
        if (answer.http == 412 && ++raced < 4) continue;
        if (!answer.ok) {
          failed = true;
          return;
        }
        if (sending == store.version) store.markSent();
        sent = true;
        if (store.onlyProgress && !_flush) break;
        _flush = false;
      }
    } on Object {
      failed = true;
    } finally {
      _sending = false;
      _flush = false;
      if (failed) {
        _tryAgainLater();
      } else {
        _failures = 0;
        _retry?.cancel();
      }
      if (sent && !gone()) _pushSoon();
    }
  }

  // What Watcher wrote on this device and no longer needs goes (data/tidy.dart): once, a minute
  // after the start, and never while a film starts or plays. One line says what was freed.
  Future<void> tidySoon({Duration after = const Duration(minutes: 1)}) async {
    final started = DateTime.now();
    await Future<void>.delayed(after);
    while (playersOpen.value > 0) {
      await Future<void>.delayed(const Duration(minutes: 1));
    }
    try {
      final freed = await _tidy(started);
      debugPrint(freed.line);
    } on Object catch (e) {
      debugPrint('watcher-tidy: stopped ($e)');
    }
  }

  Future<Tidied> _tidy(DateTime started) async {
    final (support, cache, temp) = await (
      getApplicationSupportDirectory(),
      getApplicationCacheDirectory(),
      getTemporaryDirectory(),
    ).wait;
    setTorrentFolderAside(cache.path, () => Torrents.resting);
    // Parts in Watcher's own downloads folder are weighed against the list, so a list that
    // can't be read leaves them all.
    String? own;
    try {
      if (await downloads.file.exists()) jsonDecode(await downloads.file.readAsString()) as Map;
      final base = Platform.isAndroid
          ? await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory()
          : await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      own = '${base.path}${Platform.pathSeparator}Watcher';
    } on Object {
      own = null;
    }
    final freed = await tidyFilesAway(
      TidyPlaces(
        support: support.path,
        cache: cache.path,
        temp: temp.path,
        version: appVersion,
        started: started,
        catalogue: file.present ? databasePath : null,
        catalogueUpdating: file.updating,
        downloads: own,
        downloadsKept: {
          for (final d in downloads.items) ...[
            d.file,
            '${d.file}.part',
            ?d.audio,
            if (d.audio != null) '${d.audio}.part',
            d.piecesFolder,
          ],
        }.map(tidyKey).toSet(),
        // Not when the pictures are kept in the cache folder (a TV, little room left).
        oldPictures: Platform.isAndroid && !imageCache.path.startsWith(cache.path)
            ? '${cache.path}/images'
            : null,
      ),
    );
    // Per-title settings only with the account's list and history here to weigh them against.
    if (api.signedIn && file.present && store.owner != null) {
      try {
        freed.addAll(
          await tidyTitles(
            catalogue: databasePath,
            kept: titlesKept(
              store.list,
              store.progress,
              store.parked,
              downloaded: [for (final d in downloads.items) d.slug],
            ),
            prefs: playerPrefs,
            skips: skipStore,
          ),
        );
      } on Object {
        // The catalogue couldn't be read: nothing of it goes, and it's tried at the next start.
      }
    }
    return freed;
  }

  // The Windows uninstaller runs `watcher.exe --uninstall --remove-data`, so everything Watcher
  // kept goes with the app. Downloaded films go only when the viewer said so there ([films]),
  // and only from Watcher's own folder, never a folder someone chose for downloads
  // (Downloads.removeOnUninstall).
  static Future<void> removeEverything({bool films = false}) async {
    final support = await getApplicationSupportDirectory();
    final cache = await getApplicationCacheDirectory();
    final downloaded = (await getDownloadsDirectory())?.path;
    final own = downloaded == null ? null : '$downloaded${Platform.pathSeparator}Watcher';
    await Downloads.removeOnUninstall(
      File('${support.path}/downloads.json'),
      own: own,
      films: films,
    );
    if (own != null) await _deleteIfEmpty(Directory(own));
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
  // (picture.dart). Android may empty an app's cache folder when space runs low, so on a phone
  // they live with the app's own files, moved there once. A TV box, often 8 GB in all with apps
  // filling it, and any Android device under 2 GB free keeps them in the cache folder instead,
  // which Android empties when it needs the room: one that went is fetched again when shown.
  static Future<Directory> _pictureFolder(Directory support) async {
    final cached = Directory('${(await getApplicationCacheDirectory()).path}/images');
    if (!Platform.isAndroid) return cached.create(recursive: true);
    final kept = Directory('${support.path}/images');
    final tight = await _picturesInCache(support.path);
    final (from, to) = tight ? (kept, cached) : (cached, kept);
    if (!to.existsSync() && from.existsSync()) {
      try {
        await from.rename(to.path);
      } on FileSystemException {
        // Started afresh; the old ones go with the cache, or at the next tidy.
      }
    }
    return to.create(recursive: true);
  }

  static Future<bool> _picturesInCache(String folder) async {
    try {
      const channel = MethodChannel('watcher/android');
      if (await channel.invokeMethod<bool>('isTv') ?? false) return true;
    } on Object {
      // Not known: by the room left.
    }
    final free = await room.freeSpace(folder);
    return free != null && free < 2 * 1024 * 1024 * 1024;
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
    // A patch isn't fetched where it couldn't go in (catalogue_file.dart).
    CatalogueFile.freeSpace = room.freeSpace;
    // The service's list of titles with no source, as last fetched (data/hidden.dart).
    HiddenTitles.shared.open(File('${File(path).parent.path}/hidden.json'));
    // When the service last checked titles this device showed (data/source_checks.dart).
    SourceChecks.shared.open(File('${File(path).parent.path}/sources.json'));
    await file.adoptUpdate();
    await file.dropIfBroken();
    final saved = Platform.environment['WATCHER_STORE'] ?? '${support.path}/watcher.json';
    // Which series' new episodes are told (data/series_alerts.dart).
    SeriesAlerts.shared.open(File('${File(saved).parent.path}/series-alerts.json'));
    return App._(api, Store(File(saved)), cache, path, file);
  }
}

late final App app;
