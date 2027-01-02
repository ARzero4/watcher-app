// Legal torrents, through the small helper that ships beside the app (torrent/). It takes
// .torrent files from approved addresses only and serves the film to the player as it arrives.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

class Torrents {
  Torrents._(this._link);

  // The helper running now. It ends by itself after ten idle minutes (nothing asked of it, no
  // film open, no torrent peeked at, no download kept), and the next request that needs it
  // starts it again ([_ask]): film addresses from the one before are no longer known.
  _Link _link;
  Future<_Link?>? _restarting;
  // One client for every request, the health readings every couple of seconds among them.
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  static Future<Torrents?>? _started;
  static List<String>? _sites;
  // Extra public trackers are an explicit choice; the helper ignores this for private torrents.
  static bool morePeers = false;

  // The sites the admin approved for .torrent files, from the service. Until it answers, the
  // helper keeps to the ones Watcher starts with. A helper already running is told at once.
  static List<String>? get sites => _sites;
  static set sites(List<String>? list) {
    _sites = list;
    final started = _started;
    if (list == null || started == null) return;
    unawaited(
      started.then((t) => t?._ask('/sites', {'list': siteList(list)}, const Duration(seconds: 5))),
    );
  }

  // The approved sites as the helper takes them: "a.org,b.org", or "," for none at all (given
  // nothing, it would keep to the ones it starts with).
  static String siteList(List<String> list) => list.isEmpty ? ',' : list.join(',');

  // One helper at a time for the whole visit, started the first time a torrent plays. Null if
  // it's missing, or if it wouldn't start (no cache folder, the system refused it, no answer in
  // time), which is tried again the next time rather than remembered.
  static Future<Torrents?> get shared => _started ??= _launch()
      .then((link) {
        if (link == null) {
          _started = null;
          return null;
        }
        return Torrents._(link).._toldSites(link);
      })
      .catchError((Object _) {
        _started = null;
        return null;
      });

  // The secret every request carries: a new one for each helper started. Inside the app
  // (Android), a helper still running (started before Flutter restarted, say) keeps its own, and
  // the start gives it back.
  static String _newToken() => List.generate(
    24,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  // A helper inside the app may have been started before (by an earlier Flutter engine, the app
  // closed with Back) with other sites: it's told the ones known now.
  void _toldSites(_Link link) {
    final list = _sites;
    if (link.generation == 0 || list == null) return;
    unawaited(_ask('/sites', {'list': siteList(list)}, const Duration(seconds: 5)));
  }

  static Future<_Link?> _launch() async {
    // The app's own cache, not the shared temporary folder other accounts can see into; the
    // helper empties it each start and keeps it to this account.
    final cache = '${(await getApplicationCacheDirectory()).path}/watcher-torrents';
    final token = _newToken();
    if (Platform.isAndroid) return _startInApp(cache, token);
    final folder = File(Platform.resolvedExecutable).parent.path;
    final program = '$folder/watcher-torrent${Platform.isWindows ? '.exe' : ''}';
    if (!await File(program).exists()) return null;
    final helper = await Process.start(
      program,
      // "-": the token follows on the helper's input, which other programs can't read.
      [cache, '-', if (sites != null) siteList(sites!)],
    );
    helper.stdin.writeln(token);
    unawaited(helper.stdin.flush().catchError((_) {}));
    unawaited(helper.stdin.done.catchError((_) {}));
    // Both outputs are read to the end: a full pipe would stall the helper.
    unawaited(helper.stderr.drain<void>().catchError((_) {}));
    final port = Completer<int>();
    helper.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line.startsWith('port ') && !port.isCompleted) {
              port.complete(int.tryParse(line.substring(5)) ?? 0);
            }
          },
          onError: (_) {},
          cancelOnError: false,
        );
    try {
      final link = _Link(
        await port.future.timeout(const Duration(seconds: 15)),
        token,
        helper: helper,
      );
      // A program that has ended (idle, or closed) isn't asked again: the next request starts
      // another.
      unawaited(helper.exitCode.then((_) => link.gone = true));
      return link;
    } on Object {
      helper.kill();
      rethrow;
    }
  }

  // On Android the helper is a library in the APK, loaded into the app and started on threads of
  // its own: no program is unpacked or started. Started off the main thread, as the torrent
  // library takes a moment to set up. Asked again while it runs, it gives the port, token and
  // generation it has (it keeps the token it was first given); once it has ended, it starts
  // afresh with this one.
  static Future<_Link?> _startInApp(String cache, String token) async {
    // Empty: the sites it starts with.
    final list = sites == null ? '' : siteList(sites!);
    final started = await Isolate.run(() {
      final library = DynamicLibrary.open(_library);
      // A helper built before its start took these arguments: not called with them.
      if (!library.providesSymbol('watcher_torrent_running')) return null;
      final start = library
          .lookupFunction<
            Uint16 Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Size,
              Pointer<Uint64>,
            ),
            int Function(
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              Pointer<Utf8>,
              int,
              Pointer<Uint64>,
            )
          >('watcher_torrent_start');
      const room = 128;
      final args = [cache, token, list].map((s) => s.toNativeUtf8()).toList();
      final kept = malloc<Uint8>(room);
      final generation = malloc<Uint64>();
      try {
        final port = start(args[0], args[1], args[2], kept.cast(), room, generation);
        if (port == 0) return null;
        return (port: port, token: kept.cast<Utf8>().toDartString(), generation: generation.value);
      } finally {
        args.forEach(malloc.free);
        malloc.free(kept);
        malloc.free(generation);
      }
    });
    if (started == null) return null;
    return _Link(started.port, started.token, generation: started.generation);
  }

  static const _library = 'libwatcher_torrent.so';

  // Inside the app: which run of the helper is running now, 0 if none is (see [_Link.generation]).
  // A quick read that never waits. Null where there's no such library.
  static final int Function()? _runningNow = () {
    if (!Platform.isAndroid) return null;
    try {
      return DynamicLibrary.open(
        _library,
      ).lookupFunction<Uint64 Function(), int Function()>('watcher_torrent_running', isLeaf: true);
    } on Object {
      return null;
    }
  }();

  // Whether no helper runs for this app now, or is starting: its folder then holds only
  // leftovers (data/tidy.dart). Inside the app, one an earlier Flutter engine started counts.
  static bool get resting => _started == null && (_runningNow?.call() ?? 0) == 0;

  // Whether the helper of [link] is still the one running. A program's end is seen as it exits;
  // inside the app it's asked before each request, so the token never goes to a port its helper
  // has let go of (and another app may have taken since).
  static bool _alive(_Link link) {
    if (link.gone) return false;
    if (link.helper != null || link.generation == 0) return true;
    final running = _runningNow;
    return running == null || running() == link.generation;
  }

  // Whether the helper of [link] has ended (or is ending). A program is given a moment to exit.
  static Future<bool> _ended(_Link link) async {
    final helper = link.helper;
    if (helper == null) return !_alive(link);
    return helper.exitCode
        .timeout(const Duration(seconds: 5))
        .then((_) => true, onError: (Object _) => false);
  }

  // The helper [was] has ended, or took no connection: another in its place. True if there is
  // one to ask now. A program still running is given a few seconds to finish ending (it empties
  // the folder the next one uses), then closed. Inside the app, asking to start waits for one
  // ending to finish, and gives the port of one still running.
  Future<bool> _restart(_Link was) async {
    if (!identical(_link, was)) return true;
    final next = await (_restarting ??= () async {
      try {
        final helper = was.helper;
        if (helper != null) {
          Future<bool> ends() => helper.exitCode
              .timeout(const Duration(seconds: 5))
              .then((_) => true, onError: (Object _) => false);
          if (!await ends()) {
            helper.kill();
            if (!await ends()) return null;
          }
        }
        final link = await _launch();
        if (link != null) {
          _link = link;
          _toldSites(link);
        }
        return link;
      } on Object {
        return null;
      } finally {
        _restarting = null;
      }
    }());
    return next != null || !identical(_link, was);
  }

  // The local address the player reads the film from, or null if it wouldn't open (see [tryOpen]
  // for why).
  Future<String?> open(
    String torrentUrl, {
    int? file,
    bool keep = false,
    int? minutes,
    Duration? at,
  }) async => (await tryOpen(torrentUrl, file: file, keep: keep, minutes: minutes, at: at)).address;

  // Opens a torrent's film: the local address the player reads it from, or why not. One film
  // plays at a time, so opening another lets the last one go; `keep` (a download) holds on to it,
  // through whatever plays meanwhile, until [close] is called with the address this gave, and
  // opening it again with `keep` resumes it after [pause]. A kept film's address reads in the
  // background: a download never takes the pieces the player waits on. [minutes], the film's
  // length, tells the helper its bitrate: how far ahead to fetch, and how fast is enough to start.
  // [at], where the film resumes, is fetched with its start and end, before the player gets there,
  // and must be here for it to start; the helper needs [minutes] to place it. The helper gives up
  // on a torrent's description after 40 s and on starting after 15.
  Future<TorrentOpen> tryOpen(
    String torrentUrl, {
    int? file,
    bool keep = false,
    int? minutes,
    Duration? at,
  }) async {
    final response = await _ask(
      '/open',
      {
        'src': torrentUrl,
        'more': morePeers ? '1' : '0',
        if (file != null) 'file': '$file',
        if (keep) 'keep': '1',
        if (minutes != null && minutes > 0) 'minutes': '$minutes',
        // Whole seconds into the film (the helper reads a number under 1 as a fraction of it).
        if (at != null && at.inSeconds >= 1) 'at': '${at.inSeconds}',
      },
      const Duration(seconds: 75),
      again: true,
    );
    return TorrentOpen._(response);
  }

  // The player is done with a film from [open] (it closed, or moved to another kind of copy): the
  // helper stops fetching and sharing it, and deletes it unless a download keeps it. Nothing
  // happens if another film has started playing since, or this one was opened again since
  // [address] was given (each open's address carries its own number, which the helper checks): a
  // player closing a moment before the same film opens again doesn't stop it under the new one.
  Future<void> stopPlaying(String address) async {
    final at = _film(address);
    if (at == null) return;
    await _ask('/stop', stopQuery(address)!, const Duration(seconds: 15));
  }

  // What /stop is asked with for a film address: its torrent, file and the number of the open
  // that gave it (when it has one). Null for an address that isn't a film's.
  static Map<String, String>? stopQuery(String address) {
    final uri = Uri.tryParse(address);
    final at = uri?.pathSegments ?? const [];
    if (at.length != 3 || at[0] != 'film') return null;
    final open = uri!.queryParameters['open'];
    return {
      'id': at[1],
      'file': at[2],
      if (open != null && int.tryParse(open) != null) 'open': open,
    };
  }

  // A kept film's download is paused (by hand, or waiting for Wi-Fi): the helper stops fetching
  // it, keeping what it has, until it's opened again with `keep`.
  Future<void> pause(String address) async {
    final at = _film(address);
    if (at == null) return;
    await _ask('/pause', {'id': at[1], 'file': at[2]}, const Duration(seconds: 15));
  }

  // A kept film is no longer wanted: the helper deletes it, unless it's also playing.
  Future<void> close(String address) async {
    final at = _film(address);
    if (at == null) return;
    await _ask('/close', {'id': at[1], 'file': at[2]}, const Duration(seconds: 15));
  }

  // How many share a torrent, before it's opened: the helper joins for [wait] without fetching
  // any of the film, counts, and keeps it two minutes for a Play soon after. Null if it couldn't
  // tell. [warm]: it also fetches the film's start and end, and where it resumes ([file], else the
  // biggest video; [minutes], its length; [at], where it resumes), and keeps its peers, so Play
  // starts sooner. Peeked at again within the two minutes (it answers at once then, as it's
  // already there), it stays two more; [unpeek] lets it go at once.
  Future<TorrentHealth?> peek(
    String torrentUrl, {
    int wait = 10,
    bool warm = false,
    int? file,
    int? minutes,
    Duration? at,
  }) async {
    final response = await _ask(
      '/peek',
      {
        'src': torrentUrl,
        'wait': '$wait',
        'more': morePeers ? '1' : '0',
        if (warm) 'warm': '1',
        if (warm && file != null) 'file': '$file',
        if (warm && minutes != null && minutes > 0) 'minutes': '$minutes',
        if (warm && at != null && at.inSeconds >= 1) 'at': '${at.inSeconds}',
      },
      Duration(seconds: wait + 50),
      again: true,
    );
    if (response?.status != 200) return null;
    try {
      return TorrentHealth.fromJson(jsonDecode(response!.body) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  // A torrent peeked at is no longer wanted (the page that peeked closed): the helper lets it go
  // now, unless a film has opened from it.
  Future<void> unpeek(String torrentUrl) async {
    await _ask('/unpeek', {'src': torrentUrl}, const Duration(seconds: 15));
  }

  // How the torrent behind a film address from [open] is doing, or null if the helper can't say.
  // [minutes], the film's length, gives the helper its bitrate if [open] wasn't told.
  Future<TorrentHealth?> health(String address, {int? minutes}) async {
    final at = _film(address);
    if (at == null) return null;
    final response = await _ask('/health', {
      'id': at[1],
      'file': at[2],
      if (minutes != null && minutes > 0) 'minutes': '$minutes',
    }, const Duration(seconds: 5));
    if (response?.status != 200) return null;
    try {
      return TorrentHealth.fromJson(jsonDecode(response!.body) as Map<String, dynamic>);
    } on Object {
      return null;
    }
  }

  // The path of a film address this helper gave ("film", torrent, file), or null for anything
  // else, such as one from a helper that has since stopped: a new helper numbers its torrents
  // afresh, so that address could name another film.
  List<String>? _film(String address) {
    final uri = Uri.tryParse(address);
    final link = _link;
    if (uri == null || uri.port != link.port || uri.queryParameters['token'] != link.token) {
      return null;
    }
    final at = uri.pathSegments;
    return at.length == 3 && at[0] == 'film' ? at : null;
  }

  // Asks the helper; null if it didn't answer in [wait]. One that has ended, or takes no
  // connection, or drops it unanswered as it ends (idle, or closed by the system): a new one is
  // started, and asked too, once, when [again] (a request that names none of the old one's films).
  Future<({int status, String body})?> _ask(
    String path,
    Map<String, String> query,
    Duration wait, {
    bool again = false,
  }) async {
    final link = _link;
    if (!_alive(link)) link.gone = true;
    if (link.gone) {
      if (!again || !await _restart(link)) return null;
      return _ask(path, query, wait);
    }
    final HttpClientRequest request;
    try {
      request = await _http.getUrl(
        Uri.http('127.0.0.1:${link.port}', path, {'token': link.token, ...query}),
      );
    } on Object {
      if (!again || !await _restart(link)) return null;
      return _ask(path, query, wait);
    }
    try {
      final response = await request.close().timeout(wait);
      final body = await response.transform(utf8.decoder).join().timeout(wait);
      return (status: response.statusCode, body: body);
    } on Object catch (e) {
      // Hung up, so the helper drops work nobody waits for.
      request.abort();
      // Reset with no answer: a helper ending (idle) just as this came in does that.
      final reset = e is SocketException || e is HttpException;
      if (again && reset && await _ended(link) && await _restart(link)) {
        return _ask(path, query, wait);
      }
      return null;
    }
  }

  // Closing its input tells the helper program to stop and delete what it downloaded. Inside the
  // app (Android) it ends once idle, or with the app, and empties its folder at the next start.
  Future<void> stop() async {
    await _link.helper?.stdin.close();
  }
}

// One run of the helper: its port and token, and on a computer its program (null on Android,
// where it runs inside the app).
class _Link {
  _Link(this.port, this.token, {this.helper, this.generation = 0});

  final int port;
  final String token;
  final Process? helper;
  // Inside the app (Android), which run of the helper this is, from 1; 0 for a program.
  final int generation;
  // The program has ended.
  bool gone = false;
}

// What came of opening a torrent ([Torrents.tryOpen]): the address to read the film from, or why
// it didn't open. [lasting]: trying again won't help (a source not approved, a torrent with no film
// in it, or one its site says is gone); otherwise it may open next time (it took too long, the
// helper didn't answer, or something else went wrong).
class TorrentOpen {
  TorrentOpen._(({int status, String body})? response)
    : address = response?.status == 200 ? response!.body : null,
      lasting = const {403, 404, 410}.contains(response?.status),
      tooSlow = response?.status == 504;

  final String? address;
  final bool lasting;
  // It took too long (a magnet's description, or the torrent getting going).
  final bool tooSlow;
}

// A torrent as the helper sees it: peers sending to this device now (and how many of them have
// the whole film; before opening, also those that had it all and were let go once that was
// known), peers still being reached, every peer heard of, the speed in bytes a second (for an
// open film, over the last few seconds), and the bytes here of the film's. For an open film, also
// whether its first and last 2 MB (its header and index) are here, with where it resumes, its
// bitrate as the helper knows it (0 if not), and whether the helper thinks it can start. A helper
// too old to say counts both ends as here. [live]: the torrent is running; a paused download's
// isn't, so it has no peers or speed to read, which says nothing of whether anyone shares it.
class TorrentHealth {
  const TorrentHealth({
    this.peers = 0,
    this.seeders = 0,
    this.connecting = 0,
    this.seen = 0,
    this.speed = 0,
    this.have = 0,
    this.total = 0,
    this.head = true,
    this.tail = true,
    this.bitrate = 0,
    this.ready,
    this.live = true,
  });

  factory TorrentHealth.fromJson(Map<String, dynamic> j) {
    int n(String key) => (j[key] as num?)?.toInt() ?? 0;
    return TorrentHealth(
      peers: n('peers'),
      seeders: n('seeders'),
      connecting: n('connecting'),
      seen: n('seen'),
      speed: n('speed'),
      have: n('have'),
      total: n('total'),
      head: j['head'] as bool? ?? true,
      tail: j['tail'] as bool? ?? true,
      bitrate: n('bitrate'),
      ready: j['ready'] as bool?,
      live: j['live'] as bool? ?? true,
    );
  }

  final int peers, seeders, connecting, seen, speed, have, total, bitrate;
  final bool head, tail, live;
  final bool? ready;
}

// Watches a torrent while it starts and plays, so nobody waits on one that won't carry the film.
// [read] is given each reading of the helper (every few seconds); it returns why to move on to
// another copy, or null to keep going.
class TorrentWatch {
  TorrentWatch({required this.opened, this.minutes});

  final DateTime opened;
  // The film's length, to know the speed it needs.
  final int? minutes;
  final _speeds = <(DateTime, int)>[];
  TorrentHealth? last;

  // The speed the film needs to play without pausing: its size over its length, else the bitrate
  // the helper knows.
  double? get need {
    final m = minutes, total = last?.total ?? 0;
    if (m != null && m > 0 && total > 0) return total / (m * 60);
    final b = last?.bitrate ?? 0;
    return b > 0 ? b.toDouble() : null;
  }

  // How much faster than the film needs a torrent must arrive to start.
  static const startMargin = 1.3;

  // Whether the film can start without pausing at once: its first and last bytes are here (the
  // player reads both before the first picture), and it arrives at [startMargin] times what it
  // needs, or is all here. With no length known, the two ends are enough. The helper's own answer
  // is taken when it gives one: it also needs where the film resumes, starts once 12 s of the film
  // are here from where it starts playing, and judges the speed over a second or more.
  bool ready(TorrentHealth h) {
    last = h;
    final said = h.ready;
    if (said != null) return said;
    if (!h.head || !h.tail) return false;
    if (h.total > 0 && h.have >= h.total) return true;
    final need = this.need;
    return need == null || h.speed >= need * startMargin;
  }

  // Waits, reading the torrent every [every] with [reading], until the film can start ([ready]),
  // for at most [most], or until [still] says it's no longer wanted. True if it can start; false
  // if the time ran out or it was let go. Either way the film then plays, and the readings every
  // few seconds ([read]) decide whether to move on to another copy. Read every quarter second, as
  // the helper's answer can turn at any moment and each reading is a quick local one.
  Future<bool> untilReady(
    Future<TorrentHealth?> Function() reading, {
    bool Function()? still,
    Duration most = const Duration(seconds: 20),
    Duration every = const Duration(milliseconds: 250),
  }) async {
    final until = DateTime.now().add(most);
    while (still?.call() ?? true) {
      final h = await reading();
      if (h != null && ready(h)) return true;
      if (!DateTime.now().isBefore(until)) return false;
      await Future<void>.delayed(every);
    }
    return false;
  }

  // The average speed over the last [over].
  double average(DateTime now, Duration over) {
    final recent = _speeds.where((r) => now.difference(r.$1) <= over).toList();
    if (recent.isEmpty) return 0;
    return recent.fold<int>(0, (a, r) => a + r.$2) / recent.length;
  }

  // [left] is how much of the film is still to play, when the player knows.
  String? read(TorrentHealth h, {required DateTime now, required bool started, Duration? left}) {
    last = h;
    _speeds
      ..add((now, h.speed))
      ..removeWhere((r) => now.difference(r.$1) > const Duration(minutes: 2));
    final since = now.difference(opened);
    final need = this.need;
    if (h.have >= h.total && h.total > 0) return null;
    if (!started) {
      // Nobody sending after 20 seconds, and nobody even heard of: no one is sharing it.
      if (since >= const Duration(seconds: 20) && h.peers == 0 && h.seen == 0) {
        return 'No one is sharing this torrent';
      }
      // Peers known but none sending after 30 seconds.
      if (since >= const Duration(seconds: 30) && h.peers == 0) {
        return 'No one is sending this torrent';
      }
      // Arriving, but at under a third of what the film needs.
      if (since >= const Duration(seconds: 35) &&
          need != null &&
          average(now, const Duration(seconds: 20)) < need / 3) {
        return 'The torrent is too slow for this film';
      }
      return null;
    }
    // Playing: over the last minute, well under what the film needs, so it will keep pausing.
    // Unless enough is already here: what's still to come arrives, at this speed, before the
    // film reaches it.
    final speed = average(now, const Duration(minutes: 1));
    if (since >= const Duration(seconds: 90) && need != null && speed < need * 0.6) {
      final toCome = h.total - h.have;
      if (left != null && speed > 0 && toCome / speed < left.inSeconds) return null;
      return 'The torrent is too slow for this film';
    }
    return null;
  }
}

// Internet Archive offers a torrent of every item, named after it.
String? archiveTorrent(String address) {
  final found = RegExp(r'^https://archive\.org/download/([^/]+)/').firstMatch(address);
  if (found == null) return null;
  final item = found[1]!;
  return 'https://archive.org/download/$item/${item}_archive.torrent';
}
