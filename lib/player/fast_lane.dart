// Streams at the connection's full speed. Many hosts cap each connection, so one film read
// over one connection arrives slower than the line allows. The player reads a web file through
// this small server on 127.0.0.1 instead, which fetches the parts ahead of it from the host
// several at once, as a boosted download does, and hands them over in order. A host that
// won't give parts of a file is played directly, as before. HLS streams come through it too
// (lane_hls.dart): the player is offered one picture and one sound track, and the segments are
// fetched several at once, well ahead. DASH streams are turned into the same kind of list
// (lane_dash.dart), as the player's own DASH reader fetches one segment at a time.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart'
    show AESEngine, CBCBlockCipher, KeyParameter, ParametersWithIV;
import 'package:xml/xml.dart';

import 'probe.dart';
import 'sound_order.dart';

part 'lane_dash.dart';
part 'lane_hls.dart';
part 'lane_net.dart';

// Where an MP4 keeps its index (the moov box), from the boxes at the start of the file in [head]:
// the index itself when it comes first, or else everything after the pictures and sound (the mdat
// box), as the index then follows them. Null for anything else, or when the start doesn't say.
({int from, int to})? mp4Index(Uint8List head, int total) {
  final bytes = ByteData.sublistView(head);
  var at = 0;
  while (at + 8 <= head.length) {
    var size = bytes.getUint32(at);
    final type = String.fromCharCodes(head, at + 4, at + 8);
    if (at == 0 && type != 'ftyp') return null;
    if (!RegExp(r'^[ -~]{4}$').hasMatch(type)) return null;
    var header = 8;
    if (size == 1) {
      if (at + 16 > head.length) return null;
      size = bytes.getUint64(at + 8);
      header = 16;
    } else if (size == 0) {
      size = total - at;
    }
    if (size < header) return null;
    final end = at + size;
    if (end > total) return null;
    if (type == 'moov') return (from: at, to: end - 1);
    if (end == total) return null;
    if (end > head.length) return type == 'mdat' ? (from: end, to: total - 1) : null;
    at = end;
  }
  return null;
}

// Where an MKV keeps its index (the Cues), from the first bytes of the file in [head]: the table
// near the start (the SeekHead) says how far into the film it is. The player reads it before it
// can go to where the film resumes, or to any other place. Null when the start doesn't say, and
// for anything that isn't an MKV.
({int from, int to})? mkvIndex(Uint8List head, int total) {
  // An EBML number: an element's name keeps its first bit, a size drops it. A size of all ones
  // means "unknown", returned as -1.
  (int, int)? number(int at, {bool name = false}) {
    if (at >= head.length || head[at] == 0) return null;
    final first = head[at];
    var length = 1;
    while (first & (0x80 >> (length - 1)) == 0) {
      length++;
    }
    if (length > 8 || at + length > head.length) return null;
    var value = name ? first : first & (0xff >> length);
    var ones = value == (0xff >> length);
    for (var i = 1; i < length; i++) {
      value = value << 8 | head[at + i];
      ones = ones && head[at + i] == 0xff;
    }
    return (name || !ones ? value : -1, length);
  }

  // An element's name, where its contents start, and their size.
  (int, int, int)? element(int at) {
    final n = number(at, name: true);
    if (n == null) return null;
    final s = number(at + n.$2);
    if (s == null) return null;
    return (n.$1, at + n.$2 + s.$2, s.$1);
  }

  final ebml = element(0);
  if (ebml == null || ebml.$1 != 0x1A45DFA3 || ebml.$3 < 0) return null;
  final segment = element(ebml.$2 + ebml.$3);
  if (segment == null || segment.$1 != 0x18538067) return null;
  final start = segment.$2;
  var at = start;
  int? cues;
  while (cues == null) {
    final e = element(at);
    // The first cluster of pictures: the table comes before it, if at all.
    if (e == null || e.$1 == 0x1F43B675 || e.$3 < 0) break;
    if (e.$1 == 0x114D9B74) {
      // The SeekHead: Seek entries of a name (SeekID) and a place (SeekPosition).
      var s = e.$2;
      while (s < min(e.$2 + e.$3, head.length)) {
        final seek = element(s);
        if (seek == null || seek.$3 < 0) break;
        if (seek.$1 == 0x4DBB) {
          int? id, place;
          var f = seek.$2;
          while (f < seek.$2 + seek.$3) {
            final field = element(f);
            if (field == null || field.$3 < 0 || field.$2 + field.$3 > head.length) break;
            var value = 0;
            for (var i = 0; i < field.$3 && i < 8; i++) {
              value = value << 8 | head[field.$2 + i];
            }
            if (field.$1 == 0x53AB) id = value;
            if (field.$1 == 0x53AC) place = value;
            f = field.$2 + field.$3;
          }
          if (id == 0x1C53BB6B && place != null) cues = start + place;
        }
        s = seek.$2 + seek.$3;
      }
    }
    at = e.$2 + e.$3;
  }
  if (cues == null || cues >= total) return null;
  return (from: cues, to: min(total - 1, cues + FastLane.part - 1));
}

// Hosts that sell streams of what they keep (debrid services). They ban an account that opens
// too many connections at once, so the lane uses only a few with them.
bool debridHost(Uri uri) => _debrid.hasMatch(uri.host);

final _debrid = RegExp(
  r'(real-?debrid|rdeb\.io|rdb\.so|alldebrid|debrid\.(it|link)|debrid-link|premiumize|torbox|'
  r'tb-cdn|offcloud|easydebrid|debridlink|put\.io)',
  caseSensitive: false,
);

// The debrid service a host belongs to ("realdebrid", "torbox"), or null for any other host. A
// service counts an account's connections across all of its hosts, so the lane counts them
// together too, for every film at once.
String? debridAccount(Uri uri) {
  final name = _debrid.firstMatch(uri.host)?[0]?.toLowerCase().replaceAll(RegExp('[^a-z]'), '');
  return switch (name) {
    null => null,
    'rdebio' || 'rdbso' => 'realdebrid',
    'tbcdn' => 'torbox',
    _ => name,
  };
}

// Where links from each address (its scheme, name and port) were last seen to land after their
// redirects: the debrid service of the host they landed on, or '' for any other host. An add-on's
// own link that sends the player on to a debrid host (a resolver) is judged by where it lands, as
// that's where the service counts the account's connections. Each thread keeps its own: the
// lane's from its requests, the player's from what the lane and the tests tell it.
final _landings = <String, String>{};
// When each was last seen, so the memory kept on this device forgets old ones (_HostMemory).
final _landedWhen = <String, DateTime>{};

String _originOf(Uri uri) => '${uri.scheme}://${uri.host}:${uri.port}';

// A link from [from] was seen to land at [to] (the same address when it wasn't sent on).
void noteLanding(Uri from, Uri to) {
  if (from.host.isEmpty) return;
  if (to != from) noteLinkLanding(from.toString(), to);
  final key = _originOf(from);
  final account = debridAccount(to) ?? '';
  // Kept in the order last seen: past [_mostLandings], the address seen longest ago is
  // forgotten, not every one at once (which would forget the debrid accounts in use, and their
  // connections would go uncounted).
  final was = _landings.remove(key);
  while (_landings.length >= _mostLandings) {
    final oldest = _landings.keys.first;
    _landings.remove(oldest);
    _landedWhen.remove(oldest);
  }
  _landings[key] = account;
  _landedWhen[key] = DateTime.now();
  if (was != account) _HostMemory.soon();
}

const _mostLandings = 500;

// Development only: how many addresses' landings are kept.
int get landingsKept => _landings.length;

// The debrid service a link belongs to: by its own address, or for a link sent on elsewhere, by
// where links from its address were seen to land. Null for any other.
String? accountOf(Uri uri) {
  final own = debridAccount(uri);
  if (own != null) return own;
  final landed = _landings[_originOf(uri)];
  return landed == null || landed.isEmpty ? null : landed;
}

// Whether it's known yet where links from [uri]'s address land.
bool landingKnown(Uri uri) => debridHost(uri) || _landings.containsKey(_originOf(uri));

// Development only: where links land is forgotten.
void forgetLandings() => _landings.clear();

// A stream's main list read a moment ago on the player's thread (the race at Play reads one to see
// the stream is there), by address: handed to the lane with the stream, so the lane doesn't ask
// for it again. Used once, within half a minute.
final _listsRead = <String, ({String text, Uri base, DateTime at})>{};

void rememberList(String url, String text, Uri base) {
  _listsRead.removeWhere((_, v) => DateTime.now().difference(v.at) > _listFresh);
  _listsRead[url] = (text: text, base: base, at: DateTime.now());
}

({String text, Uri base})? takeList(String url) {
  final got = _listsRead.remove(url);
  if (got == null || DateTime.now().difference(got.at) > _listFresh) return null;
  return (text: got.text, base: got.base);
}

const _listFresh = Duration(seconds: 30);

// A host's final word on a file: the link has expired or was refused (401, 403, 410), or the file
// isn't there (404). Asked again it says the same, so the copy fails at once and the player asks
// the add-ons for a fresh link instead. A 403 whose body says why is read first (refusalOf):
// too many connections at once is a host busy for a moment, as a 429, and fewer are asked of it;
// a captcha, a limit reached or hotlinking refused is final whatever the address
// ([Refusal.usedUp]), and the player goes on to the next copy rather than asking for a new link.
bool _finalAnswer(int status) => const [401, 403, 404, 410].contains(status);

// "Retry-After" as seconds or a date; null when the host didn't say, or said nonsense.
Duration? _retryAfter(String? said) {
  if (said == null || said.trim().isEmpty) return null;
  final seconds = int.tryParse(said.trim());
  if (seconds != null) return seconds < 0 ? null : Duration(seconds: seconds);
  try {
    final at = HttpDate.parse(said.trim());
    final wait = at.difference(DateTime.now());
    return wait.isNegative ? Duration.zero : wait;
  } on Object {
    return null;
  }
}

// Development only: [_retryAfter].
Duration? retryAfterOf(String? said) => _retryAfter(said);

// What the player knows of the stream and the screen, to choose the picture an HLS or DASH
// stream starts with: the connection's speed (bits a second), the screen's height in pixels, the
// sound languages wanted in order ("hi", "hin"), and where the film resumes. Any can be left out;
// with none, the sharpest picture is chosen, as the player would, and the lane steps down from it
// when the connection can't keep up.
class StreamHint {
  const StreamHint({this.bitsPerSecond, this.height, this.languages = const [], this.start});

  final int? bitsPerSecond;
  final int? height;
  final List<String> languages;
  final Duration? start;
}

// What opening a copy through the lane gives the player: the address to play (the lane's, or the
// host's own when the lane can't help) and what the host said to the lane's first request. That
// answer is the copy's check (whether it's there, sends parts, and its size), so the player
// needn't ask the host again; null when the player's own check was passed in as [known].
// [landed]: where that first request ended up after redirects, when it was asked.
typedef LaneOpen = ({String address, HostAnswer? heard, Uri? landed});

class FastLane {
  FastLane._();

  static final shared = FastLane._();

  // Each part is fetched in one request (two in one, once a host shows it's fast, as each
  // request costs a wait before its first byte). Smaller on a phone, where parts held ahead
  // take memory it has less of.
  static int part = (Platform.isAndroid ? 2 : 4) * 1024 * 1024;
  // The film's first request when it opens in order (_Source.opening): its header, which the
  // player reads before it goes on to the index and where the film resumes.
  static const firstAsk = 1024 * 1024;
  // Whether films on hosts that need it open in order (_Source.inOrder). Development only: off,
  // every film opens with its parts all at once, as before.
  static bool openInOrder = true;
  // How long the first request is asked again for while the host says too many at once.
  static const _openRetries = Duration(seconds: 6);

  // At full speed (on Wi-Fi or a computer, or on mobile data when chosen in Settings) every film
  // starts with this many connections and grows while throughput improves.
  static bool full = true;
  // Whether parts are fetched on past what's held in memory, into the store on this device, so a
  // film paused (or playing slower than it arrives) fills it. "Load ahead while paused".
  static bool loadAhead = true;

  static int get atOnce => !full ? 2 : (Platform.isAndroid ? 3 : 4);
  // Leave room in the 16-socket pool for seeks and probes. Small devices have fewer
  // parts in memory, and debrid accounts have their own lower limit (_Host.ceiling).
  static int get mostAtOnce => !full ? 4 : (small ? 8 : 12);
  // Parts held in memory ahead of the player, and more while many connections are busy, so they
  // all have work. Fewer on a TV or a box short of memory ([small]).
  static int get ahead => small ? 6 : (Platform.isAndroid ? 10 : 12);
  static int get mostAhead => !full ? ahead : (small ? 8 : (Platform.isAndroid ? 16 : 24));
  // A TV, or a device with little memory (design/tokens.dart's onTv and lowMemory), told to the
  // lane's thread as it starts (lane_worker.dart): 12 to 16 MB of parts held there, not 32.
  static bool small = false;
  // Parts brought in are also kept in a file on this device, up to this much a film, so the
  // player reading the film again (as it does when the audio or subtitle track changes: it goes
  // back to where it is and reads on) gets it from here, not from the host. The player keeps
  // only a little itself when the lane keeps this (engine.dart). Tests choose less.
  static int keptOnDisk = (Platform.isAndroid ? 512 : 1024) * 1024 * 1024;
  // Loading ahead fills up to half of that past what's in memory, so the other half still holds
  // what the player has read (and always leaves room for what's in memory).
  static int get farAhead => farFor(keptOnDisk ~/ part);

  // As [farAhead], for a store of [slots] parts.
  static int farFor(int slots) =>
      full && loadAhead ? max(0, min(slots ~/ 2, slots - mostAhead - 4)) : 0;

  // The store is sized from the room left on the device too: at most half of what's free past
  // [spare], so a film never fills the disk. Re-checked as it fills, and once a write has failed
  // (the disk full after all) every film's store is a quarter of what it would be.
  static int spare = 1024 * 1024 * 1024;
  // A write to the store has failed, so stores are kept small since.
  static bool storeShrunk = false;

  // Bytes free where the store is kept; null when that can't be told. Tests choose their own.
  static Future<int?> Function(Directory dir) freeSpace = _freeSpace;

  // Development only: every write to the store fails, as on a full disk.
  static bool breakStore = false;

  // Where those files go; tests choose their own. Null keeps nothing on disk.
  static Future<Directory?> Function() diskFolder = () async {
    try {
      // The app's own cache, not the system's temporary folder: on many Linux systems that
      // one is kept in memory, and a film's parts would fill it.
      return Directory('${(await getApplicationCacheDirectory()).path}/watcher-lane');
    } on Object {
      // No app folder (tests): the system's.
      return Directory('${Directory.systemTemp.path}/watcher-lane');
    }
  };

  // The address the timeline's stills read from, for an address of the lane's: the same film,
  // but only what's already here is handed over, and nothing more is fetched for it (9.4 in the
  // plan). Any other address is given back as it is.
  static String stills(String address) {
    final uri = Uri.tryParse(address);
    if (uri == null || uri.host != '127.0.0.1' || uri.pathSegments.length < 2) return address;
    final id = uri.pathSegments.first;
    if (!RegExp(r'^[0-9a-f]{16}$').hasMatch(id)) return address;
    return uri.replace(pathSegments: ['$id$_still', ...uri.pathSegments.skip(1)]).toString();
  }

  static const _still = '~still';

  HttpServer? _server;
  Future<HttpServer>? _starting;
  final _sources = <String, _Film>{};
  final _random = Random.secure();
  // The film the player is reading now, named by [keepOnly].
  String? _kept;
  // Bytes brought in from hosts so far. The player reads from this server on the same device,
  // which is quicker than any connection, so this is what tells how fast the film arrives. A copy
  // fetched ahead for a switch isn't counted until the player opens it: its parts come beside
  // the film's, and would make the film seem to arrive faster than it does.
  int received = 0;

  void _count(int bytes, {bool speed = true}) {
    if (speed) received += bytes;
  }

  // Connections are kept open per host (its scheme, name and port), for every film and between
  // them: the next part, segment or episode from the same host goes over one already open, with
  // no new lookup of its address and no new handshake. One left unused for a minute is closed.
  // dart:io speaks only HTTP/1.1, so a host's parts come over several connections (lane_net.dart).
  static final _clients = <String, _HostNet>{};
  // When each host's was last asked for; one not asked for in [_clientKept] is closed (its
  // connections closed a minute after their last use already), so a long session of many hosts
  // doesn't keep one for every host it ever met.
  static final _clientUsed = <String, DateTime>{};
  static const _clientKept = Duration(minutes: 10);
  static DateTime _swept = DateTime.now();

  static LaneClient _clientFor(Uri uri) {
    final test = LaneNet.test;
    if (test != null) return test(uri);
    final key = '${uri.scheme}://${uri.host}:${uri.port}';
    final now = DateTime.now();
    if (now.difference(_swept) > const Duration(minutes: 1)) _sweepClients(now);
    _clientUsed[key] = now;
    return _clients.putIfAbsent(
      key,
      () => _HostNet(
        _client()
          ..idleTimeout = const Duration(seconds: 60)
          // The connections fetching, one kept free for the part the player waits on, and room
          // for a part taken over from a connection gone quiet.
          ..maxConnectionsPerHost = accountOf(uri) != null ? 5 : 16,
      ),
    );
  }

  // Closes the hosts' clients not asked for lately. A request still under way on one finishes
  // (it isn't forced); the next request to that host opens a new client.
  static void _sweepClients(DateTime now) {
    _swept = now;
    for (final key in _clients.keys.toList()) {
      final used = _clientUsed[key];
      if (used != null && now.difference(used) <= _clientKept) continue;
      _clients.remove(key)!.io.close();
      _clientUsed.remove(key);
    }
  }

  // The device moved to another network (Wi-Fi to mobile data): the connections kept to hosts
  // went over the one before, and a request on one would wait out its 20 s read limit before
  // the part was asked again. Every one is closed now, so the parts under way fail at once and
  // are asked again from where they reached, over new connections.
  static void networkMoved() {
    for (final net in _clients.values) {
      net.io.close(force: true);
    }
    _clients.clear();
    _clientUsed.clear();
  }

  // Development only: every host's client counts as last asked for [ago], and they're swept.
  static void ageClients(Duration ago) {
    final then = DateTime.now().subtract(ago);
    for (final key in _clients.keys) {
      _clientUsed[key] = then;
    }
    _sweepClients(DateTime.now());
  }

  // Development only: how many hosts have connections kept for them.
  static int get clients => _clients.length;

  // Development only: the host at [uri]'s address is known from an earlier film: whether its
  // connections add up ([capsEach]), how many it allowed, and its speed a connection.
  static void knowHost(Uri uri, {bool? capsEach = true, int allowed = 4, double? speed}) {
    _Host._learned[_Host._origin(uri)] = (
      allowed: allowed,
      judged: false,
      wide: false,
      speed: speed,
      growing: true,
      growAgain: null,
      capsEach: capsEach,
      wait: null,
      limit: null,
      took: 0,
      when: DateTime.now(),
    );
  }

  // Development only: what was learned of hosts is forgotten, as on another network.
  static void forgetHosts() {
    _Host.forget();
    _HostMemory.forget();
  }

  // The network the device is on now (NetworkNow.key, a name with nothing in it that says
  // where): what was learned of hosts on it is taken up from this device's memory, and what was
  // learned on the one before is kept for when the device is back on it.
  static Future<void> setNetwork(String key) => _HostMemory.network(key);

  // Development only: what was learned of hosts is written to this device now.
  static Future<void> saveHosts() => _HostMemory.write();

  // What the lane learned of the host a link lands on (where it was seen to land, probe.dart's
  // linkLanding, or its own address): how fast films came from it in all lately (bytes a second,
  // its connections' speed times how many it allowed), the most connections it was seen to take
  // at once (pixeldrain's max_concurrent_downloads), and whether more connections added up
  // (false: it holds the total). Null when nothing was learned of it in the last week. On the
  // lane's own thread; the player's asks Lane.learnedOf.
  static ({double? speed, int? limit, bool? capsEach})? learnedOf(Uri link) {
    final landed = linkLanding(link.toString()) ?? link;
    final known = _Host._learned[_Host._origin(landed)] ?? _Host._learned[_Host._origin(link)];
    if (known == null || DateTime.now().difference(known.when) > _HostMemory.keep) return null;
    final speed = known.speed;
    return (
      speed: speed == null ? null : speed * max(1, known.allowed),
      limit: known.limit,
      capsEach: known.capsEach,
    );
  }

  // Every host learned of, by its address (scheme, name and port), as [learnedOf] says it, for
  // the player's thread (Lane.learnedOf): [speed, limit, capsEach].
  static Map<String, List<Object?>> learnedHosts() => {
    for (final e in _Host._learned.entries)
      if (DateTime.now().difference(e.value.when) <= _HostMemory.keep)
        e.key: [
          e.value.speed == null ? null : e.value.speed! * max(1, e.value.allowed),
          e.value.limit,
          e.value.capsEach,
        ],
  };

  // The debrid landings kept on this device, for the player's thread (the lane's own thread
  // takes them up with everything else it kept, at [setNetwork]).
  static Future<void> loadLandings() => _HostMemory.landingsOnly();

  // The player's choices for this connection: full speed, and loading ahead into the store.
  void setRules({required bool full, required bool ahead}) {
    // Full speed turns on or off as the device moves between Wi-Fi and mobile data: what was
    // learned of hosts on the other network doesn't hold on this one.
    if (full != FastLane.full) _Host.forget();
    FastLane.full = full;
    FastLane.loadAhead = ahead;
    for (final s in _sources.values.whereType<_Source>()) {
      for (final h in s.hosts) {
        h.allowed = min(h.allowed, h.ceiling);
      }
    }
  }

  // Opens a web file through the lane. Its first request asks for the film's first part on a
  // connection kept for the host, and its answer is the copy's check: whether the host is there,
  // whether it gives parts, and the size. The part keeps coming on that same connection, so the
  // picture starts on the first answer, with no separate check before it. [known] is the size
  // and type from a check the player made already, which then isn't waited for.
  //
  // [mirrors] are other hosts offering what looks like the same file: each is checked to be the
  // same, byte for byte where sampled, and then parts come from all of them at once, the nearest
  // from the fastest. [resume] is how far into the film it starts (0 to 1), whose stretch is
  // fetched with the start. Nothing is let go here: the player names the film it went on with
  // by [keepOnly], or gives back an address it no longer wants by [discard], as a slow answer
  // may arrive after it moved on. [need]: bytes a second the copy plays at (its size over its
  // length), when known: a host known to bring less opens it in order (_Source.opening).
  Future<LaneOpen> open(
    String url,
    Map<String, String> headers, {
    List<({String url, Map<String, String> headers})> mirrors = const [],
    ({int total, String? type})? known,
    double? resume,
    int? need,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      return (address: url, heard: null, landed: null);
    }
    // Waited on below when it's needed; a server that couldn't start is said there.
    final starting = _ready();
    // The copy warmed up for a switch, or the one playing when it opens again, keeps its parts:
    // they're what make the switch quick.
    final warmed = _fileOf(uri);
    if (warmed != null) {
      final address = await _address(warmed.key, warmed.value as _Source, uri, mirrors);
      return (address: address ?? url, heard: null, landed: null);
    }
    if (known != null && known.total > part) {
      final id = _newId();
      final source = _sources[id] = _Source(uri, headers, known.total, known.type, need: need);
      unawaited(source.opening(resume: resume));
      final address = await _address(id, source, uri, mirrors);
      if (address == null) _sources.remove(id)?.close();
      return (address: address ?? url, heard: null, landed: null);
    }
    final host = _Host(uri, headers);
    final clock = Stopwatch()..start();
    LaneRequest? request;
    final began = DateTime.now();
    // On a debrid account whose connections are all in use (a film still playing from it, a
    // warmed copy), it waits for room as a check does (check), up to its first answer's wait.
    // The films' fetches ahead hold back for it meanwhile (roomFor), as it's what the player
    // waits on. With no room in time, or stopped by the race, it plays directly with nothing
    // said of the host.
    final account = host.account;
    if (account != null && (_Host._accounts[account] ?? 0) >= _Host.debridMost) {
      _Host._opening[account] = (_Host._opening[account] ?? 0) + 1;
      try {
        while ((_Host._accounts[account] ?? 0) >= _Host.debridMost) {
          final stopped = _stopped[url];
          if ((stopped != null && !stopped.isBefore(began)) ||
              clock.elapsed + _roomEvery > const Duration(seconds: 10)) {
            return (address: url, heard: const HostAnswer(), landed: null);
          }
          await Future<void>.delayed(_roomEvery);
        }
      } finally {
        final n = (_Host._opening[account] ?? 1) - 1;
        if (n > 0) {
          _Host._opening[account] = n;
        } else {
          _Host._opening.remove(account);
        }
      }
      // The host's own 10 s start now: the wait for room was the account's, not the host's (it
      // left a working debrid host as little as a second, and the copy was skipped as not
      // answering).
      clock
        ..reset()
        ..start();
    }
    // Counted for its debrid account while it waits for the host's answer (up to 10 s), so
    // checks meanwhile don't take the account past its most. Once answered, the film's first
    // fetch carries it on (counted again there, with nothing in between).
    // A film opened in order (a host that holds the total, or one nothing is known of) that
    // resumes further in asks for only the first 1 MB here: the player reads its header, then
    // goes to the index and where it resumes, and the rest of the first part would only hold
    // those back (_Source.opening).
    final first = _Source.inOrder(host, need) && resume != null && resume > 0
        ? min(part, firstAsk)
        : part;
    // Too many connections from this address at once (pixeldrain's 403 that says so): asked again
    // in a moment, a couple of times, with fewer from now on.
    var tries = 0;
    LaneResponse? got;
    Refusal? refusal;
    host.running++;
    try {
      while (true) {
        request = await _laneGet(host.http, host.at, limit: const Duration(seconds: 10));
        // A race at Play went to another copy meanwhile ([stopOpening]).
        final stopped = _stopped[url];
        if (stopped != null && !stopped.isBefore(began)) throw const HttpException('Not wanted');
        (_asked[url] ??= {}).add(request);
        _send(request, headers, 'bytes=0-${first - 1}');
        final left = const Duration(seconds: 10) - clock.elapsed;
        final r = await _laneAnswer(
          request,
          left < const Duration(seconds: 1) ? const Duration(seconds: 1) : left,
        );
        host.follow(r);
        refusal = r.statusCode == 403 ? await refusalOf(r) : null;
        if (refusal != Refusal.tooMany || ++tries > 2 || clock.elapsed > _openRetries) {
          got = r;
          break;
        }
        host.refused(cap: _Source._openingRest);
        say(
          '${host.at.host} answered 403 (too many at once) to the film\'s first request: '
          'asked again in ${host.resting.inMilliseconds} ms',
        );
        _asked[url]?.remove(request);
        await Future<void>.delayed(host.resting);
      }
    } on TimeoutException {
      request?.abort();
      return (address: url, heard: const HostAnswer(timedOut: true), landed: null);
    } on IOException {
      // Stopped by the race, not the host's doing: nothing is said of the host or the copy.
      final stopped = _stopped[url];
      if (stopped != null && !stopped.isBefore(began)) {
        request?.abort();
        return (address: url, heard: const HostAnswer(), landed: null);
      }
      return (
        address: url,
        heard: HostAnswer(unreachable: true, waited: clock.elapsed),
        landed: null,
      );
    } on Object {
      request?.abort();
      return (address: url, heard: const HostAnswer(), landed: null);
    } finally {
      host.running--;
      final asked = _asked[url];
      if (asked != null && request != null) {
        asked.remove(request);
        if (asked.isEmpty) _asked.remove(url);
      }
    }
    final response = got;
    final status = response.statusCode;
    final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
    final total = status == 206
        ? int.tryParse(range.split('/').last)
        : status == 200 && response.contentLength >= 0
        ? response.contentLength
        : null;
    final heard = HostAnswer(
      status: status,
      total: total != null && total > 0 ? total : null,
      fromStart: status == 206 && range.startsWith('bytes 0-'),
      type: response.contentType?.mimeType,
      waited: clock.elapsed,
      refusal: refusal,
    );
    host.answered(clock.elapsed, moved: response.movedTo != null || tries > 0);
    final landed = host.at;
    if (!heard.parts || heard.html || total == null || total <= part) {
      // Played directly, as before: a host that sends the whole film for any request, a page,
      // or a file too small to be worth it. (A refusal's body was read already.)
      if (status != 403) _discard(response);
      return (address: url, heard: heard, landed: landed);
    }
    // Another open of the same copy may have finished meanwhile.
    final again = _fileOf(uri);
    if (again != null) {
      _discard(response);
      final address = await _address(again.key, again.value as _Source, uri, mirrors);
      return (address: address ?? url, heard: heard, landed: landed);
    }
    final id = _newId();
    final source = _sources[id] = _Source(uri, headers, total, heard.type, host: host, need: need);
    unawaited(
      source.opening(first: (request: request, response: response), asked: clock, resume: resume),
    );
    try {
      await starting;
    } on Object {
      _sources.remove(id)?.close();
      return (address: url, heard: heard, landed: landed);
    }
    final address = await _address(id, source, uri, mirrors);
    return (address: address ?? url, heard: heard, landed: landed);
  }

  // The first requests of opens under way, by the address opened, and when opens of each were
  // last stopped ([stopOpening]).
  final _asked = <String, Set<LaneRequest>>{};
  final _stopped = <String, DateTime>{};

  // The race at Play went to another copy: opens of these that are still waiting for their
  // host's first answer stop now, rather than holding the host's connections (and a debrid
  // account's few) until it comes. Each such open plays directly, as one that got no answer.
  void stopOpening(Iterable<String> urls) {
    final now = DateTime.now();
    _stopped.removeWhere((_, at) => now.difference(at) > const Duration(minutes: 1));
    for (final url in urls) {
      _stopped[url] = now;
      for (final r in _asked.remove(url) ?? const <LaneRequest>{}) {
        r.abort(const HttpException('Not wanted'));
      }
    }
  }

  // The player's first picture of the film at [address] is up: from now on a host refusing every
  // connection rests as long as it says, and nothing more is logged of its opening.
  void pictured(String address) {
    final film = _sources[_idOf(address)];
    if (film is _Source) film.showsPicture();
  }

  // What goes wrong while a film opens (a host refusing, resting), logged as a watcher-lane line
  // beside the player's watcher-start one, which says how long the first picture took. Tests
  // choose their own.
  static void Function(String line) say = (line) => debugPrint('watcher-lane $line');

  // The lane's address for a film it has parts of, once the server is up; null if it can't start.
  Future<String?> _address(String id, _Source source, Uri uri, List<_Mirror> mirrors) async {
    final HttpServer server;
    try {
      server = await _ready();
    } on Object {
      return null;
    }
    source
      ..claims += 1
      ..opened = true;
    // Looked for once per film: a reconnect opens it again with the same mirrors.
    if (mirrors.isNotEmpty) unawaited(source.addMirrors(mirrors));
    final name = uri.pathSegments.isEmpty ? 'film' : uri.pathSegments.last;
    return 'http://127.0.0.1:${server.port}/$id/${Uri.encodeComponent(name)}';
  }

  // An HLS or DASH stream through the lane (lane_hls.dart, lane_dash.dart): the address of the
  // lane's own list, offering the player one picture and one sound track, or the stream's own
  // address when the lane can't vouch for it (a protected stream, a list that doesn't read, a
  // live DASH stream), which then plays directly, as before. [hint] chooses the picture.
  // [list] is the stream's main list as the player read it a moment ago (the race at Play), so
  // it isn't asked for again.
  Future<String> wrapHls(
    String url,
    Map<String, String> headers, {
    StreamHint? hint,
    ({String text, Uri base})? list,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return url;
    final HttpServer server;
    try {
      server = await _ready();
    } on Object {
      return url;
    }
    // The same stream, open already: one warmed on a title page, or the one playing.
    final same = _sources.entries
        .where((e) => e.value is _Hls && e.value.uri == uri && !(e.value as _Hls)._closed)
        .firstOrNull;
    if (same != null) {
      final film = same.value as _Hls;
      film
        ..claims += 1
        ..opened = true;
      return film.address;
    }
    final film = await _newHls(uri, headers, hint, list, server);
    if (film == null) return url;
    film
      ..claims = 1
      ..opened = true;
    return film.address;
  }

  // An HLS or DASH stream got ready ahead of Play, as [warm] does a file: its lists read and its
  // first segments (from where it resumes) fetched, a few seconds of them, and nothing counted
  // towards how fast a film arrives until the player opens it. True once it's ready; it's let go
  // by [unwarm] unless a player has opened it.
  Future<bool> warmHls(
    String url,
    Map<String, String> headers, {
    StreamHint? hint,
    ({String text, Uri base})? list,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return false;
    if (_sources.values.any((f) => f is _Hls && f.uri == uri && !f._closed)) return true;
    final HttpServer server;
    try {
      server = await _ready();
    } on Object {
      return false;
    }
    return await _newHls(uri, headers, hint, list, server, warming: true) != null;
  }

  Future<_Hls?> _newHls(
    Uri uri,
    Map<String, String> headers,
    StreamHint? hint,
    ({String text, Uri base})? list,
    HttpServer server, {
    bool warming = false,
  }) async {
    final film = _Hls(uri, headers, hint ?? const StreamHint())..warming = warming;
    final id = _newId();
    film.base = 'http://127.0.0.1:${server.port}/$id';
    try {
      // A host that trickles its lists isn't waited out: past this the stream plays directly,
      // and the player's own wait for a stalled start takes over.
      if (!await film.prepare(first: list).timeout(hlsDeadline)) {
        film.close();
        return null;
      }
    } on Object {
      film.close();
      return null;
    }
    _sources[id] = film;
    film.begin();
    return film;
  }

  // The most an HLS or DASH stream's lists may take to read before it plays directly instead.
  static Duration hlsDeadline = const Duration(seconds: 12);

  // Whether a fragmented-MP4 (CMAF) HLS stream steps between pictures, its segments made to fit
  // the picture offered (lane_hls.dart's _Init.restyle). Off until it has been tried in the
  // player with a real stream: until then such a stream stays on the picture it started on.
  static bool fmp4Steps = false;

  // A copy of [uri] the lane has parts of. Not one its hosts have refused (an expired link): the
  // player opening it again after asking for a fresh link gets a new one.
  MapEntry<String, _Film>? _fileOf(Uri uri) => _sources.entries
      .where(
        (e) => e.value is _Source && e.value.uri == uri && (e.value as _Source).refused == null,
      )
      .firstOrNull;

  // One film plays at a time: the one at [address] stays, and parts kept for any other are let
  // go. An address that isn't this server's (a film read directly) lets go of them all.
  void keepOnly(String address) {
    final id = _idOf(address);
    _kept = id;
    for (final key in _sources.keys.where((k) => k != id).toList()) {
      _sources.remove(key)!.close();
    }
    // Named now: the opens that handed its address out are settled (see [release]).
    _sources[id]?.claims = 0;
  }

  // An address from [open] the player didn't go on with: its parts are let go, unless another
  // open or the film playing is using them.
  void discard(String address) {
    final id = _idOf(address);
    final source = id == null ? null : _sources[id];
    if (source == null) return;
    source.claims = max(0, source.claims - 1);
    _letGoIfUnused(id!);
  }

  // A copy warmed for a switch that didn't happen: its parts are let go.
  void unwarm(String url) {
    final uri = Uri.tryParse(url);
    for (final e in _sources.entries.where((e) => e.value.uri == uri).toList()) {
      final source = e.value;
      if (source is _Source) source.unpin();
      _letGoIfUnused(e.key);
    }
  }

  void _letGoIfUnused(String id) {
    final source = _sources[id];
    if (source == null || id == _kept || source.claims > 0 || source.busy) return;
    _sources.remove(id)!.close();
  }

  String _newId() => List.generate(16, (_) => _random.nextInt(16).toRadixString(16)).join();

  // Which film an address of this server's names, or null for any other address.
  String? _idOf(String address) {
    final uri = Uri.tryParse(address);
    final port = _server?.port;
    if (uri == null || port == null || uri.host != '127.0.0.1' || uri.port != port) return null;
    return uri.pathSegments.firstOrNull;
  }

  // Gets another copy ready while one plays, so switching to it doesn't stop to load: its start
  // and end (where a film keeps its header and index) and the stretch from [fraction] of the way
  // through, enough for about [seconds] of it. An MP4 whose index is bigger than one part gets
  // all of its index. True once they've arrived; false when the host won't give parts, or they
  // don't arrive within [limit].
  //
  // [light], for the copy Play would start on (a title page): only what the first picture is made
  // of, its header, its index and the part where it resumes, in order on a host that needs it
  // (_Source.warmOpening), and what came is kept when the rest doesn't arrive in time (it's let go
  // with the copy, by [unwarm]). Play then has its first picture in a moment.
  Future<bool> warm(
    String url,
    Map<String, String> headers, {
    required double fraction,
    required int bytesPerSecond,
    int seconds = 20,
    Duration limit = const Duration(seconds: 25),
    ({int total, String? type})? known,
    bool light = false,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return false;
    // Its size and type known from a test a moment ago, the host isn't asked for them again.
    final probe = known != null && known.total > part
        ? (total: known.total, type: known.type, waited: null)
        : await _probe(uri, headers);
    if (probe == null) return false;
    try {
      await _ready();
    } on Object {
      return false;
    }
    final id = _fileOf(uri)?.key ?? _newId();
    final source =
        (_sources[id] ??= _Source(uri, headers, probe.total, probe.type, forSwitch: true))
            as _Source;
    // The host has answered: its parts needn't wait for a first answer (_Source._unproven).
    final waited = probe.waited;
    final host = source.hosts.first;
    if (waited != null && !host.heard) host.answered(waited);
    if (waited != null) host.took = max(host.took, 1);
    final total = probe.total;
    final at = (fraction.clamp(0.0, 1.0) * total).floor().clamp(0, total - 1) ~/ part;
    if (light) return _warmLight(id, source, at, limit);
    final more = (bytesPerSecond * seconds / part).ceil().clamp(1, ahead);
    final last = (total - 1) ~/ part;
    var pieces = const <_Part>[];
    final clock = Stopwatch()..start();
    Future<void> arrived(Iterable<_Part> which) =>
        Future.wait([for (final p in which) p.beyond(p.length - 1)]).timeout(limit - clock.elapsed);
    try {
      // From two parts before: the place is only guessed from how far through the film it is,
      // and the switch often comes sooner than the few seconds it was aimed past.
      final wanted = {0, last, for (var k = max(0, at - 2); k <= min(at + more, last); k++) k};
      pieces = source.pin(wanted);
      // The start says where an MP4 keeps its index; when that's more than the last part, the
      // rest of it is fetched too, unless it's too big to hold ahead.
      final head = pieces.first;
      await arrived([head]);
      final index = head.skip == 0 ? mp4Index(head.data, total) : null;
      if (index != null) {
        final rest = {for (var k = index.from ~/ part; k <= index.to ~/ part; k++) k};
        if (rest.length <= ahead) pieces = source.pin({...wanted, ...rest});
      }
      await arrived(pieces);
      return true;
    } on Object {
      // No switch: what was fetched for it is let go, and the copy too if nothing else uses it,
      // so tries that keep failing don't pile up parts.
      source.unpin(pieces);
      _letGoIfUnused(id);
      return false;
    }
  }

  Future<bool> _warmLight(String id, _Source source, int at, Duration limit) async {
    final clock = Stopwatch()..start();
    Future<void> arrived(Iterable<_Part> which) =>
        Future.wait([for (final p in which) p.beyond((p.until ?? p.length) - 1)])
            .timeout(limit - clock.elapsed);
    try {
      final pieces = source.warmOpening(at);
      final head = pieces.first;
      await head.beyond(min(64 * 1024, head.length) - 1).timeout(limit - clock.elapsed);
      final start = Uint8List.sublistView(head.data, 0, head.filled);
      final mp4 = head.skip == 0 ? mp4Index(start, source.total) : null;
      final index = head.skip == 0 ? mp4 ?? mkvIndex(start, source.total) : null;
      await arrived([
        ...pieces,
        if (index != null) ...source._indexParts(index, whole: mp4 != null, pin: true),
      ]);
      return true;
    } on Object {
      // What came is kept for Play (unless the copy was let go meanwhile); [unwarm] lets it go.
      if (source._closed) _letGoIfUnused(id);
      return false;
    }
  }

  // Parts kept for a film the player has left. With [addresses], only the films at those: a
  // player closing lets go of its own film, not the next episode's copy warmed meanwhile, nor a
  // title page's. One opened again since it was named (by another player) stays for that one.
  void release([Iterable<String>? addresses]) {
    if (addresses == null) {
      for (final s in _sources.values) {
        s.close();
      }
      _sources.clear();
      _kept = null;
      return;
    }
    for (final address in addresses) {
      final id = _idOf(address);
      final film = id == null ? null : _sources[id];
      if (film == null) continue;
      if (id == _kept) _kept = null;
      if (film.claims > 0) continue;
      _sources.remove(id)!.close();
    }
  }

  // The server, started once. One that couldn't start is tried again at the next call, rather
  // than every film after it played directly for the rest of the session.
  Future<HttpServer> _ready() {
    final starting = _starting ??= _start();
    unawaited(
      starting.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_starting, starting)) _starting = null;
        },
      ),
    );
    return starting;
  }

  // Development only: the server can't start, as when the device refuses it a port.
  static bool breakServer = false;

  Future<HttpServer> _start() async {
    if (breakServer) throw const SocketException('No port');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // A player that hangs up early makes the answer's close fail: nothing more to do then.
    server.listen((request) => unawaited(_serve(request).catchError((Object _) {})));
    _server = server;
    return server;
  }

  // The file's size and type, if the host gives parts of it; null if it doesn't. On a connection
  // kept for the host, which the parts then use too.
  // How long its answer took comes too.
  static Future<({int total, String? type, Duration? waited})?> _probe(
    Uri uri,
    Map<String, String> headers,
  ) async {
    final a = await _askHost(uri, headers, limit: const Duration(seconds: 8));
    final total = a.total;
    if (!a.parts || a.html || total == null || total <= part) return null;
    return (total: total, type: a.type, waited: a.waited);
  }

  // A first-byte check before Play (watch_page.dart's checkAll), on the lane's connections and
  // under the same budget as the films': on a debrid account (by where links from its address
  // land, once that's known) it waits while the account's connections are all in use, and counts
  // with them while it's under way. One that finds no room within [limit] gives no answer, as a
  // slow host's would ("can't tell"). Where the link landed comes back with what the host said.
  Future<({HostAnswer heard, Uri? landed})> check(
    String url,
    Map<String, String> headers, {
    Duration limit = const Duration(seconds: 6),
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      return (heard: const HostAnswer(), landed: null);
    }
    final clock = Stopwatch()..start();
    final account = accountOf(uri);
    if (account != null) {
      while ((_Host._accounts[account] ?? 0) >= _Host.debridMost) {
        if (clock.elapsed + _roomEvery > limit) return (heard: const HostAnswer(), landed: null);
        await Future<void>.delayed(_roomEvery);
      }
    }
    final left = limit - clock.elapsed;
    if (left < const Duration(seconds: 1)) return (heard: const HostAnswer(), landed: null);
    Uri? landed;
    // Counted for the account at once (before _askHost's first wait), so checks that found room
    // together don't all take it.
    final heard = await _askHost(uri, headers, limit: left, landed: (to) => landed = to);
    return (heard: heard, landed: landed);
  }

  static const _roomEvery = Duration(milliseconds: 200);

  // Room on debrid account [account] for [want] connections opened outside the lane (a speed
  // test's), counted with the lane's own until they're given back ([giveBack]), so neither takes
  // the account past its most. As many as fit now; none while the lane's films fill it.
  int borrow(String account, int want) {
    final n = min(want, max(0, _Host.debridMost - (_Host._accounts[account] ?? 0)));
    if (n > 0) _Host._accounts[account] = (_Host._accounts[account] ?? 0) + n;
    return n;
  }

  void giveBack(String account, int n) {
    if (n <= 0) return;
    _Host._accounts[account] = max(0, (_Host._accounts[account] ?? 0) - n);
  }

  // Development only: connections counted for debrid account [account] now.
  static int countedFor(String account) => _Host._accounts[account] ?? 0;

  // As askHost (probe.dart), on the lane's own connections for the host. Where the link landed
  // (after its redirects) is noted for its address, and told to [landed].
  static Future<HostAnswer> _askHost(
    Uri uri,
    Map<String, String> headers, {
    required Duration limit,
    void Function(Uri)? landed,
  }) async {
    final clock = Stopwatch()..start();
    LaneRequest? request;
    // On a debrid account, counted with the films' own connections while it's under way.
    final account = accountOf(uri);
    if (account != null) _Host._accounts[account] = (_Host._accounts[account] ?? 0) + 1;
    try {
      Future<HostAnswer> ask() async {
        request = await _laneGet(_clientFor(uri), uri, limit: limit);
        final r = request!;
        headers.forEach(r.set);
        r
          ..set(HttpHeaders.rangeHeader, 'bytes=0-0')
          ..set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await _laneAnswer(r, limit);
        final waited = clock.elapsed;
        // A refusal from the address itself says nothing of where its links land.
        final to = response.movedTo;
        if (to != null || response.statusCode < 400) {
          noteLanding(uri, to ?? uri);
          landed?.call(to ?? uri);
        }
        // Only the headers are wanted: a short answer is read through, a long one cut, before the
        // account's slot is let go, so a check waiting for it doesn't open a connection too many.
        // A refusal's start says why (refusalOf).
        Refusal? refusal;
        if (response.statusCode == 403) {
          refusal = await refusalOf(response);
        } else {
          await _discarded(response).timeout(const Duration(seconds: 1), onTimeout: () {});
        }
        final status = response.statusCode;
        final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
        final total = status == 206
            ? int.tryParse(range.split('/').last)
            : status == 200 && response.contentLength >= 0
            ? response.contentLength
            : null;
        return HostAnswer(
          status: status,
          total: total != null && total > 0 ? total : null,
          fromStart: status == 206 && range.startsWith('bytes 0-'),
          type: response.contentType?.mimeType,
          waited: waited,
          refusal: refusal,
        );
      }

      return await ask().timeout(limit);
    } on TimeoutException {
      request?.abort();
      return const HostAnswer(timedOut: true);
    } on IOException {
      return HostAnswer(unreachable: true, waited: clock.elapsed);
    } on Object {
      request?.abort();
      return const HostAnswer();
    } finally {
      if (account != null) {
        _Host._accounts[account] = max(0, (_Host._accounts[account] ?? 0) - 1);
      }
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    final segments = request.uri.pathSegments;
    var id = segments.firstOrNull ?? '';
    // An address for the timeline's stills (see [stills]).
    final still = id.endsWith(_still);
    if (still) id = id.substring(0, id.length - _still.length);
    final film = _sources[id];
    if (film == null || (request.method != 'GET' && request.method != 'HEAD')) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    if (film is _Hls) return film.serve(request, segments.sublist(1), still: still);
    final source = film as _Source;
    final total = source.total;
    final asked = _range(request.headers.value(HttpHeaders.rangeHeader), total);
    if (asked == null) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      await response.close();
      return;
    }
    final (from, to, ranged) = asked;
    // Its host refused it for good (an expired link): the player hears the host's own answer,
    // rather than a connection that drops and is asked again and again, and asks for a fresh link.
    final refused = source.refused;
    if (refused != null && !source.has(from)) {
      response.statusCode = refused;
      await response.close();
      return;
    }
    if (still && !source.has(from)) {
      // Nothing here at that point yet: the still is left out rather than fetched.
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }
    response.statusCode = ranged ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..contentLength = to - from + 1;
    if (source.type != null) response.headers.set(HttpHeaders.contentTypeHeader, source.type!);
    if (ranged) response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$total');
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    // The body goes straight onto the connection. A player that lets go (as it does at every
    // skip, opening another) closes it, and writing to an HTTP answer whose player has gone
    // doesn't fail in dart:io: the reader would race on to the end of the film, fetching all of
    // it from the host. On the connection itself, its closing is heard.
    response.persistentConnection = false;
    final Socket socket;
    try {
      socket = await response.detachSocket();
    } on Object {
      return;
    }
    final left = Completer<void>();
    void leave([Object? _]) {
      if (!left.isCompleted) left.complete();
    }

    unawaited(socket.done.then(leave, onError: leave));
    socket.listen(null, onDone: leave, onError: leave, cancelOnError: true);
    var at = from;
    final reader = Object();
    _Part? last;
    try {
      while (at <= to && !left.isCompleted) {
        final index = at ~/ part;
        final _Part piece;
        if (still) {
          // Only what's here: a part in memory or on this device, or one on its way already.
          final found = await source.peek(index, at - index * part);
          if (found == null) break;
          piece = found;
        } else {
          piece = last = source.readOn(reader, index, at - index * part, last);
        }
        // Handed over as it arrives, so the film starts on the first bytes, not a whole part.
        final offset = at - piece.from;
        // A player that lets go while it waits is heard at once, so the part it waited on
        // isn't held for it.
        final waiting = piece.beyond(offset);
        if (still) {
          await Future.any([waiting, left.future]).timeout(const Duration(seconds: 2));
        } else {
          await Future.any([waiting, left.future]);
        }
        if (left.isCompleted) break;
        final end = min(piece.filled, to - piece.from + 1);
        _addBytes(socket, piece.data, offset, end);
        if (!still) source.handed(end - offset);
        // Waits while the player isn't reading, so nothing runs far ahead of it in memory.
        await socket.flush();
        at = piece.from + end;
      }
      await socket.close();
    } on Object {
      // The player let go (a seek, or the film closed), or the host failed; the player asks
      // again from where it is.
    } finally {
      if (!still) source.leave(reader);
      socket.destroy();
    }
  }

  // "bytes=a-b", "bytes=a-" or none, within the file; the last value says it was a range.
  static (int, int, bool)? _range(String? header, int total) {
    if (header == null) return (0, total - 1, false);
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (m == null) return (0, total - 1, false);
    final a = int.tryParse(m[1]!), b = int.tryParse(m[2]!);
    if (a == null) {
      // The last b bytes.
      if (b == null || b == 0) return null;
      return (max(0, total - b), total - 1, true);
    }
    if (a >= total) return null;
    return (a, min(b ?? total - 1, total - 1), true);
  }

  // Films come as they are: a host asked for compressed answers may compress a part of a film,
  // which saves nothing and breaks the count of its bytes, so none is asked for.
  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 20)
    ..autoUncompress = false
    ..userAgent = 'libmpv';

  // An answer that isn't wanted: a short one (an error page) is read through, so its connection
  // stays open for the next request; a long one, or one of unknown length (a host that ignored
  // the range sends the whole film), is cut.
  static void _discard(LaneResponse response) => unawaited(_discarded(response));

  // As [_discard], for a caller that holds an account's slot until the connection is done with.
  static Future<void> _discarded(LaneResponse response) {
    final n = response.contentLength;
    return n >= 0 && n <= 64 * 1024
        ? response.drain<void>().catchError((Object _) {})
        : response.listen(null).cancel().catchError((Object _) {});
  }

  // A header the request refuses (an add-on's with letters outside ASCII) stops the request
  // there, so it doesn't hold one of the host's few connections while nobody sends it.
  static void _send(LaneRequest request, Map<String, String> headers, String? range) {
    try {
      headers.forEach(request.set);
      request.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) request.set(HttpHeaders.rangeHeader, range);
    } on Object {
      request.abort();
      rethrow;
    }
  }

  // For the player's Stream details: the film playing through the lane, how many hosts it comes
  // from, how many connections it may use and how many are fetching now, and how much of it is
  // here ahead of the player.
  ({int hosts, int connections, int fetching, int ahead})? get playing => _sources[_kept]?.summary;

  // Development only: the address the server listens on.
  int? get port => _server?.port;

  // Development only: how many films have parts kept, and how many parts in all.
  int get films => _sources.length;
  Iterable<_Source> get _files => _sources.values.whereType<_Source>();
  int get parts => _files.fold(0, (n, s) => n + s._parts.length);
  // Development only: how many parts hold memory, how many hosts each film comes from, and how
  // many parts each keeps on this device.
  int get held => _files.fold(0, (n, s) => n + s._parts.values.where((p) => p.held).length);
  List<int> get hosts => [for (final s in _files) s.hosts.length];
  List<int> get onDisk => [for (final s in _files) s.disk.count];
  // Development only: whether any film's ticks are running (they stop while nothing is fetched).
  bool get ticking => _files.any((s) => s._ticker != null);
  // Development only: how many times films narrowed to the part the player waits on.
  int get narrowed => _files.fold(0, (n, s) => n + s.narrowed);
  // Development only: the picture an HLS stream started on, and the one it's on now, as the
  // bandwidth its list gives.
  List<(int, int)> get pictures => [for (final h in _sources.values.whereType<_Hls>()) ?h.picture];
}

typedef _Mirror = ({String url, Map<String, String> headers});

// Hands bytes [from] to [to] of [data] on to the player. dart:io copies a view smaller than its
// buffer before each write to the socket, and a big one goes out a piece at a time, what's left
// copied again for each piece: a few MB of a part were copied over and over. So a whole buffer
// goes as it is, with no copy, and anything less in slices of 64 KB, each copied about once.
void _addBytes(IOSink sink, Uint8List data, int from, int to) {
  if (from == 0 && to == data.length) return sink.add(data);
  for (var at = from; at < to; at += _slice) {
    sink.add(Uint8List.sublistView(data, at, min(at + _slice, to)));
  }
}

const _slice = 64 * 1024;

// A request and its answer, already under way.
typedef _Answer = ({LaneRequest request, LaneResponse response});

// A film the lane serves: a web file (in parts) or an HLS stream (in segments).
abstract class _Film {
  Uri get uri;
  // Wraps that handed this film's address out and haven't been named or given back yet.
  int claims = 0;
  // Kept for a switch, or being read.
  bool get busy;
  ({int hosts, int connections, int fetching, int ahead}) get summary;
  void close();
}

// One part of the file, filled in place as it arrives. Readers wait for the bytes past where
// they are, not for the whole part.
class _Part {
  // [skip] bytes at its start aren't fetched: a reader that jumped into the middle of a part
  // gets its first bytes at once instead of after everything before them.
  _Part(this.from, this.length, [this.skip = 0]) : filled = skip;

  final int from, length;
  final int skip;
  // The bytes, set aside only once its fetch reaches it: parts waiting their turn hold no
  // memory, which on a phone with many queued would be over 100 MB.
  Uint8List? _data;
  Uint8List get data => _data ??= Uint8List(length);
  bool get held => _data != null;
  int filled;
  bool started = false;
  // Fetched ahead for a switch: kept, whoever is reading, until a reader reaches it.
  bool pinned = false;
  // Fetched as the film opens (its start, its index, where it resumes), before the player asks:
  // kept a while like a switch's, but they don't hold a film the player gave back.
  bool early = false;
  // Let go because no reader is near it any more: its fetch stops.
  bool dropped = false;
  // The fetch filling it. When that one goes quiet another takes over from the byte it reached,
  // and the first stops.
  Object? owner;
  _Pull? by;
  // When its bytes last moved on (or its fetch began), and how often it was taken over.
  DateTime moved = DateTime.now();
  int rescues = 0;
  Object? _error;
  Completer<void> _changed = Completer<void>();

  // While the player waits on the part, stretches further into it come over connections of
  // their own (_Source._split): those under way, and those already here past [filled], from
  // where each starts to where it ends. [filled] reaches over each one here as the bytes before
  // it arrive, so readers still only see the part from its start.
  final spans = <_Span>[];
  final _here = <(int, int)>[];
  // It came over more than one connection, so its time isn't one connection's.
  bool split = false;

  bool get done => filled == length;
  bool get kept => pinned || early;

  // For a film opening in order (_Source.opening), how far into the part is wanted for now: its
  // header, an MKV's Cues. Its fetch stops there; the rest comes once a reader reads that far
  // (_Source.read), or once the player shows its first picture. Null for the whole part.
  int? until;
  bool get paused => until != null && filled >= until!;

  void add(List<int> chunk) => put(filled, chunk);

  // Bytes from [at] on. Bytes already here are written again as they are (each is the same
  // byte of the same file), so stretches that meet need no care.
  void put(int at, List<int> chunk) {
    final n = min(chunk.length, length - at);
    if (n <= 0) return;
    data.setRange(at, at + n, chunk);
    final end = at + n;
    final was = filled;
    if (at <= filled) {
      filled = max(filled, end);
    } else {
      _keep(at, end);
    }
    while (_here.isNotEmpty && _here.first.$1 <= filled) {
      filled = max(filled, _here.removeAt(0).$2);
    }
    // The part has moved on only when the bytes the player reads next came.
    if (filled > was) moved = DateTime.now();
    _tell();
  }

  void _keep(int from, int to) {
    final all = [..._here, (from, to)]..sort((a, b) => a.$1.compareTo(b.$1));
    _here.clear();
    for (final (a, b) in all) {
      if (_here.isNotEmpty && a <= _here.last.$2) {
        _here.last = (_here.last.$1, max(_here.last.$2, b));
      } else {
        _here.add((a, b));
      }
    }
  }

  // Where a fetch bringing the part from [at] should stop: the first byte from there on that is
  // here already or that another connection is bringing. [at] itself when one is.
  int stop(int at) {
    var end = until != null && until! > at ? until! : length;
    for (final (a, b) in _here) {
      if (a <= at && at < b) return at;
      if (a > at && a < end) end = a;
    }
    for (final s in spans) {
      if (s.from <= at && at < s.to) return at;
      if (s.from > at && s.from < end) end = s.from;
    }
    return end;
  }

  // The stretch under way that holds the byte the player reads next, if one does.
  _Span? get front => spans.where((s) => s.from <= filled && filled < s.to).firstOrNull;

  // The whole part at once, read back from this device's copy: those bytes are its own (nothing
  // else holds them), so they're kept as they are rather than copied into a second buffer. A
  // part some bytes already reached takes only the rest.
  void whole(Uint8List bytes) {
    if (_data == null && bytes.length == length) {
      _data = bytes;
      filled = length;
      moved = DateTime.now();
      _tell();
    } else {
      add(Uint8List.sublistView(bytes, filled));
    }
  }

  void fail(Object error) {
    _error = error;
    _tell();
  }

  void _tell() {
    final was = _changed;
    _changed = Completer<void>();
    was.complete();
  }

  // Waits until there are bytes past [offset]; throws if the part couldn't be had.
  Future<void> beyond(int offset) async {
    while (filled <= offset) {
      if (_error != null) throw _error!;
      await _changed.future;
    }
  }
}

// One request under way: which host, how much it has brought, and how fast lately, so one far
// slower than the others can be cut and its part asked of another connection.
class _Pull {
  _Pull(this.host, this.token, this.parts);

  _Host host;
  // What marks the parts it fills as its own (_Part.owner), and the parts it was asked for.
  final Object token;
  final List<_Part> parts;
  // The request now under way, so it can be stopped at once, not only when its next bytes come.
  LaneRequest? request;
  // Stopped from outside (its part taken over or let go), or finished.
  bool stopped = false;
  // Completes when it's stopped from outside, so a fetch waiting to ask again (a host's
  // Retry-After, up to a minute) lets go of its connection's place at once.
  final halted = Completer<void>();
  final began = DateTime.now();
  int bytes = 0, _counted = 0;
  // Bytes a second over the last moments; null until it has run a while.
  double? rate;
  // When its request now under way was sent, and when that one's first bytes came (with how
  // many it had brought before them): how far it is through its wait, and how fast it brings
  // bytes since, long before [rate] is known.
  DateTime? asked, answered;
  int _before = 0;

  void sent() {
    asked = DateTime.now();
    answered = null;
  }

  void heard() {
    if (answered != null) return;
    answered = DateTime.now();
    _before = bytes;
  }

  // Its request is sent and no byte has come yet.
  bool get waiting => request != null && !stopped && asked != null && answered == null;

  // Bytes a second since its first bytes came; null until they've come for a moment.
  double? get pace {
    final since = answered;
    if (since == null) return rate;
    final took = DateTime.now().difference(since).inMicroseconds / 1e6;
    return took < 0.1 ? rate : (bytes - _before) / took;
  }

  void tick(Duration step) {
    final now = (bytes - _counted) / (step.inMicroseconds / 1e6);
    _counted = bytes;
    if (DateTime.now().difference(began) < const Duration(seconds: 2)) return;
    rate = rate == null ? now : rate! * 0.5 + now * 0.5;
  }
}

// A stretch of a part the player waits on, brought over a connection of its own: from byte
// [from] of the part up to (not including) [to], and how far it has reached. A later split may
// move its end nearer.
class _Span extends _Pull {
  _Span(_Host host, _Part part, this.from, this.to) : at = from, super(host, Object(), [part]);

  final int from;
  int to, at;
  // When its bytes last moved on, so one gone quiet is let go and its stretch asked again.
  DateTime moved = DateTime.now();
  _Part get part => parts.first;
}

// One host a film's parts come from, with its own count of connections. A host that caps each
// connection gets more of them while that raises its speed; one that refuses gets fewer.
class _Host {
  _Host(this.uri, this.headers) : at = uri, _account = accountOf(uri) {
    allowed = min(FastLane.atOnce, ceiling);
    _takeUp(_origin(uri));
  }

  // A host the last film came from starts where that one left it, not at the start again. Never
  // past this host's most, so a debrid host keeps its few. What was learned is kept by where links
  // land ([key]): an add-on's address (hubcloud) sends some links on to pixeldrain and others to
  // R2, which are nothing alike. So first by the address given (a record from before links were
  // kept by where they land, or a host that sends nowhere), then, once the first answer shows
  // where it lands, by that ([follow]). True when something was known of [origin].
  bool _takeUp(String origin) {
    final known = _learned[origin];
    if (known == null) return false;
    final age = DateTime.now().difference(known.when);
    final open = _open(origin);
    if (age > _HostMemory.keep && !open) {
      _learned.remove(origin);
      return false;
    }
    fromBefore = true;
    allowed = known.allowed.clamp(1, ceiling);
    judged = known.judged;
    wide = known.wide;
    capsEach = known.capsEach;
    wait = known.wait;
    limit = known.limit;
    took = known.took;
    heard = wait != null || took > 0;
    // How fast it was, and whether adding more was still worth trying, only from lately: an
    // older reading (from before a restart, kept on this device) starts finding those again.
    if (age > _keepLearned && !open) return true;
    speed = known.speed;
    growing = known.growing;
    _growAgain = known.growAgain;
    return true;
  }

  // Something was learned of it before this film (see [_takeUp]).
  bool fromBefore = false;
  // The address (scheme, name and port) its links were seen to land on, once one was sent on.
  String? _landed;
  // What it's known by in what's learned: where its links land, or its own address.
  String get key => _landed ?? _origin(uri);

  // What the lane learned of each host (by its scheme, name and port) while films played: how
  // many connections it's worth, whether it gets two parts a request, how fast one connection
  // is, and whether adding more still helped. The next film from it, or the same one opened
  // again, starts there rather than at a few connections and seconds of adding more. Its speed
  // holds ten minutes after it last changed, the rest a week (kept on this device across
  // restarts, _HostMemory); each network has its own, as what a host is worth depends on the
  // line to it.
  static final _learned =
      <
        String,
        ({
          int allowed,
          bool judged,
          bool wide,
          double? speed,
          bool growing,
          DateTime? growAgain,
          bool? capsEach,
          Duration? wait,
          int? limit,
          int took,
          DateTime when,
        })
      >{};
  static const _keepLearned = Duration(minutes: 10);

  static String _origin(Uri uri) => '${uri.scheme}://${uri.host}:${uri.port}';

  // Whether a film open now comes from [origin]: what was learned of it stays, however long ago,
  // as it did when every open film's hosts were remembered each second.
  static bool _open(String origin) =>
      FastLane.shared._files.any((s) => !s._closed && s.hosts.any((h) => h.key == origin));

  static void forget() => _learned.clear();

  // Keeps what was learned of this host for the next film.
  void remember() {
    _learned[key] = (
      allowed: allowed,
      judged: judged,
      wide: wide,
      speed: speed,
      growing: growing,
      growAgain: _growAgain,
      capsEach: capsEach,
      wait: wait,
      limit: limit,
      took: took,
      when: DateTime.now(),
    );
    _HostMemory.soon();
  }

  final Uri uri;
  final Map<String, String> headers;
  // Where the host sent the last request on to (debrid links answer every part with a
  // redirect to where the file is): asked directly from then on, saving that wait on every part.
  // Back to [uri] when that address stops working (a signed link expires).
  Uri at;
  // Shared with every film from the same host, so its connections stay open between them: those
  // of where its requests go now, so a host that sends them on to a debrid host keeps to that
  // host's few.
  LaneClient get http => FastLane._clientFor(at);
  // How many may fetch parts ahead at once. One more is kept free for the part the player
  // waits on, so after a seek it goes over a connection already open.
  late int allowed;
  int get ceiling => debrid ? debridMost : FastLane.mostAtOnce;
  // A debrid account's most at once, across all of its hosts and everything the lane asks of it.
  static const debridMost = 3;
  // Requests under way to it. A debrid service's are also counted for the account, across every
  // film and every one of the service's hosts (a copy warmed for a switch, a mirror), and the
  // account as a whole keeps to the same few.
  int get running => _running;
  set running(int n) {
    final account = this.account;
    if (account != null) _accounts[account] = max(0, (_accounts[account] ?? 0) + n - _running);
    _running = n;
  }

  int _running = 0;
  // Its debrid service: by its own address, or by where its link lands (a resolver's link that
  // sends the player on to a debrid host), known from the first answer that came through one.
  String? _account;
  String? get account => _account;
  bool get debrid => _account != null;
  static final _accounts = <String, int>{};
  // Opens waiting for room on each debrid account (FastLane.open).
  static final _opening = <String, int>{};

  // Requests under way for this host's debrid account, or to this host itself when it has none.
  int get busy => account == null ? running : _accounts[account] ?? 0;
  // Whether a fetch may start on it beside those under way, past what it's allowed for reading
  // ahead: always, but on a debrid account only up to one past its most (the one kept free for
  // the part the player waits on), counting [freed] about to stop.
  // An open waiting for room on the account (FastLane.open) comes first: fetches start only
  // while that leaves room for it below the account's most, so it isn't starved by them.
  bool roomFor({int freed = 0}) =>
      !debrid || busy - freed + 2 * (_opening[account] ?? 0) <= ceiling;
  // Finding how many connections the host is worth: bytes so far, the speed at the last step,
  // and whether adding one still helps; tried again a minute after it stopped helping, or after
  // the host refused.
  int bytes = 0, counted = 0;
  double before = 0;
  bool growing = true;
  DateTime? _growAgain;
  // How fast one connection brings a part, from the parts it has brought: the parts nearest
  // the player go to the fastest host.
  double? speed;
  // A host that brought its first whole part quickly gets two parts a request from then on.
  bool judged = false, wide = false;
  // Whether one connection more raised its speed (true), or didn't the first time it was tried
  // (false: the host, or the line to it, holds the total, so more connections on the part the
  // player waits on would only add waits). Null until it's known.
  bool? capsEach;
  // How long it takes to answer a request, up to its first byte.
  Duration? wait;
  // Parts it failed in a row; after a few it's left alone for a while, and the others carry on.
  // A host dropped as the device moved from Wi-Fi to mobile data often answers again.
  int failures = 0;
  DateTime? _restUntil;
  static const _rest = Duration(seconds: 45);
  // The least it's left alone after refusing (too many at once, or busy) without saying how
  // long: asked again at once, it would only refuse again, many times a second, which is what
  // gets a debrid account banned.
  static const leastRest = Duration(seconds: 2);
  // The host's final word on the file from its own address (401, 403, 404 or 410): nothing more
  // is asked of it for this film.
  int? refusedWith;
  // When it last said too many at once, so a burst of refusals counts once.
  DateTime? _refusedAt;
  // Fast enough for two parts a request: a part in a second and a half or less.
  static double get _quick => FastLane.part / 1.5;

  bool get gone =>
      refusedWith != null || (_restUntil != null && DateTime.now().isBefore(_restUntil!));

  void rest() {
    pause(_rest);
    failures = 0;
  }

  // Left alone for [wait] (a minute at most), unless it rests longer already.
  void pause([Duration wait = leastRest]) {
    final until = DateTime.now().add(
      wait > const Duration(minutes: 1) ? const Duration(minutes: 1) : wait,
    );
    if (_restUntil == null || until.isAfter(_restUntil!)) _restUntil = until;
  }

  // How much longer it rests (told to wait, or after failing); zero when it doesn't.
  Duration get resting {
    final until = _restUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  // A rest that has just ended, once: the parts waiting for it can be asked for again.
  bool rested() {
    final until = _restUntil;
    if (until == null || DateTime.now().isBefore(until)) return false;
    _restUntil = null;
    return true;
  }

  bool get free => !gone && running < cap() && busy < ceiling;

  // A request was answered [took] after it was sent. One sent on through a redirect ([moved])
  // says only that the host answers: not how soon the address it ended at does, where the next
  // requests go (see [follow]).
  void answered(Duration took, {bool moved = false}) {
    heard = true;
    if (moved) return;
    final was = wait;
    wait = was == null ? took : was * 0.6 + took * 0.4;
  }

  // It has answered a request, in this film or one before.
  bool heard = false;

  // An answer came through redirects: the next parts go straight to where it ended. One that
  // ended on a debrid host makes this host that service's from now on, with its few connections.
  void follow(LaneResponse response) {
    final to = response.movedTo;
    if (to == null) return;
    at = to;
    noteLanding(uri, to);
    // Known from now on by where it lands: what was learned of that host comes in, when
    // something was (otherwise what was known by the address given stays, as a start).
    final lands = _origin(to);
    if (lands != _landed && lands != _origin(uri)) {
      _landed = lands;
      if (running <= 1) _takeUp(lands);
    }
    final landed = debridAccount(to);
    if (_account != null || landed == null) return;
    _account = landed;
    // Its requests under way count for the account from now.
    _accounts[landed] = (_accounts[landed] ?? 0) + _running;
    allowed = min(allowed, ceiling);
  }

  // [n] bytes of a part came in [took] on one connection.
  void sample(int n, Duration took) {
    if (n < 256 * 1024) return;
    final now = n / max(took.inMicroseconds / 1e6, 0.001);
    speed = speed == null ? now : speed! * 0.6 + now * 0.4;
  }

  // A whole part arrived in [took], from the moment it was asked for. On a phone too: a part's
  // memory is set aside only once its bytes reach it, so two parts a request hold no more than
  // two requests would.
  void timed(Duration took) {
    if (judged) return;
    judged = true;
    wide = FastLane.part / max(took.inMicroseconds / 1e6, 0.001) >= _quick;
    remember();
  }

  // Too many at once (429 or 503). While [working] other connections to it (or to its debrid
  // account) still work, that is what it takes at once: [allowed] comes down to them, it becomes
  // its [limit], and it isn't left alone (the part refused goes on the next connection free),
  // unless the film already plays and it said how long to wait. When none works it's rested:
  // for what it said ([wait], its Retry-After, a minute at most) or [leastRest], but no more
  // than [cap] when that's given (the film opening, with nothing to show yet), and never under a
  // second. Every connection refused in the same moment
  // is one refusal, not one each. Adding connections is tried again only after a minute, or
  // after its Retry-After when that's longer. True when it rests.
  bool refused({Duration? wait, int working = 0, Duration? cap}) {
    final now = DateTime.now();
    final last = _refusedAt;
    _refusedAt = now;
    growing = false;
    final again = wait != null && wait > const Duration(minutes: 1)
        ? wait
        : const Duration(minutes: 1);
    _growAgain = now.add(again);
    if (working > 0) {
      allowed = max(1, min(allowed, working));
      limit = allowed;
      // Once the film plays, a wait it said is kept to for what's asked of it next (the
      // connections working go on); while it opens, only for adding more.
      if (wait != null && cap == null && wait > Duration.zero) {
        pause(wait < _calmFor ? _calmFor : wait);
        remember();
        return true;
      }
      remember();
      return false;
    }
    if (last == null || now.difference(last) > const Duration(seconds: 2)) {
      allowed = max(1, allowed - 1);
    }
    var rest = wait != null && wait > leastRest ? wait : leastRest;
    // While the film opens, a host that said nothing of how long rests only briefly; one that
    // said longer (Retry-After) is taken at its word, rather than asked again every second.
    if (cap != null && rest > cap && !(wait != null && wait > cap)) rest = cap;
    pause(rest < _calmFor ? _calmFor : rest);
    remember();
    return true;
  }

  // The most connections at once it was seen to take: those still working when it refused one
  // more. Null until it has refused. Kept for the next film from it, whose opening parts then
  // keep to it too.
  int? limit;

  // It refused within the last second: nothing past what it allows is asked of it meanwhile (no
  // stretch of a part, no part waited on beside those running), so a host that says too many
  // hears at most one request too many a second.
  bool get calm => _refusedAt != null && DateTime.now().difference(_refusedAt!) < _calmFor;
  static const _calmFor = Duration(seconds: 1);

  // The most it was seen to answer at once, while its [limit] isn't known: while the film opens
  // ([ramp]), a host that hasn't shown how many it takes is asked for at most two more than that
  // at a time, not many at once, so one that takes only a couple refuses a request, not a burst
  // of them. Once the film plays, more are added a second at a time (tune), which is gentle
  // enough. (Not a debrid host: its account keeps to its own few, debridMost.)
  int took = 0;
  bool ramp = true;

  // [n] of its requests have answered and are under way together.
  void tookAtOnce(int n) {
    if (n <= took) return;
    took = n;
    remember();
  }

  // How many may be under way at once on it: [allowed], or one past that for a part a reader
  // waits on ([waited]) unless it said too many lately or its [limit] is known. Parts fetched
  // ahead and stretches of a part ([waited] false, or [ahead]) on a host that hasn't shown its
  // limit: no more than two past what it was seen to take.
  int cap({bool waited = false, bool ahead = false}) {
    var most = waited && limit == null && !calm ? allowed + 1 : allowed;
    if (limit != null) most = min(most, limit!);
    if (ramp && limit == null && !debrid && (!waited || ahead)) most = min(most, took + 2);
    return most;
  }

  // Whether a part a reader waits on may start on it now beside those under way (see [cap]).
  bool get takesMore => !gone && running < cap(waited: true);

  // Stretches of a part (_Source._split) went wrong on it while its other connections worked:
  // none are split off to it for a while, and its parts come whole.
  DateTime? _splitAgain;
  bool get splits => _splitAgain == null || DateTime.now().isAfter(_splitAgain!);
  void unsplit() => _splitAgain = DateTime.now().add(const Duration(seconds: 30));

  // Compare saturated intervals only. Give new sockets a second sample to finish
  // connecting before treating a slow interval as a plateau.
  int _weak = 0;
  bool tune(Duration step) {
    final rate = (bytes - counted) / (step.inMicroseconds / 1e6);
    counted = bytes;
    final again = _growAgain;
    if (!growing && again != null && DateTime.now().isAfter(again)) {
      growing = true;
      before = 0;
      _growAgain = null;
    }
    if (gone || !growing || running < allowed || rate <= 0 || allowed >= ceiling) return false;
    if (before > 0 && rate < before * 1.08) {
      if (++_weak < 4) return false;
      _weak = 0;
      growing = false;
      capsEach ??= false;
      _growAgain = DateTime.now().add(Duration(seconds: limit == null ? 15 : 60));
      return false;
    }
    _weak = 0;
    // Grow by about half when the last sockets made nearly proportional gains.
    // Otherwise try just one. Never open extra probes on a restricted account.
    if (before > 0) capsEach = true;
    final full = before > 0 && rate >= before * (1 + _added / max(1, allowed - _added) * 0.8);
    before = rate;
    // Past what it was seen to take: tried again only now, a minute or more after it refused.
    if (limit != null && allowed >= limit!) limit = null;
    _added = min(full && FastLane.full ? max(2, allowed ~/ 2) : 1, ceiling - allowed);
    allowed += _added;
    return true;
  }

  // How many the last step added.
  int _added = 1;
}

// One film's parts, and the hosts they come from. The same file offered by more than one host
// (several add-ons often find the same release) is fetched from all of them at once, so their
// speeds add up, and when one fails mid-film the others carry on with nothing lost. The player
// can read from two places at once (the start of a file and its index at the end), so each
// reader keeps the parts around it, and only parts no reader needs are let go.
class _Source extends _Film {
  _Source(
    this.uri,
    Map<String, String> headers,
    this.total,
    this.type, {
    _Host? host,
    this.forSwitch = false,
    this.need,
  }) {
    hosts.add(host ?? _Host(uri, headers));
    disk = _DiskParts.open(FastLane.keptOnDisk ~/ FastLane.part);
  }

  @override
  final Uri uri;
  final int total;
  final String? type;
  // Bytes a second the film plays at, when the player said (FastLane.open).
  final int? need;
  final hosts = <_Host>[];
  final _parts = <int, _Part>{};
  // Opened to be fetched ahead for a switch (FastLane.warm). Its bytes count towards how fast
  // the film arrives only once the player opens it.
  final bool forSwitch;
  bool get _forSpeed => !forSwitch || opened;
  // The player has opened it (see FastLane._address).
  bool opened = false;
  // Its hosts' final word on it, once every one has refused it from its own address (an expired
  // link, a file gone): nothing more is fetched, and the player hears this (FastLane._serve).
  int? get refused => hosts.every((h) => h.refusedWith != null) ? hosts.first.refusedWith : null;
  // Parts kept on this device (see FastLane.keptOnDisk).
  late final _DiskParts disk;
  // Where each reader is, by part, and where the last one was, for loading ahead after the
  // player stops reading for a while (paused, with its own store full).
  final _readers = <Object, int>{};
  final _reads = <Object, int>{};
  // What each reader's last full read saw (see [readOn]), and parts lost to a failed fetch.
  final _seen = <Object, ({int allowed, int ahead, int far, int hosts, int lost})>{};
  int _lost = 0;
  int? _lastAt;
  // The first part the store had no room for, while the player stays where it is.
  int? _storeFull;
  // Ticks only while something is being fetched, and a few seconds after (see [_tick]).
  Timer? _ticker;
  static const _step = Duration(milliseconds: 500);
  var _ticks = 0, _idle = 0;
  static const _idleTicks = 6;
  bool _closed = false;
  // Completes when the film is let go, waking fetches that wait to ask a host again.
  final _closing = Completer<void>();
  // For each host told to rest, the moment its rest ends (see [_afterRest]).
  final _restEnds = <_Host, Timer>{};
  // Requests under way, cut when the film is let go: the connections are shared, so they can't
  // just be closed.
  final _asking = <LaneRequest>{};
  final _pulls = <_Pull>{};
  // Mirrors were looked for, or are being.
  bool _mirrored = false;
  // Parts fetched for a switch stay while the player settles on this copy (its header, its index,
  // then where the film is), until this time after it starts reading; then only those near a
  // reader do, wherever it landed.
  DateTime? _pinsEnd;
  // The part the player waits on after opening, resuming or a seek, and where in it: until its
  // first bytes are in, only it and the part after it are fetched (see [_narrow]).
  _Part? _urgent;
  int _urgentAt = 0;
  // Development only: how many times the lane narrowed to the part the player waits on.
  int narrowed = 0;
  // How much of the waited-on part comes first before the lane widens to parts further ahead.
  static const _firstBytes = 1536 * 1024;
  // A part the player waits on with nothing arriving this long is asked of another connection.
  static const _quiet = Duration(seconds: 3);
  // The part a reader waits on after opening, resuming, a seek or a reconnect, until it's all
  // here: its rest comes over several connections at once, the nearest bytes first (see
  // [_split]), on hosts that cap each connection.
  _Part? _waitedOn;
  // The least a connection of its own is asked for: any less and its wait for a first byte
  // would cost more than it saves.
  static const _leastSpan = 256 * 1024;
  // The part where the film resumes, when it was opened to resume.
  int? _resumeAt;
  // Bytes handed to the player so far, and when the first were. Until the player has something
  // to show (see [_showing]), a host that refuses every connection rests only [_openingRest].
  int _handed = 0;
  DateTime? _handedFirst;
  // The player said its first picture is up (FastLane.pictured).
  bool pictured = false;

  void showsPicture() {
    pictured = true;
    _pump();
  }

  // Opened in order (see [opening]): what the first picture is made of comes one stretch after
  // another, [_sequence], each asked for as the one before is about to end ([_clearIn]), and
  // nothing else is fetched but what a reader is at, until the player has something to show
  // ([_inOrder]). Then it goes on as any film.
  bool _ordered = false;
  final _sequence = <int>[];
  Timer? _orderTimer, _orderEnd;
  bool _orderOver = false;
  // A player that doesn't say when its picture is up: in order no longer than this after its
  // first bytes.
  static const _orderShowsAfter = Duration(seconds: 8);
  // A host's wait for a first byte, before one is known (one whose answers came redirected).
  static const _guessWait = Duration(milliseconds: 500);
  static const _long = Duration(days: 1);

  bool get _inOrder =>
      _ordered &&
      !pictured &&
      _handed < FastLane.part &&
      (_handedFirst == null || DateTime.now().difference(_handedFirst!) < _orderShowsAfter);

  // Whether a film from [h] opens in order: a host that holds the total rather than each
  // connection (more connections there only share it out, and the bytes the player waits on get
  // a fifth of it), one known to bring less than the film needs ([need], bytes a second), or one
  // nothing is known of yet (not a debrid service's, whose few connections add up): pixeldrain,
  // the most common host, holds the total per address and refuses a parallel first open. A host
  // whose connections add up (R2) opens with its parts all at once once that's known.
  static bool inOrder(_Host h, int? need) {
    if (!FastLane.openInOrder) return false;
    if (h.capsEach == false) return true;
    // A debrid service counts an account's connections, not its speed: its few add up.
    if (!h.fromBefore && !h.debrid) return true;
    final speed = h.speed;
    return need != null && speed != null && speed * max(1, h.allowed) < need;
  }

  static const _openingRest = Duration(seconds: 1);
  static const _showsAfter = Duration(seconds: 2);

  @override
  bool get busy => _readers.isNotEmpty || _parts.values.any((p) => p.pinned);

  // [n] bytes went to the player.
  void handed(int n) {
    _handed += n;
    _handedFirst ??= DateTime.now();
    // A player that never says its picture is up: the order ends in time all the same, even with
    // nothing being fetched then to wake it.
    if (_ordered && !_orderOver) _orderEnd ??= Timer(_orderShowsAfter, () => _pump());
    // A part handed over: the player shows by now, and the film goes on as any.
    if (_ordered && !_orderOver && !_inOrder) Timer.run(_pump);
  }

  // Whether the player has something to show: it said its picture is up, or it has had a part's
  // worth, or its first bytes came a few seconds ago (a player that doesn't say). Until then the
  // film is opening: what goes wrong is logged (FastLane.say), and a host refusing every
  // connection isn't rested long.
  bool get _showing =>
      pictured ||
      _handed >= FastLane.part ||
      (_handedFirst != null && DateTime.now().difference(_handedFirst!) >= _showsAfter);

  // No host has answered a request yet, nor is anything known of one from before (a debrid
  // account's few are known: debridMost): only the
  // film's first part is asked for until one does (see [_pump]), so a host that takes only a
  // few connections isn't sent many at once before anything is known of it. A few seconds at
  // most, and not once the first part is here (from this device's store, say).
  bool get _unproven =>
      hosts.every((h) => !h.heard && h.limit == null && !h.debrid) &&
      !(_parts[0]?.done ?? false) &&
      DateTime.now().difference(_born) < const Duration(seconds: 5);
  final _born = DateTime.now();

  @override
  ({int hosts, int connections, int fetching, int ahead}) get summary {
    final at = _at ?? 0;
    return (
      hosts: hosts.where((h) => !h.gone).length,
      connections: _allowed,
      fetching: _parts.values.where((p) => p.started && p.filled < p.length).length,
      ahead:
          _parts.entries
              .where((e) => e.key >= at)
              .fold(0, (n, e) => n + e.value.filled - e.value.skip) +
          disk.after(at, _parts.keys.toSet()) * FastLane.part,
    );
  }

  int get _allowed => hosts.where((h) => !h.gone).fold(0, (n, h) => n + h.allowed);
  int get _ahead => max(FastLane.ahead, min(_allowed * 2, FastLane.mostAhead));
  int get _last => (total - 1) ~/ FastLane.part;
  // How far past the parts in memory the store is filled: only with a store to fill.
  int get _far => disk.ready ? FastLane.farFor(disk.slots) : 0;
  // Where the player mainly reads: the reader that has read the most parts (another may look at
  // the index at the end for a moment), or where the last one was.
  int? get _at {
    final main = _reads.entries.fold<MapEntry<Object, int>?>(
      null,
      (m, e) => m == null || e.value > m.value ? e : m,
    );
    return main == null ? _lastAt : _readers[main.key] ?? _lastAt;
  }

  // Whether the player is still waiting for the first bytes where it opened, resumed or sought.
  bool get _narrow {
    final u = _urgent;
    if (u == null) return false;
    if (u.dropped || u.done || u.filled >= min(u.length, _urgentAt + _firstBytes)) {
      _urgent = null;
      return false;
    }
    return true;
  }

  // The start of a new film, an MP4's or MKV's index and where the film resumes. The index is
  // found from the first bytes of the start. The start may come on the lane's first request,
  // [first], already answered.
  //
  // On a host whose connections add up (R2), all of them at once, with the part after the start
  // and after where it resumes. On one that holds the total for the address (pixeldrain), or one
  // slower than the film, or one nothing is known of, in order ([inOrder]): parts asked for at
  // once share the host's speed, and the bytes the player waits on would come at a fraction of
  // it. So the header first (1 MB when the film resumes further in, as the player goes on to the
  // index then), then the index (an MKV's first 1 MB of it), then where the film resumes; each
  // asked for as the one before is about to end, so its wait for a first byte isn't added on. The
  // rest waits for the first picture (see [_inOrder]).
  Future<void> opening({_Answer? first, Stopwatch? asked, double? resume}) async {
    if (_closed) {
      if (first != null) FastLane._discard(first.response);
      return;
    }
    final at = resume == null ? null : (resume.clamp(0.0, 1.0) * total).floor() ~/ FastLane.part;
    _resumeAt = at;
    final jumps = at != null && at > 1 && at < _last;
    final head = _parts.putIfAbsent(0, () => _newPart(0))..early = true;
    _ordered = inOrder(hosts.first, need);
    if (_ordered) {
      if (jumps && head.filled < FastLane.firstAsk) {
        head.until ??= min(head.length, FastLane.firstAsk);
      }
      _sequence
        ..clear()
        ..addAll([0, if (jumps) at]);
      for (final k in _sequence) {
        _parts.putIfAbsent(k, () => _newPart(k)).early = true;
      }
      if (first != null) {
        _start([(0, head)], hosts.first, first: first, asked: asked);
        _pump();
      } else {
        _early({0});
      }
    } else {
      if (first != null) _start([(0, head)], hosts.first, first: first, asked: asked);
      // Where it resumes before the part after the start: the player reads that first.
      _early({
        0,
        if (jumps) ...[at, at + 1],
        if (_last > 0) 1,
      });
    }
    try {
      await head.beyond(min(64 * 1024, head.length) - 1).timeout(const Duration(seconds: 15));
    } on Object {
      return;
    }
    if (_closed || head.dropped || head.skip != 0) return;
    final start = Uint8List.sublistView(head.data, 0, head.filled);
    final mp4 = mp4Index(start, total);
    final index = mp4 ?? mkvIndex(start, total);
    if (index == null) return;
    if (_ordered) {
      _indexParts(index, whole: mp4 != null);
      return;
    }
    final rest = {for (var k = index.from ~/ FastLane.part; k <= index.to ~/ FastLane.part; k++) k};
    if (rest.length <= FastLane.mostAhead) _early(rest);
  }

  // The index's stretch: an MP4's all of it ([whole]), an MKV's first 1 MB (its Cues: the rest
  // comes if the player reads on). Only that stretch of its parts is asked for. In order, it goes
  // after the header and before where the film resumes. Kept for the opening, or for a copy got
  // ready ahead of Play ([pin]). Too big to hold ahead, none.
  List<_Part> _indexParts(({int from, int to}) index, {required bool whole, bool pin = false}) {
    final part = FastLane.part;
    final to = whole ? index.to : min(index.to, index.from + FastLane.firstAsk - 1);
    final ks = [for (var k = index.from ~/ part; k <= to ~/ part; k++) k];
    if (ks.length > FastLane.mostAhead || _closed) return const [];
    final made = <_Part>[];
    for (final k in ks) {
      final from = k * part;
      final length = min(part, total - from);
      var p = _parts[k];
      if (p == null) {
        p = _parts[k] = _Part(from, length, max(0, index.from - from));
        if (to - from + 1 < length) p.until = to - from + 1;
      }
      if (pin) {
        p.pinned = true;
      } else {
        p.early = true;
      }
      made.add(p);
    }
    if (_ordered && !_orderOver) {
      final resume = _sequence.indexOf(_resumeAt ?? -1);
      _sequence.insertAll(resume < 0 ? _sequence.length : resume, [
        for (final k in ks)
          if (!_sequence.contains(k)) k,
      ]);
    }
    _pump();
    return made;
  }

  // A copy got ready ahead of Play, lightly (FastLane.warm's [light]): its header (1 MB when it
  // resumes further in), then its index once the header says where ([_indexParts]), and the part
  // where it resumes, [at]. In order on a host that needs it, as at Play ([inOrder]).
  List<_Part> warmOpening(int at) {
    if (_closed) throw const HttpException('Stopped');
    final jumps = at > 1 && at < _last;
    if (!opened && _parts.isEmpty) {
      _ordered = inOrder(hosts.first, need);
      _resumeAt = at;
      final head = _parts[0] = _newPart(0);
      if (jumps) head.until = min(head.length, FastLane.firstAsk);
      if (_ordered) {
        _sequence
          ..clear()
          ..addAll([0, if (at > 0) at]);
      }
    }
    return pin({0, at});
  }

  // The next part in the order not yet asked for: null when each is under way or here.
  int? get _nextInOrder {
    for (final k in _sequence) {
      final p = _parts[k];
      if (p == null || p.done || p.paused || p.dropped || p.started) continue;
      return k;
    }
    return null;
  }

  // How long until [pull] has brought what it was asked for, from how fast its bytes come (its
  // host's, before they do) and what's left of its wait for a first byte. Long when that can't be
  // told yet.
  Duration _finishIn(_Pull pull) {
    final h = pull.host;
    var left = 0;
    if (pull is _Span) {
      left = max(0, pull.to - pull.at);
    } else {
      for (final p in pull.parts) {
        if (p.done || !identical(p.owner, pull.token)) continue;
        left += max(0, p.stop(p.filled) - p.filled);
      }
    }
    final pace = pull.pace ?? h.speed;
    if (pace == null || pace <= 0) return _long;
    var seconds = left / pace;
    if (pull.answered == null) {
      final asked = pull.asked;
      final waited = asked == null ? Duration.zero : DateTime.now().difference(asked);
      final wait = h.wait ?? _guessWait;
      if (waited < wait) seconds += (wait - waited).inMicroseconds / 1e6;
    }
    return Duration(microseconds: (seconds * 1e6).round());
  }

  // How long until the next part in order may be asked of [h]: once every fetch on it now will
  // be done by the time a new request's first byte would come. Zero when that's now.
  Duration _clearIn(_Host h) {
    final wait = h.wait ?? _guessWait;
    var most = Duration.zero;
    for (final p in _pulls) {
      if (p.stopped || !identical(p.host, h)) continue;
      final d = _finishIn(p) - wait;
      if (d > most) most = d;
    }
    return most;
  }

  // The order is looked at again in [d] (when the fetches under way are about to end).
  void _orderLater(Duration d) {
    if (_orderTimer != null || _closed) return;
    const least = Duration(milliseconds: 20), most = Duration(milliseconds: 250);
    _orderTimer = Timer(
      d < least
          ? least
          : d > most
          ? most
          : d,
      () {
        _orderTimer = null;
        _pump();
      },
    );
  }

  // In order, the part a reader now waits on ([k]) has the host to itself: fetches of parts the
  // player has gone past in the order, and of parts outside it, stop, unless they're about to end
  // anyway. They keep what came.
  void _yieldTo(int k) {
    final mine = _sequence.indexOf(k);
    for (final pull in _pulls.toList()) {
      if (pull is _Span || pull.stopped) continue;
      final next = pull.parts.where((p) => !p.done && identical(p.owner, pull.token)).firstOrNull;
      if (next == null) continue;
      final q = next.from ~/ FastLane.part;
      if (q == k || q == k + 1 || _readers.values.contains(q)) continue;
      final place = _sequence.indexOf(q);
      // Still to come in the order: it was asked for only as the one before it was ending.
      if (place >= 0 && (mine < 0 || place > mine)) continue;
      if (_finishIn(pull) <= (pull.host.wait ?? _guessWait)) continue;
      if (place >= 0) _sequence.remove(q);
      FastLane.say(
        '${pull.host.uri.host}: part $q let wait for part $k, which the player waits on',
      );
      _stop(pull);
    }
  }

  // A reader read on past a part's stretch for the opening ([_Part.until]): still there after
  // [_pastGrace], it wants the rest, which comes then.
  void _readsPast(Object reader, int k, _Part p) {
    if (_past.containsKey(p)) return;
    _past[p] = Timer(_pastGrace, () {
      _past.remove(p);
      if (_closed || p.until == null || _readers[reader] != k || !identical(_parts[k], p)) return;
      p.until = null;
      if (!p.started) _start([(k, p)], _pick(urgent: true));
      _pump();
    });
  }

  final _past = <_Part, Timer>{};
  static const _pastGrace = Duration(milliseconds: 300);

  // The film shows (or would, by now): what was held for the order is fetched as for any film.
  void _endOrder() {
    if (_orderOver) return;
    _orderOver = true;
    _orderTimer?.cancel();
    _orderTimer = null;
    _sequence.clear();
    for (final e in _parts.entries) {
      final p = e.value;
      if (p.until == null) continue;
      p.until = null;
      // The rest of the header, when the film went on elsewhere: only if a reader is near it.
      if (!_near(e.key, 0, _ahead)) p.early = false;
    }
  }

  // Parts the player will read as the film opens start at once, past the connections allowed
  // for reading ahead (up to one more than a host's most, so a debrid host isn't asked for more;
  // there, counted over the whole account), but never past what a host was seen to take (its
  // limit). From a host nothing is known of yet, only the first part, until it has answered.
  List<_Part> _early(Set<int> indices) {
    final parts = [for (final k in indices) _parts.putIfAbsent(k, () => _newPart(k))..early = true];
    for (final (i, p) in parts.indexed) {
      final k = indices.elementAt(i);
      if (k != 0 && _unproven) continue;
      final host = _pick(urgent: true);
      if (p.started || _closed || host == null || host.busy >= host.ceiling) continue;
      // Not past what a host that hasn't shown its limit was seen to take (_Host.cap).
      if (host.running >= host.cap(waited: true, ahead: true)) continue;
      _start([(k, p)], host);
    }
    _pump();
    return parts;
  }

  _Part _newPart(int k) {
    final from = k * FastLane.part;
    return _Part(from, min(FastLane.part, total - from));
  }

  // Adds hosts that offer this same file. Each must give the same size and the same bytes at the
  // start and in the middle, so a different release of the same name never gets mixed in. Every
  // host is asked at once.
  Future<void> addMirrors(List<_Mirror> mirrors) async {
    if (_mirrored) return;
    _mirrored = true;
    // Not while the film opens (its first part arriving, or a reader waiting for its first
    // bytes): their samples would take connections the film's start needs, and a host that
    // takes only a few would refuse the film's own.
    bool opening() => !_showing && (_urgent != null || !(_parts[0]?.done ?? true));
    for (var waited = 0; opening() && !_closed && waited < 60; waited++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (_closed) return;
    final first = hosts.first;
    final samples = [0, total ~/ 2];
    Future<List<int>?> sample(_Host h, int at) async {
      // A debrid account's connections are counted for these too, and they wait for room
      // (the film's own fetches come first), giving up after a while: the next open looks again.
      for (var waited = 0; h.debrid && h.busy >= h.ceiling; waited++) {
        if (waited >= 60 || _closed) return null;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      LaneRequest? request;
      h.running++;
      try {
        request = await _laneGet(h.http, h.at, limit: const Duration(seconds: 10));
        FastLane._send(request, h.headers, 'bytes=$at-${at + 65535}');
        final response = await _laneAnswer(request, const Duration(seconds: 10));
        h.follow(response);
        final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
        if (response.statusCode != 206 || range != 'bytes $at-${at + 65535}/$total') {
          FastLane._discard(response);
          return null;
        }
        final got = BytesBuilder(copy: false);
        await response.timeout(const Duration(seconds: 10)).forEach(got.add);
        return got.takeBytes();
      } on TimeoutException {
        request?.abort();
        return null;
      } on Object {
        return null;
      } finally {
        h.running--;
      }
    }

    // Each host once, however many add-ons offer it.
    final seen = <Uri>{};
    final candidates = [
      for (final m in mirrors)
        if (Uri.tryParse(m.url) case final uri?
            when !hosts.any((h) => h.uri == uri) && seen.add(uri))
          _Host(uri, m.headers),
    ];
    final mine = Future.wait([for (final at in samples) sample(first, at)]);
    await Future.wait([
      for (final candidate in candidates)
        () async {
          final theirs = await Future.wait([for (final at in samples) sample(candidate, at)]);
          final own = await mine;
          for (final (i, bytes) in theirs.indexed) {
            if (bytes == null || own[i] == null || !_same(bytes, own[i]!)) return;
          }
          if (_closed || hosts.any((h) => h.uri == candidate.uri)) return;
          hosts.add(candidate);
          _pump();
        }(),
    ]);
    // The first host didn't answer: the next open (a reconnect) may look again.
    if ((await mine).contains(null)) _mirrored = false;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _near(int k, int behind, int before) {
    if (_readers.isEmpty && _lastAt != null) {
      return k >= _lastAt! - behind && k <= _lastAt! + before;
    }
    return _readers.values.any((at) => k >= at - behind && k <= at + before);
  }

  // Whether a part is worth fetching from a host now: kept for a switch or the start, near a
  // reader, or within the stretch loaded ahead into the store and not there already (while the
  // store keeps up with writing what comes; see _DiskParts.behind). While the
  // player waits for its first bytes after opening or a seek, only the part it waits on and the
  // one after it (and those kept for the start): every connection on them, none on parts it
  // won't need for a while.
  bool _wanted(int k) {
    final p = _parts[k]!;
    if (p.kept) return true;
    if (_narrow) {
      final at = _urgent!.from ~/ FastLane.part;
      return k == at || k == at + 1;
    }
    return _near(k, 0, _ahead) || (!disk.behind && _near(k, 0, _ahead + _far) && !disk.has(k));
  }

  // Whether the byte at [at] is here already, or on its way (for the timeline's stills).
  bool has(int at) {
    final k = at ~/ FastLane.part;
    final p = _parts[k];
    return disk.has(k) ||
        (p != null && p.started && !p.dropped && p.skip <= at - k * FastLane.part);
  }

  // A part for the timeline's stills: only one in memory or on this device, or on its way, and
  // nothing new is fetched for it; null when there's none. It isn't counted as a reader, so the
  // lane fetches nothing around it.
  Future<_Part?> peek(int k, int offset) async {
    final p = _parts[k];
    if (p != null && p.started && !p.dropped && p.skip <= offset) return p;
    if (!disk.has(k)) return null;
    final from = k * FastLane.part;
    final length = min(FastLane.part, total - from);
    final bytes = await disk.take(k, length);
    if (bytes == null) return null;
    return _Part(from, length)..whole(bytes);
  }

  // A reader reading on from byte [offset] of part [index], having read [last] before. Within the
  // same part, while nothing [read] looks at has changed, only its count of reads moves on: the
  // full read (every part around it, and what to fetch) came every 64 KB, though what it decides
  // changes only with the part, a part lost, the connections or the rules. The part the player
  // waits on after opening or a seek still has the full read each time, as its rest is shared out
  // over connections as they come free.
  _Part readOn(Object reader, int index, int offset, _Part? last) {
    if (last == null ||
        _closed ||
        last.dropped ||
        _readers[reader] != index ||
        !identical(_parts[index], last) ||
        identical(_waitedOn, last) ||
        identical(_urgent, last) ||
        (last.until != null && offset >= last.until!) ||
        _seen[reader] != _state ||
        _pinsDue) {
      return read(reader, index, offset);
    }
    _reads[reader] = (_reads[reader] ?? 0) + 1;
    final at = _at;
    if (_lastAt != at) _storeFull = null;
    _lastAt = at;
    return last;
  }

  // What a full read depends on beyond the reader's own place: the connections allowed, how far
  // ahead parts are held and loaded, the hosts, and parts lost to a failed fetch.
  ({int allowed, int ahead, int far, int hosts, int lost}) get _state =>
      (allowed: _allowed, ahead: _ahead, far: _far, hosts: hosts.length, lost: _lost);

  // Parts kept for a switch or the start are to be timed, or their time is up (see [read]).
  bool get _pinsDue {
    final end = _pinsEnd;
    return end == null ? _parts.values.any((p) => p.kept) : DateTime.now().isAfter(end);
  }

  // A reader is at byte [offset] of part [index]: that one and those after it are fetched, and
  // parts no reader is near any more (after a seek) are let go.
  _Part read(Object reader, int index, int offset) {
    // A film let go while a reader waited to send more: nothing more comes for it.
    if (_closed) throw const HttpException('Stopped');
    final fresh = !_readers.containsKey(reader);
    final before = _at;
    final alone = !_readers.entries.any((r) => r.key != reader && r.value == index);
    // A new reader far from where the player was reads from a new place: a seek. What was being
    // fetched around the old place stops, and the connections go to the new one. Not for a look
    // at the end of the file (where films keep their index), nor at parts kept for the start.
    final kept = _parts[index]?.kept ?? false;
    if (fresh &&
        before != null &&
        !kept &&
        index < _last - 1 &&
        (index < before - 1 || index > before + _ahead)) {
      _moved(index);
    }
    _readers[reader] = index;
    _reads[reader] = (_reads[reader] ?? 0) + 1;
    final at = _at;
    if (_lastAt != at) _storeFull = null;
    _lastAt = at;
    final now = DateTime.now();
    if (_pinsEnd == null) {
      if (_parts.values.any((p) => p.kept)) _pinsEnd = now.add(const Duration(seconds: 20));
    } else if (now.isAfter(_pinsEnd!)) {
      for (final p in _parts.values) {
        p
          ..pinned = false
          ..early = false;
      }
      _pinsEnd = null;
    }
    _letGoFar();
    // A part that won't reach this byte for a while, or never will (its fetch began later in
    // it), is fetched again from here, unless another reader is using it.
    final old = _parts[index];
    if (old != null &&
        (old.skip > offset || (alone && old.filled + 1024 * 1024 < offset && !old.done))) {
      _parts.remove(index);
      old
        ..dropped = true
        ..fail(const HttpException('Replaced'));
    }
    if (!_parts.containsKey(index)) {
      final from = index * FastLane.part;
      _parts[index] = _Part(from, min(FastLane.part, total - from), offset);
    }
    for (var k = index; k <= min(index + _ahead, _last); k++) {
      _parts.putIfAbsent(k, () => _newPart(k));
    }
    // A fetch whose part was just let go or replaced stops now, not when its next bytes come.
    _cutStale();
    final here = _parts[index]!
      ..pinned = false
      ..early = false;
    // The player reads past the stretch wanted of it for the film's opening: the rest comes now
    // for a reader that starts there. One reading on into it may only be the lane filling its
    // connection ahead of the player, which is about to go to the index or where it resumes: the
    // rest comes if it's still there in a moment ([_readsPast]).
    if (here.until != null && offset >= here.until!) {
      if (fresh || !_inOrder) {
        here.until = null;
      } else {
        _readsPast(reader, index, here);
      }
    }
    // A reader that just came (the film opening, a seek, the player reconnecting) will wait on
    // this part: until its first bytes are in, the lane fetches only it and the next. Not for a
    // reader reading on into a part still arriving: that would hold back the parts after it just
    // when little is here ahead of the player.
    if (fresh && !here.done && here.filled < min(here.length, offset + _firstBytes)) {
      _urgent = here;
      _urgentAt = offset;
      _waitedOn = here;
      narrowed++;
      if (_inOrder) _yieldTo(index);
    } else if (fresh && !here.done && here.started) {
      // Its first bytes are here already (a part fetched as the film opened, where it resumes):
      // its rest may still come over more connections, when that's quicker (_split).
      _waitedOn = here;
    }
    // The part a reader is waiting on starts now, even with every connection busy fetching
    // ahead: after a seek, or when the player looks at the end of the file for its index. It
    // goes to the fastest host, over the connection kept free for it.
    if (!here.started && !_closed) {
      final host = _pick(urgent: true);
      _start([(index, here)], host);
      // Every host is at what it takes, with parts read ahead: one of those makes way.
      final open = hosts.where((h) => !h.gone).toList();
      if (host == null && open.isNotEmpty) _cutAhead(_fastest(open), null);
    }
    // Its rest comes over the connections free for it, each a stretch of its own.
    if (identical(_waitedOn, here)) _split(index, here);
    _pump();
    _seen[reader] = _state;
    return here;
  }

  // The player went to part [index]: other readers are taken as gone (each says so itself when
  // its connection closes, but one waiting on a slow part would hold its place until then), and
  // parts being fetched away from the new place are let go, so their connections come free.
  void _moved(int index) {
    _readers.clear();
    for (final r in _reads.keys) {
      _reads[r] = 0;
    }
    for (final e in _parts.entries.toList()) {
      final k = e.key, p = e.value;
      if (p.kept || p.done || (k >= index && k <= index + _ahead)) continue;
      _parts.remove(k);
      p
        ..dropped = true
        ..fail(const HttpException('Let go'));
    }
  }

  void leave(Object reader) {
    _readers.remove(reader);
    _reads.remove(reader);
    _seen.remove(reader);
  }

  // Parts no reader is near any more (after a seek), and not kept for a switch, are let go.
  void _letGoFar() {
    final keep = max(_ahead * 2, _ahead + _far);
    for (final k in _parts.keys.where((k) => !_parts[k]!.kept && !_near(k, 1, keep)).toList()) {
      _parts.remove(k)!
        ..dropped = true
        ..fail(const HttpException('Let go'));
    }
    _cutStale();
  }

  // Fetches whose next part is no longer theirs (let go, or taken over by another connection)
  // stop at once. Otherwise each stops only when its next bytes come, which from a host gone
  // quiet is when its wait runs out, many seconds on, holding one of the host's connections.
  void _cutStale() {
    for (final pull in _pulls.toList()) {
      if (pull is _Span) {
        if (!_spanWanted(pull)) _stop(pull);
        continue;
      }
      final next = pull.parts.where((p) => !p.done).firstOrNull;
      if (next == null || (identical(next.owner, pull.token) && !next.dropped)) continue;
      _stop(pull);
    }
  }

  // Stops a fetch: its request is cut, and the parts it was still to bring after this one are
  // given back for another fetch to take.
  void _stop(_Pull pull) {
    if (pull.stopped) return;
    pull.stopped = true;
    if (!pull.halted.isCompleted) pull.halted.complete();
    for (final p in pull.parts) {
      // A stretch let go is no one's: the fetch before it brings it, or another split.
      if (pull is _Span) p.spans.remove(pull);
      if (p.done || !identical(p.owner, pull.token)) continue;
      p
        ..started = false
        ..owner = null;
    }
    pull.request?.abort(const HttpException('Let go'));
  }

  // Whether a stretch is still worth bringing: its part is still the one kept for that place,
  // and the stretch still its.
  bool _spanWanted(_Span s) {
    final p = s.part;
    return !_closed &&
        !s.stopped &&
        !p.dropped &&
        !p.done &&
        p.spans.contains(s) &&
        identical(_parts[p.from ~/ FastLane.part], p);
  }

  // Parts fetched ahead of anyone reading them, for a switch to this copy. Only the latest
  // switch's are kept: an earlier try's are let go first.
  List<_Part> pin(Set<int> indices) {
    if (_closed) throw const HttpException('Stopped');
    for (final e in _parts.entries) {
      if (!indices.contains(e.key)) e.value.pinned = false;
    }
    _pinsEnd = null;
    _letGoFar();
    final pinned = [
      for (final k in indices) _parts.putIfAbsent(k, () => _newPart(k))..pinned = true,
    ];
    _pump();
    return pinned;
  }

  // A switch given up: its parts (all of them, if none are named) are let go, unless a reader
  // is near them.
  void unpin([Iterable<_Part>? which]) {
    for (final p in which ?? _parts.values) {
      p
        ..pinned = false
        ..early = false;
    }
    _pinsEnd = null;
    if (!_closed) _letGoFar();
  }

  // The fastest of [these]: by how fast one connection brings a part, then by the most room.
  // A host not measured yet counts as fast as the measured ones, so it gets a turn.
  _Host _fastest(Iterable<_Host> these) {
    final known = these.map((h) => h.speed).whereType<double>();
    final usual = known.isEmpty ? 0.0 : known.reduce(max);
    double speedOf(_Host h) => h.speed ?? usual;
    return these.reduce((a, b) {
      final sa = speedOf(a), sb = speedOf(b);
      if ((sa - sb).abs() > max(sa, sb) * 0.2) return sa > sb ? a : b;
      return a.running / a.allowed <= b.running / b.allowed ? a : b;
    });
  }

  // The host for a part a reader waits on: the fastest still answering, past its load unless it
  // said too many lately or its limit is known (_Host.takesMore).
  _Host? _pick({bool urgent = false}) {
    final open = hosts.where((h) => urgent ? h.takesMore : h.free).toList();
    if (open.isEmpty) return null;
    return _fastest(open);
  }

  // How many parts ahead of the player a host must start, to bring its part before the faster
  // hosts would reach it: a slow mirror gets only parts far ahead, the near ones go to the fast.
  // Zero for a host as fast as the fastest. A mirror not measured yet starts a few parts out.
  int _reach(_Host h) {
    final open = hosts.where((x) => !x.gone).toList();
    final best = open.map((x) => x.speed).whereType<double>().fold(0.0, max);
    final speed = h.speed;
    if (speed == null) return identical(h, hosts.first) || best == 0 ? 0 : 4;
    if (best == 0 || speed >= best * 0.5) return 0;
    // Nothing from it lately (its connection still waits for the host's first byte): no part is
    // near enough for it until it brings some.
    if (speed <= 0) return 1 << 20;
    // What the faster hosts bring in all, in parts a second, against this one's part time.
    final faster = open
        .where((x) => (x.speed ?? 0) >= best * 0.5)
        .fold(0.0, (n, x) => n + x.speed! * x.allowed);
    return (faster / speed).ceil() + 1;
  }

  void _pump() {
    if (_closed) return;
    if (_showing) {
      for (final h in hosts) {
        h.ramp = false;
      }
    }
    final inOrder = _inOrder;
    if (_ordered && !inOrder) _endOrder();

    // Parts kept on this device need no host: all those wanted in memory start at once.
    for (final k in _parts.keys.toList()) {
      final piece = _parts[k]!;
      if (!piece.started && disk.has(k) && (piece.kept || _near(k, 0, _ahead))) {
        _start([(k, piece)], null);
      }
    }
    // A connection come free goes first to the part a reader waits on, while a stretch of it
    // is still long enough to share.
    final waited = _waitedOn;
    if (waited != null) _split(waited.from ~/ FastLane.part, waited);
    // Loading ahead into the store: the next part past those in memory that isn't there yet.
    final at = _at;
    if (_far > 0 && at != null && !_narrow && !disk.behind) {
      var made = 0;
      final end = min(min(at + _ahead + _far, _last), (_storeFull ?? 1 << 40) - 1);
      for (var k = at + 1; k <= end && made < _allowed; k++) {
        if (_parts.containsKey(k) || disk.has(k)) continue;
        _parts[k] = _newPart(k);
        made++;
      }
    }
    // Hosts that have room but nothing near enough for them this time.
    final passed = <_Host>{};
    while (!_closed) {
      final open = hosts.where((h) => h.free && !passed.contains(h)).toList();
      if (open.isEmpty) return;
      final unproven = _unproven;
      var waiting = _parts.keys
          .where(
            (k) => !_parts[k]!.started && !_parts[k]!.paused && _wanted(k) && (!unproven || k == 0),
          )
          .toList();
      // In order, only the next part in the order and those a reader is at.
      final nextInOrder = inOrder ? _nextInOrder : null;
      if (inOrder) {
        final readers = _readers.values.toSet();
        waiting = [
          for (final k in waiting)
            if (k == nextInOrder || readers.contains(k)) k,
        ];
      }
      if (waiting.isEmpty) return;
      final host = _fastest(open);
      // The next in order goes once what's under way on the host is about to end.
      if (inOrder && waiting.length == 1 && waiting.first == nextInOrder) {
        final wait = _clearIn(host);
        if (wait > Duration.zero) {
          _orderLater(wait);
          passed.add(host);
          continue;
        }
      }
      // A mirror not measured yet takes one part at a time until it is.
      if (host.speed == null && !identical(host, hosts.first) && host.running > 0) {
        passed.add(host);
        continue;
      }
      // A part a reader is at goes first, then those kept for the film's start (where it resumes
      // before the rest: the first picture is made of it), then the part the nearest reader
      // needs soonest; a slow host takes the first one far enough out for it.
      final reach = _reach(host);
      final fits = reach == 0 ? waiting : waiting.where((k) => _soon(k) >= reach).toList();
      if (fits.isEmpty) {
        passed.add(host);
        continue;
      }
      final resume = _resumeAt;
      final at = _readers.values.toSet();
      int rank(int k) {
        final p = _parts[k]!;
        final tier = at.contains(k)
            ? 0
            : resume != null && (k == resume || k == resume + 1) && p.kept
            ? 1
            : p.kept
            ? 2
            : 3;
        return (tier << 20) + min<int>(_soon(k), (1 << 20) - 1);
      }

      final k = fits.reduce((a, b) => rank(a) <= rank(b) ? a : b);
      final run = [(k, _parts[k]!)];
      // A fast host gets the part after it in the same request, when there are more parts
      // waiting than connections free for them (otherwise each part has a connection of its own),
      // and only once the part is as far ahead of the player as there are connections: the parts
      // the player needs first, as after a seek, each come over their own, rather than one
      // waiting behind another on a single connection. Counted by the connections allowed, not
      // those free this moment: after a seek the old place's fetches are still stopping.
      final next = _parts[k + 1];
      final room = hosts.where((h) => h.free).fold(0, (n, h) => n + h.allowed - h.running);
      if (host.wide &&
          !inOrder &&
          _soon(k) >= _allowed &&
          fits.length > room &&
          next != null &&
          !next.started &&
          next.skip == 0 &&
          next.until == null &&
          !disk.has(k + 1) &&
          _wanted(k + 1) &&
          _parts[k]!.skip == 0 &&
          !_parts[k]!.split) {
        run.add((k + 1, next));
        final rate = host.speed ?? 0;
        final maxParts = !FastLane.full || FastLane.small || host.debrid
            ? 2
            : rate >= 12 * 1024 * 1024 ? 4 : rate >= 6 * 1024 * 1024 ? 3 : 2;
        for (var offset = 2; offset < maxParts && fits.length > room + offset; offset++) {
          final index = k + offset;
          final p = _parts[index];
          if (p == null || p.started || p.skip != 0 || p.until != null ||
              p.split || disk.has(index) || !_wanted(index)) break;
          run.add((index, p));
        }
      }
      _start(run, host);
    }
  }

  void _start(List<(int, _Part)> run, _Host? host, {_Answer? first, Stopwatch? asked}) {
    final (k, piece) = run.first;
    if (first == null && disk.has(k)) {
      // No fetch fills it, so none can be taken over or stopped for it.
      piece
        ..started = true
        ..owner = null
        ..by = null;
      unawaited(_fromDisk(k, piece));
      return;
    }
    if (host == null) {
      if (first != null) FastLane._discard(first.response);
      // Every host has refused the film: a reader waiting on these hears so at once.
      final said = refused;
      if (said != null) {
        for (final (k, p) in run) {
          if (p.done) continue;
          if (identical(_parts[k], p)) _parts.remove(k);
          p
            ..dropped = true
            ..fail(HttpException('Host answered $said'));
        }
      }
      return;
    }
    final token = Object();
    for (final (_, p) in run) {
      p
        ..started = true
        ..owner = token
        ..moved = DateTime.now();
    }
    unawaited(
      _fetch(run, host, token, first: first, asked: asked)
          .catchError((Object e) {
            for (final (k, p) in run) {
              if (p.done || !identical(p.owner, token)) continue;
              // Asked for again from scratch next time.
              if (identical(_parts[k], p)) {
                _parts.remove(k);
                _lost++;
              }
              p.fail(e);
            }
          })
          .whenComplete(_pump),
    );
  }

  // A fetch has started: the ticks start, unless they're running. Each host's count of bytes
  // starts from here, as the last ticks with nothing fetching left it.
  void _wake() {
    if (_ticker != null || _closed) return;
    _ticks = _idle = 0;
    for (final h in hosts) {
      h.counted = h.bytes;
    }
    _ticker = Timer.periodic(_step, (_) => _tick());
  }

  // Twice a second while anything is being fetched: a part the player waits on that has gone
  // quiet, and connections bringing far less than the others, are taken over by a fresh
  // connection (on another host, when there is one). Tune each tick at full speed,
  // otherwise once a second. With nothing being fetched there is no host to tune
  // (a host is tuned only while all its connections are busy), so after 3 s of that the ticks
  // stop until a fetch starts again: a film paused with all it holds here wakes nothing.
  void _tick() {
    if (_closed) return;
    if (_pulls.isEmpty) {
      // A moment between fetches ticks on as before, so the tuning keeps its rhythm.
      if (++_idle >= _idleTicks) {
        _ticker?.cancel();
        _ticker = null;
        return;
      }
    } else {
      _idle = 0;
    }
    for (final p in _pulls) {
      p.tick(_step);
    }
    // Each host's speed a connection, from its connections as they run, so a slow mirror is
    // known as one within seconds, not only once it has brought a whole part.
    for (final h in hosts) {
      final rates = [
        for (final p in _pulls)
          if (identical(p.host, h) && p.rate != null) p.rate!,
      ];
      if (rates.isEmpty) continue;
      final now = rates.reduce((a, b) => a + b) / rates.length;
      h.speed = h.speed == null ? now : h.speed! * 0.7 + now * 0.3;
    }
    final now = DateTime.now();
    // The part each reader waits on. Not while its request still waits for the host's first
    // byte: a slow host can take 12 s to find a place far into a film, and asking again would
    // only start that wait over. The request's own limit covers a host that never answers.
    for (final k in _readers.values.toSet()) {
      final p = _parts[k];
      if (p == null || !p.started || p.done || p.dropped || p.owner == null) continue;
      if (p.rescues >= 3 || now.difference(p.moved) < _quiet || disk.has(k)) continue;
      if (p.by?.waiting ?? false) continue;
      _rescue(k, p);
    }
    // A stretch further into it gone quiet is let go: the fetch before it, or another split,
    // brings it instead. Not while it waits for its first byte, as above.
    for (final s in _pulls.whereType<_Span>().toList()) {
      if (!identical(s.part.owner, s.token) && now.difference(s.moved) >= _quiet && !s.waiting) {
        _stop(s);
      }
    }
    // Connections far below the others, on parts the player will soon need.
    final timed = _pulls.where((f) => f.rate != null && !f.stopped).toList();
    if (timed.length >= 3) {
      final rates = timed.map((f) => f.rate!).toList()..sort();
      final middle = rates[rates.length ~/ 2];
      for (final f in timed.where((f) => f.rate! < middle / 4)) {
        final entry = _parts.entries
            .where((e) => identical(e.value.owner, f.token) && !e.value.done && !e.value.dropped)
            .firstOrNull;
        if (entry == null || entry.value.rescues >= 3) continue;
        if (!_near(entry.key, 0, 3)) continue;
        _rescue(entry.key, entry.value);
      }
    }
    // A part the player will soon need, coming from a host so much slower than another that
    // asking the other would bring it in well under half the time.
    for (final f in timed) {
      final entry = _parts.entries
          .where((e) => identical(e.value.owner, f.token) && !e.value.done && !e.value.dropped)
          .firstOrNull;
      if (entry == null || entry.value.rescues >= 3 || _soon(entry.key) > 2) continue;
      final others = hosts.where((h) => !h.gone && !identical(h, f.host) && h.speed != null);
      if (others.isEmpty) continue;
      final best = _fastest(others);
      final left = entry.value.length - entry.value.filled;
      if (left / f.rate! > (left / best.speed! + 0.5) * 1.8) _rescue(entry.key, entry.value);
    }
    // A host told to wait (Retry-After) that may be asked again: the parts left for it go now.
    if (hosts.map((h) => h.rested()).toList().contains(true)) _pump();
    // Opened in order, and the player shows by now (or would): on as any film.
    if (_ordered && !_orderOver && !_inOrder) _pump();
    final interval = FastLane.full ? 1 : 2;
    if (++_ticks % interval == 0) {
      final more = hosts.map((h) => h.tune(_step * interval)).toList().contains(true);
      for (final h in hosts) {
        h.remember();
      }
      if (more) _pump();
    }
  }

  // Part [k] is asked for again from the byte it reached, on a fresh connection to the fastest
  // other host (or the same host, when it's the only one); the connection that went quiet stops.
  void _rescue(int k, _Part p) {
    final pull = p.by;
    final was = pull?.host;
    final others = hosts.where((h) => !h.gone && !identical(h, was)).toList();
    final host = others.isNotEmpty ? _fastest(others) : (was ?? hosts.first);
    // Not on a host resting (told to wait) or refused: asking now would only hear the same. Nor
    // past a debrid account's most; the request cut below is still counted until it stops.
    final freed = pull != null && pull.host.account != null && pull.host.account == host.account;
    if (host.gone || !host.roomFor(freed: freed ? 1 : 0)) return;
    // A host that went quiet on a part counts against it, so a mirror carries on meanwhile.
    if (was != null && others.isNotEmpty && ++was.failures >= 3) {
      was.rest();
      _afterRest(was);
    }
    p.rescues++;
    // The old request is cut now rather than left holding a connection until its wait runs
    // out, and the part after this one, when it asked for two, goes to another fetch. First, so
    // a stretch of the part that went quiet isn't still counted as on its way.
    if (pull != null) _stop(pull);
    _start([(k, p)], host);
    _pump();
  }

  // [pull]'s request was answered with what it asked for: its wait for a first byte is over,
  // and [host] took that many at once.
  void _answered(_Host host, _Pull pull) {
    pull.heard();
    final good = _pulls.where((p) => identical(p.host, host) && !p.stopped && p.answered != null);
    host.tookAtOnce(good.length);
    // One more may go now (see _Host.cap).
    if (host.limit == null && host.took >= host.running) Timer.run(_pump);
  }

  // Host [host] said too many at once ([status], 429 or 503) to [pull]. It's one refusal, weighed
  // against the connections to it (or its debrid account) still working besides: with some, it
  // takes that many and nothing rests (_Host.refused); with none, it rests, briefly while the
  // film opens. The parts [pull] was bringing go back for the next connection free. One a reader
  // waits on gets the next one: a fetch reading ahead on that host is cut to make it.
  void _refusal(_Host host, int status, LaneResponse response, _Pull pull) {
    final working = host.debrid
        ? max(0, host.busy - 1)
        : _pulls.where((p) => !identical(p, pull) && !p.stopped && identical(p.host, host)).length;
    final said = _retryAfter(response.header(HttpHeaders.retryAfterHeader));
    final opening = !_showing;
    final rests = host.refused(wait: said, working: working, cap: opening ? _openingRest : null);
    if (opening) {
      final after = said == null ? '' : ' (it said ${said.inSeconds} s)';
      FastLane.say(
        rests
            ? '${host.uri.host} answered $status with nothing else working: '
                  'rests ${host.resting.inMilliseconds} ms$after'
            : '${host.uri.host} answered $status with $working working: '
                  '${host.allowed} at once from now on$after',
      );
    }
    if (rests) return _afterRest(host);
    if (pull is _Span) return;
    final waited = pull.parts.any(
      (p) =>
          !p.done &&
          (identical(p, _urgent) ||
              identical(p, _waitedOn) ||
              _readers.values.contains(p.from ~/ FastLane.part)),
    );
    if (waited) _cutAhead(host, pull);
  }

  // A fetch on [host] reading ahead (no reader at its part, nor kept for a switch) is stopped,
  // so a part a reader waits on gets its connection: one only reading ahead first, then one kept
  // for the film's start, then the rest of the film's first part when it resumes elsewhere, and
  // last where it resumes (what the first picture is made of); the one furthest ahead first
  // among alike. Its part keeps what came and is asked for again later from there.
  void _cutAhead(_Host host, _Pull? besides) {
    _Pull? furthest;
    var far = -1;
    for (final p in _pulls) {
      if (identical(p, besides) || p is _Span || p.stopped || !identical(p.host, host)) continue;
      final next = p.parts.where((x) => !x.done && identical(x.owner, p.token)).firstOrNull;
      if (next == null || next.pinned || identical(next, _urgent)) continue;
      final k = next.from ~/ FastLane.part;
      if (_readers.values.contains(k)) continue;
      final rank = !next.kept
          ? 3
          : k == _resumeAt
          ? 0
          : k == 0
          ? (_resumeAt != null ? 1 : 0)
          : 2;
      final soon = (rank << 30) + min<int>(_soon(k), (1 << 30) - 1);
      if (soon > far) {
        far = soon;
        furthest = p;
      }
    }
    if (furthest != null) _stop(furthest);
  }

  // A stretch of a part on [host] went wrong (an answer that wasn't the stretch, or a connection
  // that kept dropping) besides [span]. With its other connections working, only its stretches
  // stop for a while; with none, it rests a moment.
  void _faltered(_Host host, _Span span) {
    final working = _pulls.any(
      (p) => !identical(p, span) && !p.stopped && identical(p.host, host) && p.answered != null,
    );
    if (working) return host.unsplit();
    host.pause();
    _afterRest(host);
  }

  // Host [host] was told to rest (it refused, or failed again and again): once the rest ends,
  // the parts left for it are asked for again. The ticks do that too, but they stop while
  // nothing is being fetched, as when every host rests at once, and a reader waiting on a part
  // no host could take meanwhile would wait on until the player gave up.
  void _afterRest(_Host host) {
    final left = host.resting;
    if (_closed || left <= Duration.zero) return;
    _restEnds.remove(host)?.cancel();
    _restEnds[host] = Timer(left + const Duration(milliseconds: 20), () {
      _restEnds.remove(host);
      if (_closed) return;
      // Told to rest longer meanwhile: woken when that ends.
      if (host.resting > Duration.zero) return _afterRest(host);
      host.rested();
      _wake();
      _pump();
    });
  }

  // Host [host] gave its final word on the film from its own address (see _finalAnswer): it's
  // asked nothing more for it. Once every host has, the film is let go of here and now: parts
  // not here fail at once, so the player hears the host's answer (FastLane._serve) and asks for
  // a fresh link, rather than each part being asked again and again.
  void _refusedBy(_Host host, int status) {
    host.refusedWith ??= status;
    final said = refused;
    if (said == null) return;
    for (final e in _parts.entries.toList()) {
      final p = e.value;
      if (p.done || disk.has(e.key)) continue;
      _parts.remove(e.key);
      p
        ..dropped = true
        ..fail(HttpException('Host answered $said'));
    }
    _cutStale();
  }

  // The fetch [token] brought part [p] up to a stretch another connection is bringing: that one
  // goes on with the part from here, and is the one taken over if it goes quiet.
  void _handOver(_Part p, Object token) {
    if (!identical(p.owner, token) || p.done) return;
    final s = p.front;
    if (s == null) return;
    p
      ..owner = s.token
      ..by = s
      ..moved = DateTime.now();
  }

  // How many more connections host [h] may open for stretches of a part a reader waits on: up
  // to its allowed and the one kept free for that part, and never past a debrid host's most.
  // None on a host that holds the total rather than each connection, as there more connections
  // only add waits for a first byte.
  // Fetches already cut (as after a seek) count as gone, as their connections are closing,
  // except on a debrid host, which may still count them.
  // Nor on a host that said too many lately or whose stretches went wrong lately, past what it
  // was seen to take, or before it has answered anything (see [_unproven]).
  int _room(_Host h) {
    if (h.gone || h.capsEach == false || !h.splits || !h.heard) return 0;
    if (h.debrid) return max(0, min(h.ceiling, h.limit ?? h.ceiling) - h.busy);
    final going = _pulls.where((p) => p.stopped && identical(p.host, h)).length;
    return max(0, h.cap(waited: true, ahead: true) - (h.running - going));
  }

  // Part [k], which a reader waits on, comes over the connections free for it, as a download
  // manager splits a file: the fetch bringing it keeps the nearest stretch, and the rest is cut
  // into stretches of their own (no shorter than [_leastSpan]), each on its own connection,
  // nearest first. Called again whenever a connection comes free, it splits whatever has the
  // most still to come. Only for a part a reader waits on now: parts read ahead come whole, as
  // they will be here before the player reaches them.
  void _split(int k, _Part p) {
    if (_closed ||
        p.done ||
        p.dropped ||
        !identical(_parts[k], p) ||
        !_readers.values.contains(k) ||
        disk.has(k)) {
      if (identical(_waitedOn, p)) _waitedOn = null;
      return;
    }
    // Only once the part is under way: its first stretch is the fetch bringing it.
    if (!p.started || p.owner == null) return;
    // The connections free for it, the fastest hosts' first. Not a mirror far slower than the
    // fastest, which would bring its stretch after the others.
    List<_Host> free() {
      final ranked = hosts.where((h) => _room(h) > 0 && _reach(h) == 0).toList()
        ..sort((a, b) => (b.speed ?? 0).compareTo(a.speed ?? 0));
      return [for (final h in ranked) ...List.filled(_room(h), h)];
    }

    // The part after it, which the player reads next, starts first on a connection of its own,
    // as the lane narrows to these two: the reader reaches it as soon as this one is here.
    var open = free();
    final next = _parts[k + 1];
    // Not the film's first part's when it resumes elsewhere: the player goes there next.
    final jumps = k == 0 && _resumeAt != null;
    if (_narrow &&
        !jumps &&
        !_inOrder &&
        next != null &&
        !next.started &&
        open.isNotEmpty &&
        _wanted(k + 1)) {
      _start([(k + 1, next)], open.first);
      open = free();
    }
    if (open.isEmpty) return;
    // Whatever has the most still to come: the fetch at the front of the part (up to the first
    // stretch after it), or a stretch.
    final front = p.by;
    final candidates = <(_Pull, int, int)>[
      if (front != null && front is! _Span && identical(p.owner, front.token) && !front.stopped)
        (front, p.filled, p.stop(p.filled)),
      for (final s in p.spans)
        if (!s.stopped) (s, s.at, s.to),
    ];
    if (candidates.isEmpty) return;
    final (pull, at, end) = candidates.reduce((a, b) => a.$3 - a.$2 >= b.$3 - b.$2 ? a : b);
    // What it will bring while a new connection waits for its first byte is left to it, as a
    // stretch it would bring sooner than the new one could: for one still waiting itself, only
    // what's left of its own wait.
    final host = open.first;
    final wait = host.wait ?? Duration.zero;
    // Its bytes are coming already: a new connection would start its own wait for a first byte
    // only now, which on a host slow to send one (a proxy, a far server) is longer than the open
    // stream takes to bring the rest. Split only when it would be slower than that wait, and not
    // until its pace shows.
    if (pull.answered != null) {
      final pace = pull.pace;
      if (pace == null || pace <= 0) return;
      if ((end - at) / pace <= wait.inMicroseconds / 1e6) return;
    }
    final asked = pull.asked;
    final waited = asked == null ? Duration.zero : DateTime.now().difference(asked);
    final ahead = waited < wait ? waited : wait;
    final pace = pull.pace ?? pull.host.speed ?? 0;
    final lead = (pace * ahead.inMicroseconds / 1e6).round();
    final left = end - at - lead;
    final pieces = min(open.length + 1, left ~/ _leastSpan);
    if (pieces < 2) return;
    // Equal stretches, ending on a 16 KB mark so requests line up; the first stays with the
    // fetch already bringing it.
    final size = (left ~/ pieces) & ~(16 * 1024 - 1);
    if (size < _leastSpan) return;
    final first = end - size * (pieces - 1);
    if (pull is _Span) pull.to = first;
    p.split = true;
    for (var i = 0; i < pieces - 1; i++) {
      final from = first + i * size;
      final span = _Span(open[i], p, from, i == pieces - 2 ? end : from + size);
      p.spans
        ..add(span)
        ..sort((a, b) => a.from.compareTo(b.from));
      unawaited(_fetchSpan(k, span).whenComplete(_pump));
    }
  }

  // Brings stretch [span] of part [k] over a connection of its own, and tries once more if its
  // connection drops. One that fails, or is let go, leaves its stretch to the fetch before it
  // or another split. When it brought the bytes the player reads next and the part goes on past
  // its end, the part is fetched on from there.
  Future<void> _fetchSpan(int k, _Span span) async {
    final p = span.part;
    final host = span.host;
    host.running++;
    _pulls.add(span);
    _wake();
    var tries = 0;
    try {
      while (_spanWanted(span) && span.at < span.to && tries < 2) {
        final before = span.at;
        final from = p.from + span.at, to = p.from + span.to - 1;
        final clock = Stopwatch()..start();
        LaneRequest? request;
        // Where it's asked: the host's own address answering 401, 403, 404 or 410 is final.
        final asked = host.at;
        try {
          request = await _laneGet(host.http, asked);
          _asking.add(request);
          span.request = request;
          if (!_spanWanted(span)) {
            request.abort();
            break;
          }
          span.sent();
          FastLane._send(request, host.headers, 'bytes=$from-$to');
          final response = await _laneAnswer(request, const Duration(seconds: 15));
          host
            ..follow(response)
            ..answered(clock.elapsed, moved: response.movedTo != null);
          final status = response.statusCode;
          final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
          if (status != 206 || !range.startsWith('bytes $from-')) {
            final refusal = status == 403 ? await refusalOf(response) : null;
            if (status != 403) FastLane._discard(response);
            if (refusal == Refusal.usedUp ||
                (asked == host.uri && _finalAnswer(status) && refusal == null)) {
              _refusedBy(host, status);
              break;
            }
            if (refusal == Refusal.tooMany) {
              // Too many connections from this address: as a 429, below.
              _refusal(host, status, response, span);
              break;
            }
            if (host.at != host.uri && status >= 400 && status < 500 && status != 429) {
              // A signed link that expired: the host's own address sends a fresh one, asked at
              // once. Not a 429: that's too many at once, below, and the link still good.
              host.at = host.uri;
              tries++;
              continue;
            }
            // Too many at once for this host (not a 403: that's a link that expired or a file
            // refused): fewer from now on (_refusal). Any other answer that isn't the stretch (a
            // host in trouble, one that sent the whole film) stops stretches from it for a
            // while, or rests it a moment when nothing else of it works. Either way the stretch
            // is left to the fetch before it: split again at once, it would hear the same, many
            // times a second.
            if (status == 429 || status == 503) {
              _refusal(host, status, response, span);
            } else {
              _faltered(host, span);
            }
            break;
          }
          _answered(host, span);
          var cut = false;
          await for (final chunk in response.timeout(const Duration(seconds: 20))) {
            if (!_spanWanted(span)) {
              cut = true;
              break;
            }
            host.bytes += chunk.length;
            span
              ..bytes += chunk.length
              ..heard()
              ..moved = DateTime.now();
            FastLane.shared._count(chunk.length, speed: _forSpeed);
            // A later split may have moved its end nearer.
            final n = min(chunk.length, span.to - span.at);
            final was = p.done;
            if (n > 0) {
              p.put(
                span.at,
                chunk is Uint8List ? Uint8List.sublistView(chunk, 0, n) : chunk.sublist(0, n),
              );
            }
            span.at += n;
            if (p.done && !was) _arrived(k, p);
            if (identical(p, _urgent) && !_narrow) _pump();
            if (span.at >= span.to) {
              cut = p.from + span.at <= to;
              if (cut) break;
            }
          }
          if (cut) request.abort(const HttpException('Let go'));
          host.sample(span.at - before, clock.elapsed);
        } on TimeoutException {
          // The host went quiet: the request is stopped, so it doesn't hold its connection, and
          // tried once more below.
          request?.abort(const HttpException('No answer'));
        } on Object {
          // Tried once more below, from where it reached.
        } finally {
          if (request != null) _asking.remove(request);
          span.request = null;
        }
        tries = span.at > before ? 0 : tries + 1;
      }
      // Given up on after failing twice with nothing coming (a host that drops every
      // connection): left a moment, rather than split off again at once.
      if (tries >= 2 && _spanWanted(span)) _faltered(host, span);
    } finally {
      span.stopped = true;
      host.running--;
      _pulls.remove(span);
      p.spans.remove(span);
      // It was bringing the bytes the player reads next: the part goes on from where it is.
      if (identical(p.owner, span.token) && !p.done && !p.dropped) {
        final next = p.front;
        if (next != null) {
          p
            ..owner = next.token
            ..by = next
            ..moved = DateTime.now();
        } else {
          p
            ..started = false
            ..owner = null
            ..by = null;
          // On the same host while it takes another; otherwise the next connection free.
          if (!_closed && identical(_parts[k], p)) {
            _start([(k, p)], host.takesMore ? host : _pick(urgent: true));
          }
        }
      }
    }
  }

  // A whole part is kept on this device for a read again. One fetched for the store, past those
  // held in memory, leaves memory once it's there.
  void _arrived(int k, _Part piece) {
    if (piece.skip != 0 || piece.dropped) return;
    unawaited(
      disk.keep(k, piece.data, at: _at).then((kept) {
        // A store that had fallen behind may have caught up: loading ahead goes on.
        if (!_closed && _far > 0 && !disk.behind) Timer.run(_pump);
        if (_closed || !identical(_parts[k], piece) || piece.kept || _near(k, 1, _ahead)) return;
        // No room left in the store for it: loading ahead stops here until the player reads on.
        if (!kept) _storeFull = min(_storeFull ?? k, k);
        _parts.remove(k);
      }),
    );
  }

  // A part read from this device's copy; if that's gone meanwhile, from a host after all.
  Future<void> _fromDisk(int k, _Part piece) async {
    final bytes = await disk.take(k, piece.length);
    if (_closed || piece.dropped) return;
    if (bytes == null) {
      piece.started = false;
      _pump();
      return;
    }
    piece.whole(bytes);
  }

  int _soon(int k) {
    if (_readers.isEmpty) return _lastAt == null || k < _lastAt! ? k : k - _lastAt!;
    return _readers.values.where((at) => k >= at).map((at) => k - at).fold(1 << 30, min);
  }

  // Fetches a run of parts (one, or two from a fast host) in one request, and after a dropped
  // connection carries on from the byte it reached, from another host if this one keeps
  // failing. A part let go, or taken over by another connection, stops the run there; those
  // after it are left for another fetch. [first] is an answer already under way for the run.
  Future<void> _fetch(
    List<(int, _Part)> run,
    _Host origin,
    Object token, {
    _Answer? first,
    Stopwatch? asked,
  }) async {
    var host = origin;
    host.running++;
    final pull = _Pull(host, token, [for (final (_, p) in run) p]);
    _pulls.add(pull);
    _wake();
    bool mine(_Part p) => identical(p.owner, token) && !p.dropped;
    for (final (_, p) in run) {
      p.by = pull;
    }
    Object? last;
    var tries = 0;
    var answer = first;
    // A redirected address that stopped working is left for the host's own once a run.
    var backHome = false;
    var unproven = false;
    try {
      while (true) {
        if (_closed) throw const HttpException('Stopped');
        // The parts still to come, in order, up to the first one let go or taken over.
        final open = <(int, _Part)>[];
        for (final (k, p) in run) {
          if (!mine(p)) break;
          // Its stretch for the film's opening is here: the rest waits (_Part.until).
          if (p.paused) break;
          if (!p.done) open.add((k, p));
        }
        if (open.isEmpty) {
          if (answer != null) FastLane._discard(answer.response);
          break;
        }
        // Another host to carry on from: one still answering, and on a debrid account only
        // with room there (this fetch's own connection counted as moving with it).
        bool fits(_Host h) =>
            h.roomFor(freed: h.account != null && h.account == host.account ? 1 : 0);
        void moveTo(_Host other) {
          host.running--;
          host = other;
          host.running++;
          pull.host = host;
          tries = 0;
          backHome = false;
        }

        // The host refused the film for good (this fetch heard it, or another did): on to
        // another host that has it, or the parts fail now rather than being asked again.
        if (host.refusedWith != null) {
          final other = hosts.where((h) => !h.gone && fits(h)).toList();
          if (other.isEmpty) throw last ?? HttpException('Host answered ${host.refusedWith}');
          moveTo(_fastest(other));
        }
        if (tries >= 2) {
          final other = hosts.where((h) => !h.gone && h != host && fits(h)).toList();
          if (++host.failures >= 3 && other.isNotEmpty) {
            host.rest();
            _afterRest(host);
          }
          if (other.isNotEmpty) {
            moveTo(_fastest(other));
          } else if (tries >= 4) {
            throw last ?? const HttpException('Stopped');
          }
        }
        if (tries > 0) {
          // A host that said how long to wait (Retry-After) is waited for that long.
          final again = Duration(milliseconds: 400 * tries);
          final hold = host.resting;
          // Woken early when the film is let go or the fetch stopped, so a wait of up to a
          // minute doesn't hold the host's (and its debrid account's) place meanwhile.
          await Future.any([
            Future<void>.delayed(hold > again ? hold : again),
            _closing.future,
            pull.halted.future,
          ]);
          // Stopped meanwhile: its parts went to another fetch.
          if (pull.stopped) continue;
        }
        final head = open.first.$2;
        // The part's next bytes are coming over a connection of their own (a stretch split off
        // while the player waits on it): that one goes on with the part from here.
        if (head.stop(head.filled) <= head.filled) {
          if (answer != null) FastLane._discard(answer.response);
          answer = null;
          _handOver(head, token);
          if (mine(head)) break;
          continue;
        }
        var before = open.fold(0, (n, e) => n + e.$2.filled);
        final from = head.from + head.filled;
        var to = open.last.$2.from + open.last.$2.length - 1;
        final whole = head.filled == 0;
        final clock = answer != null && asked != null ? asked : (Stopwatch()..start());
        var mark = clock.elapsed, marked = 0;
        LaneRequest? request;
        // Where it's asked: the host's own address answering 401, 403, 404 or 410 is final. The
        // first answer, from opening the film, was to the host's own.
        final requested = answer != null ? host.uri : host.at;
        try {
          final LaneResponse response;
          if (answer != null) {
            response = answer.response;
            request = answer.request;
            _asking.add(request);
            pull
              ..request = request
              ..asked = DateTime.now().subtract(clock.elapsed);
            answer = null;
          } else {
            request = await _laneGet(host.http, requested);
            _asking.add(request);
            pull.request = request;
            final reach = head.stop(head.filled);
            if (_closed || pull.stopped || reach <= head.filled) {
              request.abort();
              throw const HttpException('Stopped');
            }
            // Only up to a stretch of the part coming over another connection, and then not the
            // parts after it: they go to fetches of their own.
            if (reach < head.length) {
              to = head.from + reach - 1;
              for (final (_, p) in open.skip(1)) {
                p
                  ..started = false
                  ..owner = null;
              }
              open.removeRange(1, open.length);
              before = head.filled;
            }
            pull.sent();
            FastLane._send(request, host.headers, 'bytes=$from-$to');
            response = await _laneAnswer(request, const Duration(seconds: 15));
            unproven = _unproven;
            host
              ..follow(response)
              ..answered(clock.elapsed, moved: response.movedTo != null);
          }
          final status = response.statusCode;
          final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
          final good = status == 206 && range.startsWith('bytes $from-');
          // A refusal's start says why (refusalOf); any other answer that isn't the part is let go.
          final refusal = !good && status == 403 ? await refusalOf(response) : null;
          if (!good && status != 403) FastLane._discard(response);
          if (good) _answered(host, pull);
          // The first answer from a host nothing was known of: the parts held back for it go now.
          if (good && unproven && !_unproven) Timer.run(_pump);
          // Used up for now (a captcha, a limit): final from any address, a fresh one included.
          if (refusal == Refusal.usedUp ||
              (!good && requested == host.uri && _finalAnswer(status) && refusal == null)) {
            _refusedBy(host, status);
            throw HttpException('Host answered $status');
          }
          if (refusal == Refusal.tooMany) {
            // Too many connections from this address at once (pixeldrain): as a 429, below. The
            // link is still good, and the copy too.
            _refusal(host, status, response, pull);
            break;
          }
          if (!good &&
              host.at != host.uri &&
              !backHome &&
              status >= 400 &&
              status < 500 &&
              status != 429) {
            // The address the host sent the last part to has stopped working (a signed link
            // that expired): back to the host's own, which sends a fresh one. Not a 429: too
            // many at once, below, says nothing of the link.
            host.at = host.uri;
            backHome = true;
            continue;
          }
          if (status == 429 || status == 503) {
            // Too many at once for this host (not a 403: that's a link that expired or a file
            // refused, which fewer connections wouldn't change). The parts are given back below
            // for the next connection free (_refusal), not failed: a reader waiting on one goes
            // on waiting on it.
            _refusal(host, status, response, pull);
            break;
          }
          if (!good) throw HttpException('Host answered $status for bytes $from-$to');
          var at = 0;
          // Where in its part the answer's next byte goes.
          var pos = head.filled;
          var cut = false;
          await for (final chunk in response.timeout(const Duration(seconds: 20))) {
            // Read to its end when all is well, so the connection is free for the next part;
            // cut when the film or a part is let go or taken over, or the host sends more than
            // was asked. Cut for good: only stopping reading would leave the host sending into
            // the connection until it fills.
            if (_closed || at >= open.length || !mine(open[at].$2)) {
              cut = true;
              break;
            }
            var rest = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
            host.bytes += rest.length;
            pull
              ..bytes += rest.length
              ..heard();
            FastLane.shared._count(rest.length, speed: _forSpeed);
            // Where the answer stopped bringing a part whose rest is here or coming over other
            // connections, and the bytes after that point that weren't wanted.
            int? over;
            while (rest.isNotEmpty && at < open.length) {
              final (k, p) = open[at];
              if (!mine(p)) break;
              final end = p.stop(pos);
              final was = p.done;
              final n = min(rest.length, end - pos);
              if (n > 0) p.put(pos, Uint8List.sublistView(rest, 0, n));
              pos += n;
              marked += n;
              rest = Uint8List.sublistView(rest, n);
              if (p.done && !was) {
                if (whole && at == 0 && !p.split) host.timed(clock.elapsed);
                host.sample(marked, clock.elapsed - mark);
                mark = clock.elapsed;
                marked = 0;
                _arrived(k, p);
              }
              // The player's first bytes are in: the lane widens to the parts ahead.
              if (identical(p, _urgent) && !_narrow) _pump();
              if (pos < end) continue;
              if (pos < p.length) {
                // It reached a stretch another connection brings: that one goes on with the
                // part from here.
                _handOver(p, token);
                over = p.from + pos;
                break;
              }
              at++;
              pos = 0;
              // The next part of the run starts coming now, not when the request was made:
              // until its first bytes are in, it isn't one gone quiet.
              if (at < open.length) open[at].$2.moved = DateTime.now();
            }
            if (over != null && over <= to) {
              cut = true;
              break;
            }
          }
          if (cut) request.abort(const HttpException('Let go'));
          if (open.any((e) => !e.$2.done && mine(e.$2))) {
            last = HttpException('Bytes $from-$to came short');
          }
        } on Object catch (e) {
          last = e;
          // The host went quiet: the request is stopped, so it doesn't hold its connection.
          if (e is TimeoutException) request?.abort(const HttpException('No answer'));
        } finally {
          if (request != null) _asking.remove(request);
          pull.request = null;
        }
        // Tries count only while nothing arrives.
        if (open.fold(0, (n, e) => n + e.$2.filled) > before) {
          tries = 0;
          host.failures = 0;
        } else {
          tries++;
        }
      }
      // Parts after one let go weren't fetched: another fetch takes them, if they're still
      // wanted.
      for (final (_, p) in run) {
        if (!p.done && mine(p)) {
          p
            ..started = false
            ..owner = null;
        }
      }
    } finally {
      pull.stopped = true;
      host.running--;
      _pulls.remove(pull);
    }
  }

  @override
  void close() {
    _closed = true;
    if (!_closing.isCompleted) _closing.complete();
    for (final t in _restEnds.values) {
      t.cancel();
    }
    _restEnds.clear();
    _ticker?.cancel();
    _ticker = null;
    _orderTimer?.cancel();
    _orderTimer = null;
    _orderEnd?.cancel();
    for (final t in _past.values) {
      t.cancel();
    }
    _past.clear();
    // What was learned of its hosts is kept from now, as it was while the film was open.
    for (final h in hosts) {
      h.remember();
    }
    disk.close();
    for (final piece in _parts.values) {
      piece
        ..dropped = true
        ..fail(const HttpException('Stopped'));
    }
    _parts.clear();
    _readers.clear();
    _reads.clear();
    // The connections stay open for the next film; only what's under way is cut.
    for (final r in _asking.toList()) {
      r.abort(const HttpException('Stopped'));
    }
    _asking.clear();
  }
}

// A film's parts kept in one file on this device: so many slots of a part each, each holding one
// part. When all are taken, the part furthest behind the player goes first, then the one furthest
// ahead of it (or, with no player position, the one used longest ago). File work happens one
// step at a time, in order; anything that goes wrong leaves the part to come from a host instead.
class _DiskParts {
  _DiskParts._(this.slots);

  static _DiskParts open(int slots) {
    final parts = _DiskParts._(FastLane.storeShrunk ? slots ~/ 4 : slots);
    parts._file = () async {
      try {
        final dir = await FastLane.diskFolder();
        if (dir == null || parts.slots <= 0) return null;
        await dir.create(recursive: true);
        // No more than the room on the device allows; too little for a store is none.
        parts.slots = await parts._fit(dir, parts.slots, holding: false);
        parts._dir = dir;
        if (parts.slots < 8) {
          parts.slots = 0;
          return null;
        }
        // Files left by a run that ended without closing its films go, once each run.
        if (!_tidied) {
          _tidied = true;
          await for (final f in dir.list()) {
            if (f is File && f.path.endsWith('.parts')) {
              await f.delete().catchError((Object _) => f);
            }
          }
        }
        final file = File(
          '${dir.path}/${DateTime.now().microsecondsSinceEpoch}-${parts.hashCode}.parts',
        );
        parts._path = file.path;
        final opened = await file.open(mode: FileMode.write);
        parts.ready = !parts._closed;
        return opened;
      } on Object {
        return null;
      }
    }();
    return parts;
  }

  static bool _tidied = false;

  int slots;
  Directory? _dir;
  // Parts written since the room left was last looked at.
  int _sinceLooked = 0;

  // The most slots the room left on the device allows, up to [wanted]: half of what's free past
  // FastLane.spare, counting what this store holds already ([holding]; not as the file opens,
  // when the parts given slots meanwhile are on no disk yet, so counting them gave one too many).
  // As many as wanted when it can't be told.
  Future<int> _fit(Directory dir, int wanted, {bool holding = true}) async {
    final free = await FastLane.freeSpace(dir).catchError((Object _) => null);
    if (free == null) return wanted;
    final held = holding ? _partIn.length * FastLane.part : 0;
    final room = (free - FastLane.spare) ~/ 2 + held;
    return max(0, min(wanted, room ~/ FastLane.part));
  }

  // Every so many parts written, the room left is looked at again: a device filling up (another
  // app, a download) shrinks the store to what it holds, so the file grows no more.
  void _lookAgain() {
    final dir = _dir;
    if (dir == null || ++_sinceLooked < 32) return;
    _sinceLooked = 0;
    unawaited(
      _fit(dir, slots).then((fits) {
        if (!_closed && fits < slots) slots = max(_partIn.length, fits);
      }),
    );
  }

  late final Future<RandomAccessFile?> _file;
  String? _path;
  bool _closed = false;
  // The file is open, so parts can be kept.
  bool ready = false;
  Future<void> _last = Future.value();
  // Which part each slot holds, which slot each part is in, and when each slot was last used.
  final _slotOf = <int, int>{};
  final _partIn = <int, int>{};
  final _used = <int, int>{};
  var _clock = 0;

  bool has(int k) => !_closed && _slotOf.containsKey(k);
  int get count => _slotOf.length;
  // How many parts are kept from part [at] on, leaving out those named in [besides].
  int after(int at, Set<int> besides) =>
      _slotOf.keys.where((k) => k >= at && !besides.contains(k)).length;

  Future<T> _then<T>(Future<T> Function(RandomAccessFile file) work, T none) {
    final done = Completer<T>();
    _last = _last.then((_) async {
      final file = await _file;
      if (file == null || _closed) return done.complete(none);
      try {
        done.complete(await work(file));
      } on Object {
        done.complete(none);
      }
    });
    return done.future;
  }

  // Keeps part [k]; true once it's written. [at] is where the player reads, to choose which part
  // makes room: none does when every part kept is nearer the player than this one.
  Future<bool> keep(int k, Uint8List data, {int? at}) {
    if (_closed || slots <= 0) return Future.value(false);
    if (_slotOf.containsKey(k)) return Future.value(true);
    // Being written already.
    if (_partIn.values.contains(k)) return Future.value(false);
    // A free slot, or the one holding the part least worth keeping.
    int slot;
    if (_partIn.length < slots) {
      slot = _partIn.length;
      while (_partIn.containsKey(slot)) {
        slot = (slot + 1) % slots;
      }
    } else {
      final MapEntry<int, int> out;
      if (at == null) {
        out = _used.entries.reduce((a, b) => a.value <= b.value ? a : b);
      } else {
        // Furthest behind first, then furthest ahead.
        int worth(int part) => part < at ? -(1 << 40) + part : -part;
        out = _partIn.entries.reduce((a, b) => worth(a.value) <= worth(b.value) ? a : b);
        if (_partIn[out.key]! >= at && _partIn[out.key]! < k) return Future.value(false);
      }
      slot = out.key;
      _slotOf.remove(_partIn[slot]);
    }
    _partIn[slot] = k;
    _used[slot] = ++_clock;
    // Listed as kept only once written, so nothing reads a slot half written. A whole part's
    // bytes don't change any more, so they're written as they are, with no copy.
    _writing++;
    var failed = false;
    return _then<bool>((file) async {
          try {
            if (FastLane.breakStore) throw const FileSystemException('No room');
            // Given a slot before the file opened, when [slots] was still the most wanted rather than
            // what the room left on the device allows (_fit): past that, not written (11 parts
            // were kept where there was room for 10, on a slower computer).
            if (slot >= slots) return false;
            await file.setPosition(slot * FastLane.part);
            await file.writeFrom(data);
          } on Object {
            failed = true;
            rethrow;
          }
          if (_partIn[slot] != k) return false;
          _slotOf[k] = slot;
          _lookAgain();
          return true;
        }, false)
        .then((kept) {
          // Not written (the disk full, or the file gone): the slot is free again, and the part no
          // longer taken as being written, so it can be kept later.
          if (!kept && _partIn[slot] == k && _slotOf[k] != slot) {
            _partIn.remove(slot);
            _used.remove(slot);
          }
          // The disk is full after all: this store takes no more room than it has, and stores
          // opened from now on are smaller.
          if (failed) {
            FastLane.storeShrunk = true;
            slots = min(slots, _partIn.length);
          }
          return kept;
        })
        .whenComplete(() => _writing--);
  }

  // Parts waiting their turn to be written, each held in memory until it is.
  int _writing = 0;
  // A store slow to write (a slow SD card) has several parts waiting: no more are fetched only
  // to be kept there until it catches up, as they would pile up in memory meanwhile.
  bool get behind => _writing >= (Platform.isAndroid || FastLane.small ? 3 : 6);

  Future<Uint8List?> take(int k, int length) {
    final slot = _slotOf[k];
    if (slot == null) return Future.value(null);
    _used[slot] = ++_clock;
    return _then<Uint8List?>((file) async {
      if (_partIn[slot] != k) return null;
      await file.setPosition(slot * FastLane.part);
      final bytes = await file.read(length);
      return bytes.length == length ? bytes : null;
    }, null).then((bytes) {
      // A part that couldn't be read back is no longer counted as here, so it comes from a host
      // next time instead of being read from disk again and again.
      if (bytes == null && _slotOf[k] == slot) {
        _slotOf.remove(k);
        _partIn.remove(slot);
        _used.remove(slot);
      }
      return bytes;
    });
  }

  void close() {
    _closed = true;
    ready = false;
    _slotOf.clear();
    unawaited(
      _last.then((_) async {
        final file = await _file;
        await file?.close().catchError((Object _) => file);
        final path = _path;
        if (path != null) await File(path).delete().catchError((Object _) => File(path));
      }),
    );
  }
}

// What the lane learns of hosts (see _Host._learned) and where links land (noteLanding), kept in
// a small file on this device beside the store, so the first film after a restart starts where
// the last one left off rather than with a few connections and seconds of finding more. One set
// for each network, as what a host is worth depends on the line to it; nothing older than a
// week. Only once the player has said which network this is: tests keep nothing.
class _HostMemory {
  static const keep = Duration(days: 7);
  static String? _network;
  // What's kept for each network, as written: by host, its learned values.
  static final _saved = <String, Map<String, Map<String, Object?>>>{};
  // The file read for its landings only ([landingsOnly]), and read whole ([network]): a write
  // before the whole of it was read would drop the other networks' values.
  static Future<void>? _loading;
  static Future<void>? _hostsLoading;
  static Timer? _saving;

  static Future<File?> _file() async {
    final dir = await FastLane.diskFolder();
    return dir == null ? null : File('${dir.path}/hosts.json');
  }

  static Future<void> network(String key) async {
    await (_hostsLoading ??= _loading = _read(hosts: true));
    if (key == _network) return;
    final was = _network;
    if (was != null) _keep(was);
    _network = key;
    final mine = _saved[key] ?? const {};
    // What was learned before the network was named is this network's, newer than what's kept.
    if (was != null) _Host._learned.clear();
    for (final e in mine.entries) {
      final known = _decode(e.value);
      if (known != null) _Host._learned.putIfAbsent(e.key, () => known);
    }
    soon();
  }

  static Future<void> landingsOnly() => _loading ??= _read(hosts: false);

  // The learned values in memory go into what's kept for [network].
  static void _keep(String network) {
    final kept = _saved[network] ??= {};
    for (final e in _Host._learned.entries) {
      kept[e.key] = {
        'a': e.value.allowed,
        'j': e.value.judged,
        'w': e.value.wide,
        's': e.value.speed,
        'g': e.value.growing,
        'c': e.value.capsEach,
        't': e.value.wait?.inMilliseconds,
        'l': e.value.limit,
        'k': e.value.took,
        'at': e.value.when.millisecondsSinceEpoch,
      };
    }
  }

  static ({
    int allowed,
    bool judged,
    bool wide,
    double? speed,
    bool growing,
    DateTime? growAgain,
    bool? capsEach,
    Duration? wait,
    int? limit,
    int took,
    DateTime when,
  })?
  _decode(Map<String, Object?> m) {
    final allowed = m['a'], at = m['at'];
    if (allowed is! int || at is! int) return null;
    final when = DateTime.fromMillisecondsSinceEpoch(at);
    if (DateTime.now().difference(when) > keep) return null;
    final wait = m['t'];
    return (
      allowed: allowed,
      judged: m['j'] == true,
      wide: m['w'] == true,
      speed: (m['s'] as num?)?.toDouble(),
      growing: m['g'] != false,
      growAgain: null,
      capsEach: m['c'] as bool?,
      wait: wait is int ? Duration(milliseconds: wait) : null,
      limit: m['l'] is int ? m['l'] as int : null,
      took: m['k'] is int ? m['k'] as int : 0,
      when: when,
    );
  }

  static Future<void> _read({required bool hosts}) async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return;
      final json = jsonDecode(await file.readAsString());
      if (json is! Map) return;
      final now = DateTime.now();
      final landings = json['landings'];
      if (landings is Map) {
        for (final e in landings.entries) {
          final v = e.value;
          if (e.key is! String || v is! List || v.length != 2) continue;
          final [account, at] = v;
          if (account is! String || at is! int) continue;
          final when = DateTime.fromMillisecondsSinceEpoch(at);
          if (now.difference(when) > keep) continue;
          _landings.putIfAbsent(e.key as String, () => account);
          _landedWhen.putIfAbsent(e.key as String, () => when);
        }
      }
      final networks = json['networks'];
      if (!hosts || networks is! Map) return;
      for (final n in networks.entries) {
        if (n.key is! String || n.value is! Map) continue;
        _saved[n.key as String] = {
          for (final h in (n.value as Map).entries)
            if (h.key is String && h.value is Map)
              h.key as String: (h.value as Map).cast<String, Object?>(),
        };
      }
    } on Object {
      // A memory that doesn't read is started again.
    }
  }

  // Written a little after something changes, not at every change (hosts are remembered every
  // second while films play).
  static void soon() {
    if (_network == null) return;
    _saving ??= Timer(const Duration(seconds: 15), () {
      _saving = null;
      unawaited(write());
    });
  }

  static Future<void> write() async {
    final network = _network;
    if (network == null) return;
    _keep(network);
    final now = DateTime.now();
    bool fresh(int? at) =>
        at != null && now.difference(DateTime.fromMillisecondsSinceEpoch(at)) <= keep;
    for (final kept in _saved.values) {
      kept.removeWhere((_, v) => !fresh(v['at'] as int?));
    }
    _saved.removeWhere((_, v) => v.isEmpty);
    final json = {
      'networks': _saved,
      'landings': {
        for (final e in _landings.entries)
          if (_landedWhen[e.key] case final seen? when now.difference(seen) <= keep)
            e.key: [e.value, seen.millisecondsSinceEpoch],
      },
    };
    try {
      final file = await _file();
      if (file == null) return;
      await file.parent.create(recursive: true);
      // Written beside it first and then moved over, so a reader never sees half of it.
      final next = File('${file.path}.new');
      await next.writeAsString(jsonEncode(json), flush: true);
      await next.rename(file.path);
    } on Object {
      // Not kept this time; the next change tries again.
    }
  }

  static void forget() {
    _saving?.cancel();
    _saving = null;
    _saved.clear();
    _network = null;
    _loading = null;
    _hostsLoading = null;
  }
}

// Bytes free on the disk holding [dir]: from Windows itself, elsewhere from df (Linux, macOS and
// Android all have one). Null when it can't be told.
Future<int?> _freeSpace(Directory dir) async {
  try {
    if (Platform.isWindows) return _windowsFree(dir.path);
    final r = await Process.run('df', ['-Pk', dir.path]);
    if (r.exitCode != 0) return null;
    final lines = (r.stdout as String).trim().split('\n');
    final columns = lines.last.trim().split(RegExp(r'\s+'));
    final kb = columns.length >= 4 ? int.tryParse(columns[3]) : null;
    return kb == null ? null : kb * 1024;
  } on Object {
    return null;
  }
}

typedef _FreeC = Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);
typedef _FreeDart = int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);

int? _windowsFree(String path) => using((arena) {
  final free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<_FreeC, _FreeDart>('GetDiskFreeSpaceExW');
  final available = arena<Uint64>();
  final ok = free(path.toNativeUtf16(allocator: arena), available, nullptr, nullptr);
  return ok == 0 ? null : available.value;
});
