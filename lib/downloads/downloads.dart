// Films saved to this device: a queue that downloads a few at a time, each in several parts at
// once, and picks up where it stopped after a restart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../data/safe_write.dart' show diskFull, writeSafely;
import '../data/save_later.dart';
import '../player/decoders.dart' show Decoders;
import '../player/fast_lane.dart' show debridHost;
import '../player/hosts.dart' show Hosts;
import '../player/probe.dart';
import '../player/streams.dart' as s;
import '../player/torrents.dart';
import 'free_space.dart' as room;
import 'playlists.dart';
import 'saved_subtitles.dart';

export 'saved_subtitles.dart' show SavedSubtitle;

const _minPart = 4 * 1024 * 1024;
// A film is fetched in parts of 8 to 16 MB, taken in turn by the download's connections.
const _smallPart = 8 * 1024 * 1024;
const _bigPart = 16 * 1024 * 1024;
// An idle connection takes half of what's left of a part being fetched, when that's at least this.
const _minTake = 1024 * 1024;
// What arrives is written to disk in about this much at a time.
const _gather = 1024 * 1024;
const _tries = 5;
// Under this many bytes a second, a download has hardly moved.
const _hardlyMoving = 16 * 1024;
const _idle = Duration(seconds: 30);
// A debrid host bans an account read over many connections at once, so every download together
// opens no more to one than the player's lane does (fast_lane.dart's _Host.ceiling). Any other
// host takes as many as the lane's own client keeps open to it.
const _debridMost = 3;
const _hostMost = 16;
// HLS and DASH pieces joined into a track's file wait for the note beside them to claim them, at
// least every few seconds or this many bytes. Only then are the pieces deleted.
const _claimEvery = 16 * 1024 * 1024;
// A host that asks the last connection left to wait this many times in a row fails the download,
// which is then tried again later.
const _mostWaits = 8;
// The longest a host's "try again after" is waited for at once.
const _longestWait = Duration(minutes: 5);
const _videoTypes = {'mp4', 'mkv', 'webm', 'avi', 'mov', 'm4v', 'ts', 'ogv'};

enum DownloadState { queued, downloading, paused, done, failed }

class Download {
  Download({
    required this.id,
    required this.slug,
    required this.title,
    required this.label,
    required this.url,
    required this.kind,
    required this.file,
    this.ep,
    this.headers = const {},
    this.addedAt = 0,
    this.fileIdx,
  });

  final String id, slug, title;
  // What it's a copy of, and where from. An episode queued with its series or season has none
  // yet ('' address): its copy is looked up when it's next to start, in the quality of [like].
  String label, url, kind;
  final String? ep;
  int? fileIdx;
  Map<String, String> headers;
  // The copy whose quality a queued episode's own copy is to match (a stream as an add-on gave
  // it), kept so it's found again after a restart.
  Map<String, dynamic>? like;
  // Its copy being looked up now. Not saved.
  bool finding = false;
  final int addedAt;
  String file;
  // A stream whose sound comes apart from its picture is saved as two files.
  String? audio;
  // Subtitles saved beside the film once it's here, in the language the viewer reads them in
  // (saved_subtitles.dart). [subtitlesAsked]: the service has been asked which there are, so a
  // film with none in that language isn't asked about again.
  List<SavedSubtitle> subtitles = [];
  bool subtitlesAsked = false;
  // The sound language an HLS or DASH download was first planned with. A resumed one keeps it,
  // so its sound never mixes pieces of two tracks after the player's setting changes.
  String? language;
  // For HLS and DASH, which arrive in many small pieces.
  int pieces = 0;
  int piecesDone = 0;
  int total = 0;
  int received = 0;
  bool ranges = false;
  DownloadState state = DownloadState.queued;
  String error = '';
  // [start, end, done] for each part. `end` is -1 when the size isn't known.
  List<List<int>> parts = [];
  // What told the host's copy of the film apart when it was planned (its ETag, or when it last
  // changed), and the host that said so. Parts asked of that host come only if it's still the
  // same film; one that changed meanwhile would otherwise be stitched into its old self.
  String? tag, tagAt;
  // When the host said the film last changed, kept beside an ETag [tag]. A host of several
  // servers behind one name may give each its own ETag for the same file; a part that comes
  // whole from one of them, the same size and changed at the same time, is the same film.
  String? stamp;
  // Why it failed, for what's tried again by itself: 'link' (it stopped working), 'refused',
  // 'disk', 'changed', 'none' (no copy of a queued episode answered), or '' when the host
  // stopped answering or was busy.
  String cause = '';
  // How many times it has been tried again by itself since it last moved on, and when it's
  // next tried (milliseconds since 1970), for one waiting to be. Both saved, so a restart
  // carries on with the wait rather than forgetting it.
  int _again = 0;
  int? retryAt;
  // Parts written to since the film was last flushed to disk, with what each had then: the saved
  // list claims only what's surely there. Not saved.
  final _unflushed = Map<List<int>, int>.identity();
  double speed = 0;
  // How many parts or pieces are being fetched now. Not saved.
  int connections = 0;
  int _seen = 0;
  // A torrent download's peers sending now, from the torrent helper; null until it says. Not
  // saved.
  int? peers;
  // DASH tracks that are one whole file, being fetched now: each counts towards the progress by
  // how much of it has come, rather than only once it's all here. Not saved.
  final _growing = <_Span>[];
  // Seconds in a row the download has hardly moved.
  int _slow = 0;
  // When it last failed (milliseconds since 1970), so one that failed as the connection went
  // gets that try back. Not saved.
  int _failedAt = 0;

  @visibleForTesting
  set stillFor(int seconds) => _slow = seconds;

  // A torrent that has hardly moved for a while is waiting for peers, and says so, rather than
  // showing a speed of nothing.
  bool get waitingForPeers =>
      kind == 'torrent' && state == DownloadState.downloading && _slow >= 10;

  double get progress => pieces > 0
      ? ((piecesDone + _growing.fold(0.0, (n, s) => n + s.share)) / pieces).clamp(0, 1)
      : total > 0
      ? (received / total).clamp(0, 1)
      : 0;
  bool get inPieces => kind == 'hls' || kind == 'dash';
  // Where an HLS or DASH download keeps its pieces until they're joined: its own, by its ID, as
  // two downloads can share a name once one's ending changes. Noted once it's made ([piecesAt]),
  // so a film that then moves to another name ("Film (2)") still finds its pieces.
  String? piecesAt;
  String get piecesFolder =>
      piecesAt ?? '${file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '')}.$id.pieces';
  Duration? get left =>
      speed > 0 && total > 0 ? Duration(seconds: ((total - received) / speed).round()) : null;
  String get saveAs => ep == null ? slug : '$slug/$ep';

  // The subtitles saved with the film that are still beside it, as the player lists subtitles.
  List<s.Subtitle> get savedSubtitles => [
    for (final x in subtitles)
      if (File(x.path).existsSync()) x.subtitle,
  ];

  Map<String, Object?> toJson() => {
    'id': id,
    'slug': slug,
    'title': title,
    'label': label,
    'url': url,
    'kind': kind,
    'file': file,
    'audio': audio,
    if (subtitles.isNotEmpty) 'subtitles': [for (final x in subtitles) x.toJson()],
    if (subtitlesAsked) 'subtitlesAsked': true,
    'language': language,
    'piecesAt': ?piecesAt,
    'pieces': pieces,
    'piecesDone': piecesDone,
    'ep': ep,
    'fileIdx': fileIdx,
    'headers': headers,
    'like': ?like,
    'addedAt': addedAt,
    'total': total,
    'received': received,
    'ranges': ranges,
    'tag': tag,
    'tagAt': tagAt,
    'stamp': stamp,
    'state': state == DownloadState.downloading ? DownloadState.queued.name : state.name,
    'error': error,
    'cause': cause,
    'again': _again,
    'retryAt': retryAt,
    'parts': [
      for (final p in parts) [p[0], p[1], _unflushed[p] ?? p[2]],
    ],
  };

  static Download fromJson(Map<String, dynamic> j) =>
      Download(
          id: j['id'] as String,
          slug: j['slug'] as String,
          title: j['title'] as String,
          label: j['label'] as String? ?? '',
          url: j['url'] as String,
          kind: j['kind'] as String? ?? 'file',
          file: j['file'] as String,
          ep: j['ep'] as String?,
          fileIdx: j['fileIdx'] as int?,
          headers: (j['headers'] as Map? ?? const {}).cast<String, String>(),
          addedAt: j['addedAt'] as int? ?? 0,
        )
        ..audio = j['audio'] as String?
        ..like = (j['like'] as Map?)?.cast<String, dynamic>()
        ..subtitles = [
          for (final x in (j['subtitles'] as List? ?? const [])) ?SavedSubtitle.fromJson(x),
        ]
        ..subtitlesAsked = j['subtitlesAsked'] == true
        ..language = j['language'] as String?
        ..piecesAt = j['piecesAt'] as String?
        ..pieces = j['pieces'] as int? ?? 0
        ..piecesDone = j['piecesDone'] as int? ?? 0
        ..total = j['total'] as int? ?? 0
        ..received = j['received'] as int? ?? 0
        ..ranges = j['ranges'] as bool? ?? false
        ..tag = j['tag'] as String?
        ..tagAt = j['tagAt'] as String?
        ..stamp = j['stamp'] as String?
        ..cause = j['cause'] as String? ?? ''
        .._again = j['again'] as int? ?? 0
        ..retryAt = j['retryAt'] as int?
        ..state = DownloadState.values.byName(j['state'] as String? ?? 'queued')
        ..error = j['error'] as String? ?? ''
        ..parts = [
          for (final p in (j['parts'] as List? ?? const []))
            (p as List).map((n) => n as int).toList(),
        ];
}

// Why a download couldn't be added, said to the viewer.
class DownloadProblem implements Exception {
  const DownloadProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

// What to say when the films' folder can't be written to.
String _cantWrite(Object e) => e is FileSystemException && diskFull(e)
    ? 'This device is out of space. Free up some room and try again.'
    : e is FileSystemException && fileTooBig(e)
    ? 'This drive can’t hold files over 4 GB (it’s likely FAT32). Choose another folder in the download settings.'
    : 'The download folder can’t be written to. Check it’s there, or choose another in the download settings.';

// A file grown past what the drive's format allows: FAT32's 4 GB, as Linux, Android and macOS
// (EFBIG, 27) and Windows (ERROR_FILE_TOO_LARGE, 223) number it. Trying again wouldn't help.
bool fileTooBig(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 27 || code == 223;
}

// A file or folder name every system takes: no marks they refuse, no dots or spaces at the end
// (Windows drops them, and ".." means the folder above), and none of the names Windows keeps
// for devices, such as CON or COM1, even before an ending. At most [most] characters, and never
// more than half again as many bytes, so with its endings (" (2).sound.mp4.part", a pieces
// folder's ID) it stays inside the 255 bytes a name may have.
String safeName(String text, {int most = 120}) {
  var name = text.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '').trim();
  final bytes = most * 3 ~/ 2;
  if (name.length > most || utf8.encode(name).length > bytes) {
    final kept = StringBuffer();
    var length = 0;
    for (final c in name.runes) {
      final char = String.fromCharCode(c);
      length += utf8.encode(char).length;
      if (kept.length + char.length > most || length > bytes) break;
      kept.write(char);
    }
    name = kept.toString().trim();
  }
  name = name.replaceFirst(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) return 'Untitled';
  final device = RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$', caseSensitive: false);
  return device.hasMatch(name.split('.').first.trim()) ? '_$name' : name;
}

class _Stopped implements Exception {}

// The drive hasn't room for the film.
class _NoRoom implements Exception {
  const _NoRoom(this.needed, this.free);

  final int needed, free;
}

class _Gone implements Exception {}

// No copy of a queued episode in the quality chosen answered.
class _NoCopy implements Exception {}

class _Refused implements Exception {
  const _Refused(this.message);

  final String message;
}

// The film on the host isn't the one being downloaded any more: another size, or a part asked for
// only if it was the same came whole instead.
class _Changed implements Exception {
  const _Changed();
}

// The host has as many connections as it takes for now (429 or 503), and may say how long to wait.
class _Busy implements Exception {
  const _Busy(this.wait);

  final Duration? wait;
}

// What no other connection, or trying again later, would get past.
bool _lasting(Object e) => e is _Gone || e is _Refused || e is FileSystemException || e is _Changed;

// A connection setup for downloads: never compressed (a part's bytes must be the file's own), and
// let go of after a few idle seconds, before a host's own keep-alive time runs out.
HttpClient _newClient() => HttpClient()
  ..connectionTimeout = _idle
  ..idleTimeout = const Duration(seconds: 4)
  ..autoUncompress = false
  ..userAgent = 'libmpv';

// Lets go of an answer that won't be read, and its connection with it.
void _drop(HttpClientResponse response) {
  try {
    unawaited(response.listen(null).cancel().catchError((Object _) {}));
  } on StateError {
    // Already being read.
  }
}

class _Job {
  _Job(this.item);

  final Download item;
  final clients = <HttpClient>[];
  // The job's own connections, kept open from one part or piece to the next, rather than a new
  // connection (and on HTTPS a new handshake) for each.
  HttpClient? http;
  // Where each link the job fetches in parts sent it on to (a debrid or add-on link that resolves
  // to its file): later parts go straight there rather than asking the link again each time.
  final landed = <String, String>{};
  // DASH tracks that are one whole file, being fetched in parts, with the note of what each has.
  final tracks = <(_Span, _Saved)>[];
  bool stopped = false;
  // Past waiting for a change of download folder ([Downloads._repointing]): where it saves is
  // settled.
  bool begun = false;
  // Done once the job has let go of every file it had open.
  final settled = Completer<void>();

  void stop() {
    stopped = true;
    for (final c in clients) {
      c.close(force: true);
    }
  }
}

// A file fetched in parts: the film itself, or a DASH track that is one whole file. [parts] are
// [start, end, written] as on a download, and [total], [ranges], [tag] and [tagAt] say the same.
class _Span {
  _Span(
    this.parts, {
    this.total = 0,
    this.ranges = false,
    this.tag,
    this.tagAt,
    this.stamp,
    Map<List<int>, int>? unflushed,
  }) : unflushed = unflushed ?? Map.identity();

  static _Span fromJson(Map<String, dynamic> j) => _Span(
    [for (final p in j['parts'] as List) (p as List).map((n) => n as int).toList()],
    total: j['total'] as int,
    ranges: j['ranges'] as bool,
    tag: j['tag'] as String?,
    tagAt: j['tagAt'] as String?,
    stamp: j['stamp'] as String?,
  );

  List<List<int>> parts;
  int total;
  bool ranges;
  String? tag, tagAt, stamp;
  // Parts written to since the file was last flushed to disk, with what each had then.
  final Map<List<int>, int> unflushed;

  // Only what's surely on disk.
  Map<String, Object?> toJson() => {
    'total': total,
    'ranges': ranges,
    'tag': tag,
    'tagAt': tagAt,
    'stamp': stamp,
    'parts': [
      for (final p in parts) [p[0], p[1], unflushed[p] ?? p[2]],
    ],
  };

  // How much of the file has come, from 0 to 1; 0 while its size isn't known.
  double get share => total > 0 ? (parts.fold(0, (n, p) => n + p[2]) / total).clamp(0, 1) : 0;

  // Every part there: one that ended short would leave zeros inside a file that looks finished.
  bool get whole {
    final got = parts.fold(0, (n, p) => n + p[2]);
    return !parts.any((p) => p[1] >= 0 && p[2] < p[1] - p[0] + 1) && (!ranges || got == total);
  }
}

// Connections open to each host from every download together, so several downloads at once never
// open more than a host takes.
class _Budget {
  final _open = <String, int>{};
  final _waiting = <String, List<Completer<void>>>{};

  Future<void> take(String host, int most, _Job job) async {
    while ((_open[host] ?? 0) >= most) {
      if (job.stopped) throw _Stopped();
      final turn = Completer<void>();
      final line = _waiting[host] ??= [];
      line.add(turn);
      // Looked at again every second too, so a job stopped meanwhile doesn't wait for ever.
      await turn.future.timeout(const Duration(seconds: 1), onTimeout: () {});
      line.remove(turn);
      if (line.isEmpty) _waiting.remove(host);
    }
    if (job.stopped) throw _Stopped();
    _open[host] = (_open[host] ?? 0) + 1;
  }

  void give(String host) {
    final n = (_open[host] ?? 1) - 1;
    if (n > 0) {
      _open[host] = n;
    } else {
      _open.remove(host);
    }
    final line = _waiting[host];
    if (line != null && line.isNotEmpty) {
      final next = line.removeAt(0);
      if (!next.isCompleted) next.complete();
    }
  }
}

// A connection's open film, and the parts it has written to since it last made sure what it wrote
// is on disk. While the film comes, that's done every few seconds for all of a download's
// connections together ([due], [syncAll]), rather than at the end of each part, as each flush
// waits for the disk; a connection makes sure of its own parts when it hands one back or stops.
class _Writer {
  _Writer(this.together);

  RandomAccessFile? file;
  final dirty = Set<List<int>>.identity();
  // When the download's connections last made sure of what they wrote, shared between them.
  final Stopwatch together;

  bool get due => together.elapsed >= Downloads.syncEvery;

  // Only then does the saved list claim what was written. What can't be flushed stays unclaimed,
  // and is fetched again after a restart.
  Future<void> sync(_Span span, _Queue queue) async {
    final f = file;
    if (f == null || dirty.isEmpty) return;
    final written = dirty.toList();
    try {
      await f.flush();
    } on Object {
      return;
    }
    for (final p in written) {
      span.unflushed.remove(p);
    }
    dirty.removeAll(written);
    queue.joinWhole();
  }

  // What every connection of the download wrote, made sure of with one flush of this one's file:
  // a flush is of the file, whichever connection's handle asks, so it takes in every write that
  // had finished when it began. A part written to since claims only what it had then.
  Future<void> syncAll(_Span span, _Queue queue) async {
    together.reset();
    final f = file;
    if (f == null || span.unflushed.isEmpty) return;
    final had = Map<List<int>, int>.identity();
    for (final p in span.unflushed.keys) {
      had[p] = p[2];
    }
    try {
      await f.flush();
    } on Object {
      return;
    }
    for (final MapEntry(key: p, value: n) in had.entries) {
      final noted = span.unflushed[p];
      // Made sure of meanwhile by its own connection.
      if (noted == null) continue;
      if (p[2] == n) {
        span.unflushed.remove(p);
      } else {
        span.unflushed[p] = max(noted, n);
      }
    }
    queue.joinWhole();
  }
}

// A file the downloads rewrite while films download: the list, and a track's note of its parts.
// Written at once after anything the viewer or a download did ([now]), and with the progress every
// few seconds ([soon]) away from the screen's thread, one write at a time and only when it
// changed. A write made at once wins over one still on its way, which is dropped.
class _Saved {
  _Saved(this.file);

  final File file;
  // What the file holds, as far as is known.
  String? _text;
  // Counts the writes made at once, so one on its way can tell it was overtaken.
  int _turn = 0;
  bool _writing = false;
  // A write at once that failed (a full disk, a file another program holds): tried again by
  // itself, a little later each time up to a minute, as the store's list is (Store._drain), so a
  // change isn't left only in memory while nothing else changes.
  String? _failed;
  Timer? _retry;
  var _wait = _firstWait;
  static const _firstWait = Duration(seconds: 2), _mostWait = Duration(minutes: 1);

  void now(String text) {
    _turn++;
    if (writeSafely(file, text)) {
      _text = text;
      _written();
      return;
    }
    _text = null;
    _failed = text;
    _retry ??= Timer(_wait, _again);
  }

  void _again() {
    _retry = null;
    final text = _failed;
    if (text == null) return;
    final grow = _wait * 2;
    _wait = grow > _mostWait ? _mostWait : grow;
    now(text);
  }

  void _written() {
    _failed = null;
    _retry?.cancel();
    _retry = null;
    _wait = _firstWait;
  }

  // As the app closes: a write that failed is tried once more, now.
  void flush() {
    if (_failed case final text?) now(text);
  }

  // Counts the writes made at once: taken before text made away from the screen's thread, so a
  // write at once made meanwhile isn't overtaken by the older text ([soon]'s [since]).
  int get turn => _turn;
  bool get writing => _writing;

  void soon(String text, {int? since}) {
    if (_writing || text == _text) return;
    if (since != null && since != _turn) return;
    _writing = true;
    final turn = _turn;
    // Not the .new that a write at once uses, which this could otherwise write into midway.
    final next = File('${file.path}.soon');
    unawaited(() async {
      try {
        await next.writeAsString(text, flush: true);
        // Put in place on the screen's thread, so no write at once lands between the look at
        // [_turn] and the swap.
        if (turn == _turn) {
          next.renameSync(file.path);
          _text = text;
          // Newer than any write at once that failed: nothing left to try again.
          _written();
        } else {
          await next.delete();
        }
      } on FileSystemException {
        // Written with the next change.
      } finally {
        _writing = false;
      }
    }());
  }

  // The file is being deleted: a write on its way is dropped.
  void forget() {
    _turn++;
    _text = null;
    _written();
  }
}

// A film's parts, handed out to the download's connections in order. When none is left to start,
// an idle connection takes the back half of the part with the most still to come, so a slow
// connection never holds up the end on its own.
class _Queue {
  _Queue(this.parts, this.unflushed);

  final List<List<int>> parts;
  final Map<List<int>, int> unflushed;
  // Each part being fetched, with how much of it has arrived, written or not.
  final _taken = Map<List<int>, int>.identity();
  // Parts of unknown size, fetched to their end.
  final _ended = Set<List<int>>.identity();
  // What no connection can get past: nothing more is handed out after it.
  Object? error;

  int get busy => _taken.length;

  static int _length(List<int> p) => p[1] - p[0] + 1;

  bool _whole(List<int> p) => p[1] >= 0 ? p[2] >= _length(p) : _ended.contains(p);

  List<int>? take() {
    if (error != null) return null;
    for (final p in parts) {
      if (!_taken.containsKey(p) && !_whole(p)) {
        _taken[p] = p[2];
        return p;
      }
    }
    List<int>? from;
    var most = 0;
    for (final MapEntry(key: p, value: got) in _taken.entries) {
      if (p[1] < 0) continue;
      final left = _length(p) - got;
      if (left > most) {
        most = left;
        from = p;
      }
    }
    if (from == null || most < _minTake) return null;
    final at = from[0] + _taken[from]! + most ~/ 2;
    final taken = [at, from[1], 0];
    from[1] = at - 1;
    parts.insert(parts.indexOf(from) + 1, taken);
    _taken[taken] = 0;
    return taken;
  }

  // What's left of a part to fetch now: it shrinks when another connection takes its back half.
  int left(List<int> p) => _length(p) - _taken[p]!;

  void arrived(List<int> p, int n) => _taken[p] = _taken[p]! + n;

  // A part asked for again starts from what's written.
  void again(List<int> p) => _taken[p] = p[2];

  void failed(Object e) => error ??= e;

  void letGo(List<int> p) {
    _taken.remove(p);
    if (p[1] < 0 || !_whole(p)) return;
    // Finished neighbours are joined, so a long film's list stays short.
    // Only parts surely on disk, so the saved list never claims more than is there.
    bool joins(List<int> a, List<int> b) =>
        a[1] + 1 == b[0] &&
        _whole(a) &&
        _whole(b) &&
        !_taken.containsKey(a) &&
        !_taken.containsKey(b) &&
        !unflushed.containsKey(a) &&
        !unflushed.containsKey(b);
    void join(int i) {
      final next = parts.removeAt(i + 1);
      parts[i]
        ..[1] = next[1]
        ..[2] = next[1] - parts[i][0] + 1;
    }

    var i = parts.indexOf(p);
    if (i > 0 && joins(parts[i - 1], p)) join(--i);
    if (i + 1 < parts.length && joins(parts[i], parts[i + 1])) join(i);
  }

  // Finished neighbours joined once they're surely on disk.
  void joinWhole() {
    for (var i = parts.length - 2; i >= 0; i--) {
      if (!_taken.containsKey(parts[i]) && _whole(parts[i])) letGo(parts[i]);
    }
  }

  void ended(List<int> p) => _ended.add(p);

  // Whether anything is left that may need a connection: a part not started, or one under way,
  // which could yet be shared or handed back.
  bool get open =>
      error == null &&
      (_taken.isNotEmpty || parts.any((p) => !_taken.containsKey(p) && !_whole(p)));
}

// One track of an HLS or DASH download, joined into its own file in the pieces folder as its
// pieces arrive, rather than all at the end.
class _Track {
  _Track(this.tag, this.names);

  final String tag;
  // Its pieces in order, the start piece first.
  final List<String> names;
  // How many pieces are in the file now, and how long it is after them.
  int count = 0, length = 0;
  // Pieces fetched but not yet joined: each waits for the ones before it.
  final ready = <String>{};
  // Pieces in the file that the note doesn't claim yet. They stay on disk until it does.
  final unclaimed = <String>[];
  RandomAccessFile? out;
}

// An HLS or DASH download's tracks, each joined into its file as its pieces arrive: whenever the
// next piece in order is here, it goes on the end of the file. A note beside the pieces says how
// many of each track are joined and how long its file was after them. Only the note is trusted
// after a pause, a crash or a restart, so it's written only once the files are flushed to disk,
// and a piece is deleted only once the note claims it: it never claims more than is on disk.
class _Joins {
  _Joins(this.folder, this.tracks);

  final String folder;
  final List<_Track> tracks;
  // Bytes joined since the note last claimed what's joined, and how long since it did.
  var _waiting = 0;
  final _since = Stopwatch()..start();
  final _buffer = Uint8List(1024 * 1024);

  File get _note => File('$folder/joined');

  static File fileOf(String folder, String tag) => File('$folder/$tag.joined');

  // Each track's file cut back to what the note says, so anything joined after the note was last
  // written is joined again from its piece, still here. Pieces the note claims that weren't
  // deleted yet go now. A file shorter than the note says isn't trusted: that track starts again.
  Future<void> open(Set<String> here) async {
    final noted = <String, (int, int)>{};
    try {
      for (final line in (await _note.readAsString()).split('\n')) {
        final words = line.split(' ');
        if (words.length == 3) noted[words[0]] = (int.parse(words[1]), int.parse(words[2]));
      }
    } on Object {
      // Nothing joined yet, or a note that can't be read: every track starts again.
      noted.clear();
    }
    for (final t in tracks) {
      var (count, length) = noted[t.tag] ?? (0, 0);
      final out = t.out = await fileOf(folder, t.tag).open(mode: FileMode.append);
      if (count < 0 || count > t.names.length || length < 0 || await out.length() < length) {
        (count, length) = (0, 0);
      }
      await out.truncate(length);
      await out.setPosition(length);
      t
        ..count = count
        ..length = length;
      for (final name in t.names.take(count)) {
        if (!here.contains(name)) continue;
        try {
          await File('$folder/$name').delete();
        } on FileSystemException {
          // Gone with the folder at the end.
        }
      }
    }
  }

  // Every piece that's next in order goes on the end of its track's file. Once enough has been
  // joined, or a few seconds have passed, the note claims it.
  Future<void> catchUp() async {
    for (final t in tracks) {
      final out = t.out!;
      while (t.count < t.names.length && t.ready.remove(t.names[t.count])) {
        final name = t.names[t.count];
        final piece = await File('$folder/$name').open();
        var length = t.length;
        try {
          for (int n; (n = await piece.readInto(_buffer)) > 0;) {
            await out.writeFrom(_buffer, 0, n);
            length += n;
          }
        } finally {
          await piece.close();
        }
        _waiting += length - t.length;
        t
          ..length = length
          ..count += 1
          ..unclaimed.add(name);
        if (_waiting >= _claimEvery) await claim();
      }
    }
    if (_waiting > 0 && _since.elapsed >= Downloads.syncEvery) await claim();
  }

  // The files flushed to disk, then the note says what's in them, then the pieces it now claims
  // are deleted. A crash between any two of these leaves the note claiming only what's on disk.
  Future<void> claim() async {
    if (tracks.every((t) => t.unclaimed.isEmpty)) return;
    await flush();
    final next = File('${_note.path}.new');
    try {
      await next.writeAsString(
        [for (final t in tracks) '${t.tag} ${t.count} ${t.length}'].join('\n'),
        flush: true,
      );
      await next.rename(_note.path);
    } on FileSystemException catch (e) {
      // A full disk fails the download. Anything else (the note held open a moment) leaves the
      // pieces where they are, for the next try to claim.
      if (diskFull(e)) rethrow;
      return;
    }
    _waiting = 0;
    _since.reset();
    for (final t in tracks) {
      for (final name in t.unclaimed) {
        try {
          await File('$folder/$name').delete();
        } on FileSystemException {
          // Gone with the folder at the end.
        }
      }
      t.unclaimed.clear();
    }
  }

  Future<void> flush() async {
    for (final t in tracks) {
      await t.out?.flush();
    }
  }

  Future<void> close() async {
    for (final t in tracks) {
      try {
        await t.out?.close();
      } on Object {
        // Already closed.
      }
      t.out = null;
    }
  }
}

// What Watcher may do on a phone's mobile data, one choice for streaming and downloads alike:
// [free] streams at full speed, loads ahead while paused, downloads, and fetches updates and the
// catalogue on mobile data; [save] streams lighter (reading as it plays) but still downloads what
// was asked for; [wifi] streams lighter and keeps downloads and updates for Wi-Fi.
enum MobileData { free, save, wifi }

const mobileDataNames = {
  MobileData.free: 'Use freely',
  MobileData.save: 'Save data',
  MobileData.wifi: 'Wi-Fi only',
};

const mobileDataLines = {
  MobileData.free: 'Films at full speed, downloads and updates on mobile data too',
  MobileData.save: 'Films stream lighter; downloads still run',
  MobileData.wifi: 'Films stream lighter; downloads and updates wait for Wi-Fi',
};

class Downloads extends ChangeNotifier {
  Downloads(this.file) {
    _read();
    // Failed downloads that were waiting to be tried again carry on waiting for what's left of
    // their wait, or are tried at once when it ran out while the app was closed.
    for (final d in items) {
      if (d.state == DownloadState.failed && d.retryAt != null) _armRetry(d);
    }
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    scheduleMicrotask(pump);
  }

  // How the saved list is read: a test has it fail.
  @visibleForTesting
  static String Function(File file) readList = (file) => file.readAsStringSync();

  // The saved list couldn't be read (a virus scanner holding it a moment, say). It isn't taken
  // for an empty one, which the next save would write over: nothing is saved until it's read,
  // which is tried again every few seconds. What was added meanwhile stays, after what it holds.
  bool _unread = false;
  Timer? _rereading;
  // The settings were changed since the app started, so a list read late doesn't undo that.
  bool _settingsChanged = false;

  void _read() {
    final String text;
    try {
      text = readList(file);
    } on PathNotFoundException {
      // Nothing saved yet.
      return;
    } on FileSystemException {
      _unread = true;
      _rereading ??= Timer.periodic(const Duration(seconds: 3), (_) => _readAgain());
      return;
    }
    _take(text);
  }

  void _readAgain() {
    var text = '';
    try {
      text = readList(file);
    } on PathNotFoundException {
      // Gone meanwhile: there's nothing to keep.
    } on FileSystemException {
      return;
    }
    _rereading?.cancel();
    _rereading = null;
    _unread = false;
    final added = items;
    items = [];
    if (text.isNotEmpty) _take(text, settings: !_settingsChanged);
    items.addAll(added.where((d) => !items.any((i) => i.id == d.id)));
    for (final d in items) {
      if (d.state == DownloadState.failed && d.retryAt != null && !_retries.containsKey(d.id)) {
        _armRetry(d);
      }
    }
    save();
    pump();
  }

  @visibleForTesting
  void readAgain() => _readAgain();

  // The saved list's items and settings. A list that isn't one (damaged) is kept beside it as
  // .bad, so nothing in it is lost for good, and the downloads start again from an empty one.
  void _take(String text, {bool settings = true}) {
    final Map<String, dynamic> saved;
    try {
      saved = jsonDecode(text) as Map<String, dynamic>;
    } on Object {
      try {
        File('${file.path}.bad').writeAsStringSync(text, flush: true);
      } on FileSystemException {
        // Nowhere to keep it.
      }
      return;
    }
    // One at a time: a damaged item is skipped, and the rest kept.
    try {
      for (final j in (saved['items'] as List? ?? const [])) {
        try {
          items.add(Download.fromJson(j as Map<String, dynamic>));
        } on Object {
          // Left out.
        }
      }
    } on Object {
      // No list of items in it.
    }
    if (!settings) return;
    try {
      final settings = (saved['settings'] as Map? ?? const {}).cast<String, Object?>();
      // Boost, "Downloads at once", the speed limit and smart downloads are no longer choices:
      // older lists' values are dropped as the list is next saved, and the defaults (4 parts, 3
      // at once, no limit) used. Episodes smart downloads saved stay as any download does.
      if (settings['folder'] case final String f) folder = f;
      // One "Mobile data" choice; an older list's "Only on Wi-Fi" maps onto it.
      if (MobileData.values.asNameMap()[settings['mobileData']] case final m?) {
        mobileData = m;
        mobileDataChosen = true;
      } else if (settings['wifiOnly'] case final bool w) {
        mobileData = w ? MobileData.wifi : MobileData.save;
      }
      if (saved['held'] case final String h) held = h;
    } on Object {
      // Damaged settings: the defaults.
    }
  }

  final File file;
  List<Download> items = [];
  // Keep explicit worker counts for callers that tune individual jobs.
  // A limited connection keeps the original four workers.
  bool Function()? fullSpeed;
  int? _boost;
  int get boost => _boost ?? (fullSpeed?.call() == true ? 8 : 4);
  set boost(int value) => _boost = value;
  int atOnce = 3;
  String folder = '';
  // Phones: what Watcher may do on mobile data (MobileData). Downloads wait for Wi-Fi with
  // MobileData.wifi. The phone reports the connection through setNetwork; anywhere else it's
  // never asked, so nothing waits. A phone starts as off Wi-Fi, so nothing queued starts on
  // mobile data before its first report.
  MobileData mobileData = MobileData.wifi;
  // Whether mobileData was saved as such (false: the default, or mapped from "Only on Wi-Fi"),
  // so the player's older "full speed on mobile data" can still be taken in (app.dart).
  bool mobileDataChosen = false;
  bool get wifiOnly => mobileData == MobileData.wifi;
  set wifiOnly(bool on) => mobileData = on ? MobileData.wifi : MobileData.save;
  bool onWifi = !Platform.isAndroid;
  final _jobs = <String, _Job>{};
  // Several players can coexist (mini-player, separate window). Only resume
  // the queue when all have recovered. This is not a user pause.
  final _playbackPressure = <Object>{};
  bool get playbackPriority => _playbackPressure.isNotEmpty;

  void setPlaybackPressure(Object owner, bool pressured) {
    final was = playbackPriority;
    if (pressured) {
      _playbackPressure.add(owner);
    } else {
      _playbackPressure.remove(owner);
    }
    if (was == playbackPriority) return;
    if (playbackPriority) {
      for (final d in active.toList()) {
        // Only interrupt a proven resumable file. Non-range files could
        // restart from zero, and a torrent may share the playing helper task.
        if (d.kind != 'file' || !d.ranges) continue;
        _jobs.remove(d.id)?.stop();
        d
          ..state = DownloadState.queued
          ..speed = 0;
      }
      save();
    }
    pump();
  }

  // Downloads whose job hasn't finished winding down, stopped or not.
  final _unsettled = <String, _Job>{};
  // Copies being added (see _keyOf), so a second tap doesn't add the same one twice.
  final _adding = <String>{};
  int _lastId = 0;
  // Torrent downloads' addresses at the helper, which keeps each film until it's let go.
  final _kept = <String, String>{};
  late final Timer _ticker;
  int _ticks = 0;
  // Connections open to each host, shared by every download.
  final _budget = _Budget();
  // Failed downloads waiting to be tried again by themselves, by their ID.
  final _retries = <String, Timer>{};
  // Why everything was paused when it wasn't the viewer's doing (Android ended the downloads' time
  // in the background), shown on the Downloads page until they're resumed.
  String held = '';
  // The network Android says the device is on, 'none' when there's none (setConnection). On a
  // computer, 'none' once a download failed for no reason the host gave and [reachable] found no
  // network, and 'up' again once it does, so retries aren't used up while a laptop sleeps or its
  // Wi-Fi is down.
  String _connection = '';

  // A computer's check that the network is there at all (app.dart sets it; tests and Android
  // leave it null): true when the service or the download's own host takes a connection.
  Future<bool> Function(Uri? download)? reachable;
  Timer? _probing;
  bool _probeBusy = false;
  Uri? _probeAt;

  // A download failed with no reason from the host: on a computer, the network is looked at, and
  // without one everything waits for it (setConnection), its try given back.
  void _lookAtConnection(Download d) {
    final ask = reachable;
    if (ask == null || Platform.isAndroid || !online) return;
    final at = Uri.tryParse(d.url);
    _probeAt = at != null && at.hasAuthority ? at : _probeAt;
    unawaited(() async {
      bool up;
      try {
        up = await ask(_probeAt);
      } on Object {
        up = true;
      }
      if (up || !online) return;
      setConnection('none');
      _probeUntilBack();
    }());
  }

  // Watcher itself can't reach its service (app.dart's offline): on a computer, the network is
  // looked at, as for a failed download; back in reach, downloads go again.
  void serviceReached(bool reached) {
    if (reachable == null || Platform.isAndroid) return;
    if (reached) {
      _probing?.cancel();
      _probing = null;
      if (!online) setConnection('up');
      return;
    }
    if (!online) return;
    // Only once a download's own host is known to knock on as well: with only Watcher's service
    // to ask, the service being down (or blocked) would stop downloads whose hosts still answer.
    if (_probeAt == null) return;
    final ask = reachable!;
    unawaited(() async {
      bool up;
      try {
        up = await ask(_probeAt);
      } on Object {
        up = true;
      }
      if (up || !online) return;
      setConnection('none');
      _probeUntilBack();
    }());
  }

  // Every 15 seconds until the network answers again.
  void _probeUntilBack() {
    final ask = reachable;
    if (ask == null) return;
    _probing ??= Timer.periodic(const Duration(seconds: 15), (_) async {
      if (_probeBusy) return;
      _probeBusy = true;
      try {
        if (!await ask(_probeAt)) return;
      } on Object {
        return;
      } finally {
        _probeBusy = false;
      }
      _probing?.cancel();
      _probing = null;
      setConnection('up');
    });
  }

  // For the Downloads page, so it isn't built whole every second while films download: [shape]
  // changes when what's listed, or how (a state, an error, the connection), changes; [moved] at
  // every change, the progress included, for the parts of rows that show it.
  final shape = ValueNotifier<int>(0);
  final moved = ValueNotifier<int>(0);
  int _shapeWas = 0;

  int _shapeNow() => Object.hash(
    Object.hashAll([
      for (final d in items)
        Object.hash(d.id, d.state, d.error, d.cause, d.label, d.title, d.file, d.finding),
    ]),
    items.length,
    held,
    online,
    mayDownload,
    vpnMetered,
    folder,
    mobileData,
  );

  @override
  void notifyListeners() {
    final now = _shapeNow();
    if (now != _shapeWas) {
      _shapeWas = now;
      shape.value++;
    }
    moved.value++;
    super.notifyListeners();
  }

  // How long a failed download waits before it's tried again by itself, the first, second and
  // third time. A link that stopped working, a refusal, a full disk or a changed film isn't.
  @visibleForTesting
  static List<Duration> retryDelays = const [
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  // A failed try waits 4, 8, 16 then 32 of these before the next.
  @visibleForTesting
  static Duration retryUnit = const Duration(seconds: 1);

  // How often a download makes sure what its connections wrote is on disk, once for all of them
  // (and HLS and DASH pieces joined into a track's file are claimed). The saved list only ever
  // claims what is, so a film cut off by a crash or a flat battery never has zeros inside it.
  @visibleForTesting
  static Duration syncEvery = const Duration(seconds: 10);

  // The bytes free on the drive of a folder; null when that can't be told.
  @visibleForTesting
  static Future<int?> Function(String folder) freeSpace = room.freeSpace;

  // A torrent no one has sent anything for this long gives its place to what's waiting.
  @visibleForTesting
  static Duration peerlessFor = const Duration(minutes: 10);

  // Whether a link is a debrid service's, which takes only a few connections at once.
  @visibleForTesting
  static bool Function(String url) isDebrid = (url) {
    final uri = Uri.tryParse(url);
    return Hosts.debrid(url) || (uri != null && debridHost(uri));
  };

  Iterable<Download> get active => items.where((d) => d.state == DownloadState.downloading);
  Iterable<Download> get waiting => items.where((d) => d.state == DownloadState.queued);
  // Failed downloads waiting to be tried again by themselves.
  Iterable<Download> get retrying =>
      items.where((d) => d.state == DownloadState.failed && _retries.containsKey(d.id));
  double get speed => active.fold(0.0, (n, d) => n + d.speed);

  // Everything the app can play can be saved. A link opens elsewhere, so there's nothing here.
  static bool canSave(s.Stream stream) => stream.playsHere;

  // The sound languages to keep when a stream offers several, most wanted first ("hin,eng"),
  // for a title by its slug (sound_order.dart).
  String Function(String slug) soundFor = (_) => '';

  // Told what each host said when a download asked it, for the hosts' memory (hosts.dart).
  void Function(String url, HostAnswer a)? heard;
  // Told when a download finishes (a phone shows it to gallery and file apps).
  void Function(Download d)? finished;
  // How many peers are sending a torrent download now, asked of the torrent helper by the film
  // address it gave; null when it can't say.
  Future<int?> Function(String address)? peersOf;
  // For the subtitles saved with each film (set up in app.dart): the subtitles on offer for a
  // download's title or episode, asked of the service (null when it couldn't be asked); the
  // language the viewer reads subtitles in, for a title by its slug; and a subtitle's file,
  // fetched as the player fetches one (a path on this device, or a web address), or null.
  Future<List<s.Subtitle>?> Function(Download d)? subtitlesOf;
  String Function(String slug) subtitleLanguage = (_) => 'eng';
  Future<String?> Function(s.Subtitle x)? subtitleFile;
  // Which pictures of an HLS or DASH stream this device decodes smoothly, so the one saved is the
  // sharpest of those; null where every one does (a computer).
  Future<Fits?> Function() fits = _decodes;

  static Future<Fits?> _decodes() async {
    final chips = await Decoders.load();
    if (chips == null) return null;
    return ({String? codec, int? height, bool tenBit = false}) =>
        decodesSmoothly(chips.hardware, codec: codec, height: height, tenBit: tenBit);
  }

  // A torrent that goes quiet is waited for however long it takes; any other download, or a
  // torrent that fails some other way, gives up after a few tries.
  @visibleForTesting
  static bool keepsWaiting(String kind, Object error) =>
      kind == 'torrent' && error is TimeoutException;

  // Whether films can be written to [folder]: it's made if it isn't there, and a file written
  // and removed again.
  static Future<bool> canWrite(String folder) async {
    try {
      await Directory(folder).create(recursive: true);
      final test = File(
        '$folder${Platform.pathSeparator}.watcher-${DateTime.now().microsecondsSinceEpoch}',
      );
      await test.writeAsString('');
      await test.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<String> get place async => folder.isNotEmpty ? folder : await _ownPlace();

  // Watcher's own downloads folder, where films go until another is chosen.
  static Future<String> _ownPlace() async {
    // A phone keeps films in the app's own storage, which needs no permission and goes with
    // the app if it's removed.
    final base = Platform.isAndroid
        ? await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory()
        : await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    return '${base.path}${Platform.pathSeparator}Watcher';
  }

  // Whether a file is in a phone's own storage for Watcher, where no other app reaches it (from
  // Android 11) and gallery apps don't look: kept there once its download is removed, nothing
  // could play it or delete it. Wherever it was saved, not where downloads go now.
  static Future<bool> inOwnStorage(String path) async {
    if (!Platform.isAndroid) return false;
    try {
      final own = [await getExternalStorageDirectory(), await getApplicationDocumentsDirectory()];
      return own.any((dir) => dir != null && path.startsWith('${dir.path}/'));
    } on Object {
      return false;
    }
  }

  bool get mayDownload => !wifiOnly || onWifi;

  // False while the device has no connection at all: nothing starts, and nothing uses up a try.
  bool get online => _connection != 'none';

  // True while a VPN that says it's metered hides whether Wi-Fi is under it (Android says), so
  // "Only on Wi-Fi" can't tell it's on Wi-Fi and says the VPN is why it waits.
  bool vpnMetered = false;

  void setVpnMetered(bool on) {
    if (on == vpnMetered) return;
    vpnMetered = on;
    notifyListeners();
  }

  // A download that failed this soon before the connection went is taken to have failed for that.
  static const _droppedWithin = Duration(minutes: 1);

  // A full disk or a locked file leaves the list in memory: downloads carry on regardless, and
  // the write is tried again by itself (SaveLater). Written a moment after a change, away from
  // the screen's thread (made in a thread of its own when the list is long), once however many
  // changes came meanwhile; at once as the app goes to the background (main.dart, as every
  // SaveLater is) and as it closes ([flushList]).
  void save() {
    if (!_unread) _list.soon();
  }

  late final _list = SaveLater(
    file,
    _listData,
    restart: false,
    // A long list, or one with many parts, is made into text in a thread of its own.
    size: () => items.length >= 30 ? _largeList : items.fold(0, (n, d) => n + d.parts.length),
    large: _largeList,
  );
  static const _largeList = 400;

  // As the app closes: whatever is waiting is written now.
  void flushList() => _list.flushNow();

  @visibleForTesting
  Future<void> flushListSoon() => _list.flush();

  Map<String, Object?> _listData() => {
    'items': items.map((d) => d.toJson()).toList(),
    'settings': {'folder': folder, 'mobileData': mobileData.name},
    'held': held,
  };

  // The progress saved every few seconds, the same way, only when some download moved on.
  int? _progressMark;

  void _saveProgress() {
    if (_unread) return;
    final mark = Object.hash(items.length, Object.hashAll([for (final d in items) d.received]));
    if (mark == _progressMark) return;
    _progressMark = mark;
    _list.soon();
  }

  void setSettings({String? folder, MobileData? mobileData}) {
    if (folder != null && folder != this.folder) {
      final was = this.folder;
      this.folder = folder;
      _repointing = _repoint(was);
    }
    if (mobileData != null) {
      this.mobileData = mobileData;
      mobileDataChosen = true;
    }
    _settingsChanged = true;
    _hold();
    save();
    notifyListeners();
    pump();
  }

  // Downloads that haven't started have nothing on disk yet: when the download folder changes,
  // they go to the new one (in the same show and season folders) rather than fill the old drive.
  // A job about to start waits for this before it looks at where it saves ([_run]).
  Future<void> _repointing = Future<void>.value();

  Future<void> _repoint(String was) async {
    await _repointing;
    final String from, to;
    try {
      from = was.isNotEmpty ? was : await _ownPlace();
      to = await place;
    } on Object {
      return;
    }
    final sep = Platform.pathSeparator;
    final root = from.endsWith(sep) ? from : '$from$sep';
    if (from == to || to.startsWith(root)) return;
    var moved = false;
    for (final d in items.toList()) {
      if (d.state == DownloadState.done || !nothingSaved(d) || !d.file.startsWith(root)) continue;
      if (_unsettled[d.id]?.begun ?? false) continue;
      if (File('${d.file}.part').existsSync() || Directory(d.piecesFolder).existsSync()) continue;
      final rest = d.file.substring(root.length);
      final ending = RegExp(r'\.[a-z0-9]+$').firstMatch(rest)?[0] ?? '';
      final base = '$to$sep${rest.substring(0, rest.length - ending.length)}';
      var path = '$base$ending';
      for (var n = 2; _taken(path, d); n++) {
        path = '$base ($n)$ending';
      }
      final left = File(d.file).parent;
      d.file = path;
      moved = true;
      // The show and season folders made for it when it was added, when that leaves them empty.
      if (d.ep == null) continue;
      var folder = left;
      for (var up = 0; up < 2 && folder.path.startsWith(root); up++) {
        try {
          await folder.delete();
        } on FileSystemException {
          break;
        }
        folder = folder.parent;
      }
    }
    if (moved) {
      save();
      notifyListeners();
    }
  }

  // The phone's connection changed. Off Wi-Fi, what's downloading goes back to waiting.
  void setNetwork(bool wifi) {
    if (wifi == onWifi) return;
    onWifi = wifi;
    _hold();
    save();
    pump();
  }

  // The device's network changed ('none' when there's none). Without one, what was downloading
  // goes back to waiting, and so do those waiting to be tried again by themselves and any that
  // failed as the connection went, which get that try back: tries aren't used up while there's
  // nothing to try with. They all start as soon as there's a connection again.
  void setConnection(String key) {
    final was = online;
    _connection = key;
    if (online == was) return;
    if (!online) {
      final lately = DateTime.now().millisecondsSinceEpoch - _droppedWithin.inMilliseconds;
      for (final d in items) {
        if (d.state == DownloadState.downloading) {
          _pauseTorrent(d);
          _jobs.remove(d.id)?.stop();
        } else if (d.state != DownloadState.failed || d.cause.isNotEmpty || held.isNotEmpty) {
          continue;
        } else if (d._failedAt >= lately) {
          d._again = max(0, d._again - 1);
        } else if (!_retries.containsKey(d.id)) {
          continue;
        }
        _noRetry(d);
        d
          ..state = DownloadState.queued
          ..speed = 0
          ..error = '';
      }
      save();
    }
    pump();
  }

  void _hold() {
    if (mayDownload) return;
    for (final d in active.toList()) {
      _pauseTorrent(d);
      _jobs.remove(d.id)?.stop();
      d
        ..state = DownloadState.queued
        ..speed = 0;
    }
  }

  // The finished copy of a title or episode on this device, if there is one.
  Download? copyOf(String saveAs) {
    for (final d in items) {
      if (d.saveAs == saveAs && d.state == DownloadState.done && File(d.file).existsSync()) {
        return d;
      }
    }
    return null;
  }

  // The download of a title or episode that's here, on its way, waiting or paused, if there is
  // one. A title or episode is downloaded once, whatever quality or source the copy came from.
  // A failed one, or a finished one whose file has gone, doesn't count.
  Download? entryFor(String saveAs) {
    for (final d in items) {
      if (d.saveAs != saveAs || d.state == DownloadState.failed) continue;
      if (d.state == DownloadState.done && !File(d.file).existsSync()) continue;
      return d;
    }
    return null;
  }

  // A season pack is one torrent for every episode, told apart by the file inside it, so a copy
  // is its address, its file and its episode together.
  static String _keyOf(String url, int? fileIdx, String? ep) =>
      '$url\n${fileIdx ?? ''}\n${ep ?? ''}';

  bool has(s.Stream stream, {String? ep}) {
    final key = _keyOf(stream.url, stream.fileIdx, ep);
    return _adding.contains(key) ||
        items.any((d) => _keyOf(d.url, d.fileIdx, d.ep) == key && d.state != DownloadState.failed);
  }

  // Whether it was added: not when the title or episode is already in Downloads.
  Future<bool> add({
    required String slug,
    required String title,
    required s.Stream stream,
    String? ep,
    int? year,
    // How many seasons the series has: one folder for a single season, a folder for each when
    // there are more.
    int? seasons,
  }) async {
    final saveAs = ep == null ? slug : '$slug/$ep';
    bool taken() => has(stream, ep: ep) || _adding.contains(saveAs) || entryFor(saveAs) != null;
    if (taken()) return false;
    final key = _keyOf(stream.url, stream.fileIdx, ep);
    // A failed download of the same title or episode, or a finished one whose file has gone,
    // makes way for this one (the same copy keeps its name), rather than sitting beside it.
    for (final old in items.where((d) => d.saveAs == saveAs).toList()) {
      await remove(old);
    }
    if (taken()) return false;
    const clean = safeName;
    // A long title is cut short before its episode or year, which stay.
    final name = [
      clean(title, most: 100),
      if (ep != null)
        () {
          final [season, episode] = ep.split(':');
          return 'S${season.padLeft(2, '0')}E${episode.padLeft(2, '0')}';
        }()
      else if (year != null)
        '($year)',
    ].join(' ');
    final hint = (stream.filename ?? Uri.tryParse(stream.url)?.path ?? '').toLowerCase();
    final found = RegExp(r'\.([a-z0-9]{2,4})$').firstMatch(hint)?[1];
    final type = found != null && _videoTypes.contains(found) ? found : 'mkv';
    _adding
      ..add(key)
      ..add(saveAs);
    final sep = Platform.pathSeparator;
    String into;
    try {
      into = await place;
      // A series keeps its episodes together: Show/Season 2/Show S02E05.mkv, or Show/... when
      // it has one season.
      if (ep != null) {
        into = '$into$sep${clean(title)}';
        if ((seasons ?? 1) > 1) into = '$into${sep}Season ${ep.split(':').first}';
        await Directory(into).create(recursive: true);
      }
    } on Object catch (e) {
      throw DownloadProblem(_cantWrite(e));
    } finally {
      _adding
        ..remove(key)
        ..remove(saveAs);
    }
    final base = clean(name);
    var path = '$into$sep$base.$type';
    for (var n = 2; _taken(path); n++) {
      path = '$into$sep$base ($n).$type';
    }
    // By the clock, and never the same twice, even for a season added in one go.
    _lastId = max(_lastId + 1, DateTime.now().microsecondsSinceEpoch);
    items.add(
      Download(
        id: '$_lastId',
        slug: slug,
        title: title,
        label: [if (ep != null) s.episodeLabel(ep), stream.name].join(', '),
        url: stream.url,
        kind: stream.kind,
        file: path,
        ep: ep,
        headers: stream.headers,
        fileIdx: stream.fileIdx,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    save();
    notifyListeners();
    pump();
    return true;
  }

  // Looks up the copy of a queued episode as it comes to start: one in the same quality as the
  // one chosen for its series or season, that answers (save_best.dart's findCopyLike, set in
  // app.dart). Null when there's none.
  Future<s.Stream?> Function(Download d, s.Stream like)? copyFinder;

  // How many times each series' episodes were removed together, so episodes being queued for it
  // at that moment don't come after all.
  final _removals = <String, int>{};

  // A season or a whole series, every episode in the list at once as waiting, with nothing asked
  // of the network: each one's copy is looked up only when it's next to start (copyFinder), in
  // the quality of [like]. With [first], the first episode takes that copy as it is (the one
  // chosen). Episodes already here or on their way are left as they are; a failed one makes
  // way. Says how many were added.
  Future<int> addEpisodes({
    required String slug,
    required String title,
    required s.Stream like,
    required List<String> eps,
    s.Stream? first,
    int? year,
    int? seasons,
  }) async {
    final removedBefore = _removals[slug] ?? 0;
    final String root;
    try {
      root = await place;
    } on Object catch (e) {
      throw DownloadProblem(_cantWrite(e));
    }
    // Removed while this was starting: nothing comes.
    if ((_removals[slug] ?? 0) != removedBefore) return 0;
    final sep = Platform.pathSeparator;
    final likeRaw = Map<String, dynamic>.of(like.raw);
    var added = 0;
    for (final (i, ep) in eps.indexed) {
      final saveAs = '$slug/$ep';
      if (_adding.contains(saveAs) || entryFor(saveAs) != null) continue;
      // A failed one goes first, files and all, so its deleting can't catch the new one's.
      final old = items.where((d) => d.saveAs == saveAs).toList();
      if (old.isNotEmpty) {
        _adding.add(saveAs);
        try {
          for (final d in old) {
            await remove(d);
          }
        } finally {
          _adding.remove(saveAs);
        }
        if ((_removals[slug] ?? 0) != removedBefore) break;
        if (entryFor(saveAs) != null) continue;
      }
      final own = i == 0 ? first : null;
      var into = '$root$sep${safeName(title)}';
      if ((seasons ?? 1) > 1) into = '$into${sep}Season ${ep.split(':').first}';
      final base = safeName('${safeName(title, most: 100)} ${_episodeTag(ep)}');
      final type = _typeOf(own ?? like);
      var path = '$into$sep$base.$type';
      for (var n = 2; _taken(path); n++) {
        path = '$into$sep$base ($n).$type';
      }
      _lastId = max(_lastId + 1, DateTime.now().microsecondsSinceEpoch);
      items.add(
        Download(
          id: '$_lastId',
          slug: slug,
          title: title,
          label: [s.episodeLabel(ep), (own ?? like).name].join(', '),
          url: own?.url ?? '',
          kind: own?.kind ?? like.kind,
          file: path,
          ep: ep,
          headers: own?.headers ?? const {},
          fileIdx: own?.fileIdx,
          addedAt: DateTime.now().millisecondsSinceEpoch,
        )..like = likeRaw,
      );
      added++;
    }
    if (added > 0) {
      save();
      notifyListeners();
      pump();
    }
    return added;
  }

  static String _episodeTag(String ep) {
    final [season, episode] = ep.split(':');
    return 'S${season.padLeft(2, '0')}E${episode.padLeft(2, '0')}';
  }

  // The file ending a copy is saved with: its own, when it says one, else .mkv.
  static String _typeOf(s.Stream stream) {
    final hint = (stream.filename ?? Uri.tryParse(stream.url)?.path ?? '').toLowerCase();
    final found = RegExp(r'\.([a-z0-9]{2,4})$').firstMatch(hint)?[1];
    return found != null && _videoTypes.contains(found) ? found : 'mkv';
  }

  // A queued episode's copy, found: it's downloaded from there, under its name with the copy's
  // own ending (nothing of it is written yet).
  void _found(Download d, s.Stream copy) {
    d
      ..url = copy.url
      ..kind = copy.kind
      ..headers = copy.headers
      ..fileIdx = copy.fileIdx
      ..label = [if (d.ep != null) s.episodeLabel(d.ep!), copy.name].join(', ');
    final type = _typeOf(copy);
    final named = d.file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '.$type');
    if (named != d.file && !_taken(named, d)) d.file = named;
    save();
  }

  // A series' episodes (or any downloads) removed at once: one save and one redraw, not one for
  // each, and none of them looked up or started after. [deleteFile] says, for each, whether its
  // files go (all by default).
  Future<void> removeAll(List<Download> going, {bool Function(Download d)? deleteFile}) async {
    final running = <Download, _Job>{};
    for (final d in going) {
      _jobs.remove(d.id)?.stop();
      _noRetry(d);
      if (_unsettled[d.id] case final job?) running[d] = job..stop();
      _letGo(d);
      items.remove(d);
      if (d.ep != null) _removals[d.slug] = (_removals[d.slug] ?? 0) + 1;
    }
    save();
    notifyListeners();
    pump();
    await Future.wait([
      for (final d in going)
        if (deleteFile?.call(d) ?? true) _deleteOnceLetGo(d, running[d]),
    ]);
  }

  // Windows won't delete a file that's still open, so a running job lets go of its files first.
  // One stuck (a host that won't let go) is given a few seconds, then its files are tried anyway,
  // and again as soon as it lets go, so a part of many gigabytes is never left behind. A file or
  // folder a download in the list uses now (one added again under the same name) stays.
  Future<void> _deleteOnceLetGo(Download d, _Job? running) async {
    if (running == null) return deleteFiles(d, keep: _inUse);
    final settled = running.settled.future;
    final let = await settled
        .then((_) => true)
        .timeout(const Duration(seconds: 10), onTimeout: () => false);
    await deleteFiles(d, keep: _inUse);
    if (!let) unawaited(settled.then((_) => deleteFiles(d, keep: _inUse)));
  }

  // A file or folder a download in the list writes or keeps.
  bool _inUse(String path) => items.any(
    (x) =>
        x.file == path ||
        '${x.file}.part' == path ||
        x.audio == path ||
        x.piecesFolder == path ||
        x.subtitles.any((t) => t.path == path),
  );

  // Puts a finished film in place under its name, with its sound beside it when that's apart.
  // A name can be held by a file Watcher can't see, so it looked free: one Watcher saved in a
  // shared folder (Download/) before it was installed again, which Android then keeps from it.
  // Then the next free "(2)" name is taken, for both, and the download follows it.
  Future<void> _putInPlace(Download d, File film, [File? sound]) async {
    final base = d.file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '');
    final filmEnd = d.file.substring(base.length);
    final audio = d.audio;
    final soundEnd = audio != null && audio.startsWith(base) ? audio.substring(base.length) : null;
    // "Film (2)" goes on as "Film (3)"; a year in brackets is part of the name.
    final plain = base.replaceFirst(RegExp(r' \(\d{1,3}\)$'), '');
    var at = film;
    FileSystemException? first;
    for (var n = 1; n <= 20; n++) {
      final to = n == 1 ? base : '$plain ($n)';
      if (n > 1 && to == base) continue;
      // Never over a file that's there (one that came since the download was added, under its
      // own name too: a rename would replace it without a word).
      if (at.path != '$to$filmEnd' && _taken('$to$filmEnd', d) ||
          soundEnd != null && _taken('$to$soundEnd', d)) {
        continue;
      }
      // Without a name of its own for the sound, there's nothing else to try.
      if (sound != null && soundEnd == null && _taken(audio!, d)) {
        throw FileSystemException('The sound’s name is taken', audio);
      }
      try {
        if (at.path != '$to$filmEnd') at = await at.rename('$to$filmEnd');
        d.file = at.path;
        if (sound != null) {
          final into = soundEnd == null ? audio! : '$to$soundEnd';
          await sound.rename(into);
          d.audio = into;
        }
        return;
      } on FileSystemException catch (e) {
        first ??= e;
        // Without a name of its own for the sound, there's nothing else to try.
        if (sound != null && soundEnd == null && at.path == d.file) break;
      }
    }
    throw first ?? const FileSystemException('The film couldn’t be put in place');
  }

  // A name another download will write, or a file already there (one kept after its download
  // was removed, or anyone else's).
  bool _taken(String path, [Download? mine]) =>
      items.any((d) => d != mine && (d.file == path || d.audio == path)) || File(path).existsSync();

  void pump() {
    if (!mayDownload || !online || playbackPriority) {
      notifyListeners();
      return;
    }
    for (final d in waiting.toList()) {
      if (active.length >= atOnce) break;
      // Paused and resumed quickly, the old job may still be writing: the new one waits for it,
      // and starts when it settles.
      if (_unsettled.containsKey(d.id)) continue;
      d.state = DownloadState.downloading;
      d.error = '';
      final job = _Job(d);
      _jobs[d.id] = job;
      unawaited(_run(job));
    }
    notifyListeners();
  }

  void pause(Download d) {
    _pauseTorrent(d);
    _jobs.remove(d.id)?.stop();
    _noRetry(d);
    if (d.state != DownloadState.done) d.state = DownloadState.paused;
    d.speed = 0;
    save();
    pump();
  }

  // A torrent download stopping for now (paused, held, waiting for Wi-Fi): the helper stops
  // fetching and sharing it too, keeping what it has, until it's opened again.
  void _pauseTorrent(Download d) {
    final address = d.kind == 'torrent' ? _kept[d.id] : null;
    if (address == null) return;
    unawaited(Torrents.shared.then((h) => h?.pause(address)).then((_) {}, onError: (Object _) {}));
  }

  void resume(Download d) {
    if (d.state == DownloadState.done) return;
    _requeue(d);
    save();
    pump();
  }

  // Back in the queue, tried afresh.
  void _requeue(Download d) {
    _noRetry(d);
    d
      ..state = DownloadState.queued
      .._again = 0;
    held = '';
  }

  // Everything stops, with the reason shown, until the viewer resumes it: Android ended the
  // downloads' time in the background (six hours a day from Android 15), so carrying on unseen
  // would only be stopped by Android a little later. A failed download waiting to be tried again
  // is paused too, so nothing starts again by itself.
  void holdFor(String reason) {
    for (final d in items) {
      final retrying = d.state == DownloadState.failed && d.retryAt != null;
      if (d.state == DownloadState.downloading || d.state == DownloadState.queued || retrying) {
        _pauseTorrent(d);
        _jobs.remove(d.id)?.stop();
        _noRetry(d);
        d
          ..state = DownloadState.paused
          ..speed = 0;
      }
    }
    held = reason;
    save();
    notifyListeners();
  }

  void pauseAll() {
    for (final d in [...items]) {
      if (d.state == DownloadState.downloading || d.state == DownloadState.queued) pause(d);
    }
  }

  void resumeAll() {
    for (final d in items) {
      if (d.state == DownloadState.paused || d.state == DownloadState.failed) _requeue(d);
    }
    held = '';
    save();
    pump();
  }

  // Earlier in the queue goes first.
  void move(Download d, int by) {
    final at = items.indexOf(d);
    final to = (at + by).clamp(0, items.length - 1);
    if (at == to) return;
    items
      ..removeAt(at)
      ..insert(to, d);
    save();
    notifyListeners();
  }

  Future<void> remove(Download d, {bool deleteFile = true}) async {
    _jobs.remove(d.id)?.stop();
    _noRetry(d);
    // A job paused a moment ago may still be winding down too.
    final running = _unsettled[d.id]?..stop();
    _letGo(d);
    items.remove(d);
    save();
    notifyListeners();
    pump();
    if (!deleteFile) return;
    await _deleteOnceLetGo(d, running);
  }

  // Nothing of it is here yet: removing it loses nothing, so it's asked about by Undo, not first.
  static bool nothingSaved(Download d) =>
      d.state != DownloadState.done && d.received == 0 && d.piecesDone == 0;

  // Undo of a removal (once [remove] has finished): back in the list where it was, to start
  // again from the beginning.
  void putBack(Download d, int at) => putBackAll({d: at});

  // The same for several at once ([at] says where each was), with one save and one redraw.
  void putBackAll(Map<Download, int> at) {
    final back = at.entries.where((e) => !items.contains(e.key)).toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    if (back.isEmpty) return;
    for (final MapEntry(key: d, value: place) in back) {
      d
        ..parts = []
        ..received = 0
        ..piecesDone = 0
        ..speed = 0;
      if (d.state == DownloadState.downloading) d.state = DownloadState.queued;
      items.insert(place.clamp(0, items.length), d);
    }
    save();
    notifyListeners();
    pump();
  }

  // Finished downloads of what's been watched to its end ([finished] says, by the title's or
  // episode's key), for "Delete watched downloads".
  List<Download> watched(bool Function(String saveAs) finished) => [
    for (final d in items)
      if (d.state == DownloadState.done && finished(d.saveAs)) d,
  ];

  // The finished downloads saved under [from] move to the same place under [to] (the download
  // folder changed), with their sound and subtitles. A move between drives copies, then deletes.
  // Those that can't move (a file in use, no room) stay where they are. Says how many moved.
  Future<int> moveAll(String from, String to) async {
    final sep = Platform.pathSeparator;
    final root = from.endsWith(sep) ? from : '$from$sep';
    if (from == to || to.startsWith(root)) return 0;
    var moved = 0;
    for (final d in items.toList()) {
      if (d.state != DownloadState.done || !d.file.startsWith(root)) continue;
      String there(String path) => '$to$sep${path.substring(root.length)}';
      final files = [
        d.file,
        ?d.audio,
        for (final x in d.subtitles) x.path,
      ].where((p) => p.startsWith(root) && File(p).existsSync()).toList();
      final done = <String, String>{};
      try {
        for (final p in files) {
          final target = there(p);
          if (File(target).existsSync()) throw FileSystemException('Taken', target);
          await File(target).parent.create(recursive: true);
          try {
            await _moveFile(File(p), target);
          } on Object {
            // A copy cut short leaves no half file behind.
            if (File(p).existsSync()) await _deleteQuietly(target);
            rethrow;
          }
          done[p] = target;
        }
      } on Object {
        // Put back what moved: the download stays whole where it was.
        for (final MapEntry(key: p, value: target) in done.entries) {
          try {
            await _moveFile(File(target), p);
          } on Object {
            // Left where it got to.
          }
        }
        continue;
      }
      if (!items.contains(d)) continue;
      String follow(String p) => done[p] ?? p;
      d
        ..file = follow(d.file)
        ..audio = d.audio == null ? null : follow(d.audio!)
        ..subtitles = [
          for (final x in d.subtitles)
            SavedSubtitle(lang: x.lang, path: follow(x.path), label: x.label),
        ];
      moved++;
      // The show and season folders it leaves, when empty.
      if (d.ep != null) {
        var folder = Directory(files.first.substring(0, files.first.lastIndexOf(sep)));
        for (var up = 0; up < 2 && folder.path.startsWith(root); up++) {
          try {
            await folder.delete();
          } on FileSystemException {
            break;
          }
          folder = folder.parent;
        }
      }
    }
    if (moved > 0) {
      save();
      notifyListeners();
    }
    return moved;
  }

  static Future<void> _moveFile(File file, String to) async {
    try {
      await file.rename(to);
    } on FileSystemException {
      // Another drive: copied, then the old one deleted.
      await file.copy(to);
      await file.delete();
    }
  }

  // Tells the torrent helper a download no longer needs its film, so it can delete it.
  void _letGo(Download d) {
    final at = _kept.remove(d.id);
    if (at != null) unawaited(Torrents.shared.then((t) => t?.close(at)));
  }

  // Everything one download put on disk: the film, its sound and any unfinished parts, but what
  // [keep] says to leave. A file held a moment (a virus scanner looking at it as it closed) is
  // tried a few times.
  static Future<void> deleteFiles(Download d, {bool Function(String path)? keep}) async {
    for (final path in [d.file, '${d.file}.part', ?d.audio, for (final x in d.subtitles) x.path]) {
      if (!(keep?.call(path) ?? false)) await _deleteHeld(File(path));
    }
    if (!(keep?.call(d.piecesFolder) ?? false)) await _deleteHeld(Directory(d.piecesFolder));
    await _leaveShow(d);
  }

  // Uninstalling (Windows): what the downloads in the list at [list] left. Unfinished parts go,
  // as nothing can finish them now. Finished films, with their sound and subtitles, go only when
  // the viewer said so ([films]), and only from Watcher's own folder ([own]): a folder the viewer
  // chose is never touched.
  static Future<void> removeOnUninstall(File list, {String? own, required bool films}) async {
    final List<Object?> saved;
    try {
      saved = (jsonDecode(await list.readAsString()) as Map)['items'] as List? ?? const [];
    } on Object {
      // Nothing was downloaded, or the list can't be read: everything stays where it is.
      return;
    }
    final sep = Platform.pathSeparator;
    final root = own == null ? null : (own.endsWith(sep) ? own : '$own$sep').toLowerCase();
    bool ours(String path) => root != null && path.toLowerCase().startsWith(root);
    for (final j in saved) {
      final Download d;
      try {
        d = Download.fromJson(j as Map<String, dynamic>);
      } on Object {
        continue;
      }
      if (films && ours(d.file)) {
        await deleteFiles(d);
        continue;
      }
      await _deleteHeld(File('${d.file}.part'));
      if (d.state != DownloadState.done) await _deleteHeld(Directory(d.piecesFolder));
    }
  }

  static Future<void> _deleteHeld(FileSystemEntity e) async {
    for (var tries = 1; ; tries++) {
      try {
        await (e is Directory ? e.delete(recursive: true) : e.delete());
        return;
      } on FileSystemException {
        // Gone already, or held: a held one is tried again a few times.
        if (tries >= 5 || !await e.exists()) return;
      }
      await Future<void>.delayed(Duration(milliseconds: 200 * tries));
    }
  }

  static Future<void> _leaveShow(Download d) async {
    // An episode's season and show folders go with their last episode. Only empty ones are
    // removed, so nothing else in them is ever touched.
    if (d.ep != null) {
      var folder = File(d.file).parent;
      for (var up = 0; up < 2; up++) {
        try {
          await folder.delete();
        } on FileSystemException {
          break;
        }
        if (!folder.path.split(Platform.pathSeparator).last.startsWith('Season ')) break;
        folder = folder.parent;
      }
    }
  }

  void _tick() {
    if (active.isEmpty) return;
    for (final d in active) {
      // What's counted can go down (a part fetched again from its start), never the speed below 0.
      d.speed = d.speed * 0.6 + max(0, d.received - d._seen) * 0.4;
      d._seen = d.received;
      d._slow = d.speed < _hardlyMoving ? d._slow + 1 : 0;
    }
    // A torrent download's peers, asked of the helper every few seconds.
    final ask = peersOf;
    if (ask != null && _ticks % 5 == 0) {
      for (final d in active.where((d) => d.kind == 'torrent')) {
        final at = _kept[d.id];
        if (at == null) continue;
        unawaited(
          ask(at).then((n) {
            if (n != null) d.peers = n;
          }),
        );
      }
    }
    // A torrent no one has sent anything for minutes gives its place to what's waiting and goes
    // behind it. The helper keeps the torrent meanwhile, so nothing it has is lost.
    for (final d in active.toList()) {
      if (d.kind == 'torrent' &&
          d._slow >= peerlessFor.inSeconds &&
          (d.peers ?? 0) == 0 &&
          waiting.any((w) => !_unsettled.containsKey(w.id))) {
        _giveWay(d);
      }
    }
    // The progress, every few seconds, away from the screen's thread and only when it changed.
    if (++_ticks % 5 == 0) {
      _saveProgress();
      for (final job in _jobs.values) {
        for (final (span, note) in job.tracks) {
          note.soon(jsonEncode(span.toJson()));
        }
      }
    }
    notifyListeners();
  }

  @visibleForTesting
  void tick() => _tick();

  void _giveWay(Download d) {
    _jobs.remove(d.id)?.stop();
    d
      ..state = DownloadState.queued
      ..speed = 0;
    items.remove(d);
    items.insert(items.lastIndexWhere((i) => i.state == DownloadState.queued) + 1, d);
    save();
    pump();
  }

  Future<void> _run(_Job job) async {
    final d = job.item;
    d._seen = d.received;
    d
      .._slow = 0
      ..peers = null;
    _unsettled[d.id] = job;
    final had = d.received;
    try {
      // The download folder changed a moment ago: this may save to the new one.
      await _repointing;
      job.begun = true;
      if (job.stopped) throw _Stopped();
      // An episode queued with its season or series: its copy is looked up now.
      if (d.url.isEmpty) {
        final finder = copyFinder, like = d.like;
        if (finder == null || like == null) throw _NoCopy();
        d.finding = true;
        notifyListeners();
        final s.Stream? copy;
        try {
          copy = await finder(d, s.Stream(like));
        } finally {
          d.finding = false;
        }
        if (job.stopped || !items.contains(d)) throw _Stopped();
        // None answered with no connection: it waits for one, as any other download does.
        if (copy == null) throw online ? _NoCopy() : const SocketException('No connection');
        _found(d, copy);
      }
      var address = d.url;
      if (d.kind == 'torrent') {
        // Kept by the helper through any film played meanwhile, until the download lets go.
        // A torrent that can't be had (not approved, no film in it, gone from its site) fails for
        // good; one whose description was slow to come, or a helper that didn't start, is tried
        // again as any passing trouble is.
        final helper = await Torrents.shared;
        if (helper == null) throw const SocketException('The torrent helper didn’t start');
        final o = await helper.tryOpen(d.url, file: d.fileIdx, keep: true);
        address = o.address ?? (o.lasting ? throw _Gone() : throw const SocketException('slow'));
        _kept[d.id] = address;
        if (job.stopped) throw _Stopped();
      }
      await File(d.file).parent.create(recursive: true);
      if (job.stopped) throw _Stopped();
      if (d.inPieces) {
        // Once this returns the film is in place, even if it was paused or held in its last
        // step: marked paused, a resume would fetch it all again over the finished file.
        await _runPieces(job, address);
        d
          ..state = DownloadState.done
          ..total = d.received
          ..speed = 0;
        return;
      }
      final part = File('${d.file}.part');
      if (d.parts.isEmpty || !await part.exists()) {
        final planned = await _plan(job, address, part);
        d._unflushed.clear();
        d
          ..parts = planned.parts
          ..total = planned.total
          ..ranges = planned.ranges
          ..tag = planned.tag
          ..tagAt = planned.tagAt
          ..stamp = planned.stamp
          ..received = 0;
      }
      final span = _Span(
        d.parts,
        total: d.total,
        ranges: d.ranges,
        tag: d.tag,
        tagAt: d.tagAt,
        stamp: d.stamp,
        unflushed: d._unflushed,
      );
      // Only what the parts say is written counts: anything that arrived after the list was
      // last saved (the app closed mid-write) is fetched again. A host that sends no parts sends
      // the film again from its start, so nothing of it counts yet.
      if (d.ranges) {
        d._seen = d.received = d.parts.fold(0, (n, p) => n + p[2]);
      } else {
        d._unflushed.clear();
        for (final p in d.parts) {
          p[2] = 0;
        }
        d._seen = d.received = 0;
      }
      await _fetchAll(job, address, part, span);
      if (job.stopped) return;
      if (!d.ranges) d.total = span.total;
      // Every part whole before the film is put in place.
      if (!span.whole) throw const HttpException('A part is missing');
      await _sync(part);
      await _putInPlace(d, part);
      d
        ..state = DownloadState.done
        ..received = d.total = max(d.total, d.received)
        ..speed = 0;
    } on Object catch (e) {
      // A stopped job's last error is no news: it was paused or removed on purpose.
      if (job.stopped) return;
      d.state = DownloadState.failed;
      d.cause = switch (e) {
        _Gone() => 'link',
        _Refused() => 'refused',
        _NoRoom() => 'disk',
        _NoCopy() => 'none',
        FileSystemException() => 'disk',
        _Changed() => 'changed',
        _ => '',
      };
      d.error = switch (e) {
        _Gone() => 'The link stopped working. Remove this and choose the stream again.',
        _Refused(:final message) => message,
        _NoCopy() => 'No copy in the quality chosen answered. Try again later, or remove it.',
        _NoRoom(:final needed, :final free) =>
          'Needs about ${bytes(needed)}, ${bytes(free)} free. Free up some room, then try again.',
        // A full disk or a folder that went (a drive taken out) isn't the host's doing, and
        // trying again wouldn't help.
        FileSystemException() => _cantWrite(e),
        _Changed() => 'The film changed on the host since this started. Resume starts it again from the beginning.',
        _Busy() => 'The host is busy. Try again later.',
        _ => 'The host stopped answering. Try again later.',
      };
      if (e is _Changed && !d.inPieces) {
        // What's here is of the old film: it's fetched again from its start.
        d._unflushed.clear();
        d
          ..parts = []
          ..received = 0;
      }
      d._failedAt = DateTime.now().millisecondsSinceEpoch;
      // One that moved on before failing has its tries again from the start.
      if (d.received - had >= _gather) d._again = 0;
      if (d.cause.isEmpty && !online) {
        // The connection went: it waits for one, using up no try.
        d
          ..state = DownloadState.queued
          ..error = '';
      } else if (d.cause.isEmpty) {
        _tryLater(d);
        _lookAtConnection(d);
      }
    } finally {
      // A paused torrent stays with the helper, to carry on; a finished or failed one goes.
      // (One removed while the helper was opening it goes too.)
      if (d.state == DownloadState.done || d.state == DownloadState.failed || !items.contains(d)) {
        _letGo(d);
      }
      if (_jobs[d.id] == job) _jobs.remove(d.id);
      if (_unsettled[d.id] == job) _unsettled.remove(d.id);
      job.settled.complete();
      if (d.state == DownloadState.done && items.contains(d)) {
        finished?.call(d);
        unawaited(saveSubtitles(d));
      }
      d
        ..speed = 0
        ..connections = 0;
      save();
      pump();
    }
  }

  // Downloads whose subtitles are being saved now, and those tried since the app started.
  final _subtitling = <String>{};
  final _subtitlesTried = <String>{};
  bool _catchingUp = false;

  // Saves the subtitles a finished film would play with beside it, so it has them with no
  // connection: asked as soon as it's here. Whatever goes wrong, the film is left as it is, and
  // what couldn't be had is tried again at the next sign-in (saveMissingSubtitles).
  Future<void> saveSubtitles(Download d) async {
    final offer = subtitlesOf, fetch = subtitleFile;
    if (offer == null || fetch == null) return;
    if (d.state != DownloadState.done || d.subtitlesAsked || !_subtitling.add(d.id)) return;
    _subtitlesTried.add(d.id);
    final written = <String>[];
    try {
      final offered = await offer(d);
      if (offered == null) return;
      // The copy's name, so the subtitle made for the same release is the one chosen.
      final copy = s.Stream({'url': d.url, 'name': d.label, 'title': d.title});
      final saved = <SavedSubtitle>[];
      var missed = false;
      for (final x in subtitlesToSave(offered, subtitleLanguage(d.slug), stream: copy)) {
        final text = await _subtitleText(await fetch(x));
        final kind = text == null ? null : subtitleKind(text);
        if (kind == null) {
          missed = true;
          continue;
        }
        bool ours(String p) => d.subtitles.any((o) => o.path == p);
        // A name held by a file Watcher can't see (one it saved before it was installed again)
        // looks free but can't be written: the next name is tried.
        final refused = <String>{};
        String? path;
        while (path == null && refused.length < 5) {
          final p = subtitlePath(
            d.file,
            x.lang,
            kind,
            (p) => refused.contains(p) || written.contains(p) || !ours(p) && File(p).existsSync(),
          );
          try {
            await File(p).writeAsString(text!);
            path = p;
          } on FileSystemException {
            refused.add(p);
          }
        }
        if (path == null) {
          missed = true;
          continue;
        }
        written.add(path);
        saved.add(SavedSubtitle(lang: x.lang, path: path, label: x.label));
      }
      // Removed while its subtitles were on their way: they go too.
      if (!items.contains(d)) {
        for (final p in written) {
          await _deleteQuietly(p);
        }
        return;
      }
      d
        ..subtitles = [
          ...saved,
          ...d.subtitles.where((o) => !saved.any((x) => x.lang == o.lang || x.path == o.path)),
        ]
        ..subtitlesAsked = !missed;
      save();
      notifyListeners();
    } on Object {
      // A full disk, a folder gone: the film plays without them, and they're asked for again.
    } finally {
      _subtitling.remove(d.id);
    }
  }

  // Films that finished without their subtitles (the service couldn't be reached then, or they
  // were downloaded before subtitles were saved with them) are given them, one at a time, once
  // each time the app starts. Called when the app has signed in.
  Future<void> saveMissingSubtitles() async {
    if (_catchingUp) return;
    _catchingUp = true;
    try {
      for (final d in items.toList()) {
        if (d.state != DownloadState.done || d.subtitlesAsked) continue;
        if (_subtitlesTried.contains(d.id) || !File(d.file).existsSync()) continue;
        await saveSubtitles(d);
      }
    } finally {
      _catchingUp = false;
    }
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone.
    }
  }

  // The text of a subtitle file: read from this device, or fetched when the add-on gave an
  // address on the web. Null when it can't be had, or is too big to be subtitles.
  static Future<String?> _subtitleText(String? got) async {
    if (got == null || got.isEmpty) return null;
    const most = 8 * 1024 * 1024;
    try {
      final uri = Uri.tryParse(got);
      final List<int> bytes;
      if (uri != null && (uri.isScheme('http') || uri.isScheme('https'))) {
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
        try {
          final response = await (await client.getUrl(uri))
              .close()
              .timeout(const Duration(seconds: 20));
          if (response.statusCode != 200) return null;
          final into = BytesBuilder(copy: false);
          await for (final chunk in response.timeout(const Duration(seconds: 20))) {
            into.add(chunk);
            if (into.length > most) return null;
          }
          bytes = into.takeBytes();
        } finally {
          client.close(force: true);
        }
      } else {
        final file = uri != null && uri.isScheme('file') ? File.fromUri(uri) : File(got);
        if (await file.length() > most) return null;
        bytes = await file.readAsBytes();
      }
      try {
        return utf8.decode(bytes);
      } on FormatException {
        return latin1.decode(bytes);
      }
    } on Object {
      return null;
    }
  }

  // A download that failed for the host's sake is tried again by itself after a while, a few times.
  // Not while everything is held.
  void _tryLater(Download d) {
    if (d._again >= retryDelays.length || held.isNotEmpty) return;
    final wait = retryDelays[d._again++];
    final minutes = wait.inMinutes;
    d.error = d.error.replaceFirst(
      'Try again later.',
      minutes >= 1 ? 'Trying again in $minutes min.' : 'Trying again soon.',
    );
    d.retryAt = DateTime.now().add(wait).millisecondsSinceEpoch;
    _armRetry(d);
  }

  // Waits until the download's retryAt, then puts it back in the queue.
  void _armRetry(Download d) {
    final at = d.retryAt;
    if (at == null) return;
    final wait = Duration(milliseconds: max(0, at - DateTime.now().millisecondsSinceEpoch));
    _retries.remove(d.id)?.cancel();
    _retries[d.id] = Timer(wait, () {
      _retries.remove(d.id);
      d.retryAt = null;
      if (!items.contains(d) || d.state != DownloadState.failed || held.isNotEmpty) return;
      d.state = DownloadState.queued;
      save();
      pump();
    });
  }

  // No longer waiting to be tried again by itself.
  void _noRetry(Download d) {
    _retries.remove(d.id)?.cancel();
    d.retryAt = null;
  }

  // A stopped job opens nothing new.
  HttpClient _client(_Job job) {
    if (job.stopped) throw _Stopped();
    final c = _newClient();
    job.clients.add(c);
    return c;
  }

  // The job's kept-open connections.
  HttpClient _http(_Job job) {
    if (job.stopped) throw _Stopped();
    return job.http ??= _client(job);
  }

  // Asks for [url], or the bytes in [range], on the job's connections. A kept-open connection the
  // host had closed meanwhile fails before any answer, so that's tried again at once, once.
  //
  // With [settle], [url] is a link fetched in parts: once it has sent the job on to where the file
  // is (a debrid or add-on link that resolves to its file), later parts go straight there, and back
  // to the link only when that address refuses them or can't be reached. A part of a [span] with a
  // tag is sent only if the file is still the one its tag was told by its host: one that changed
  // comes whole instead, and that's [_Changed].
  Future<HttpClientResponse> _ask(
    _Job job,
    String url, {
    String? range,
    bool settle = false,
    _Span? span,
  }) async {
    final d = job.item;
    var again = true;
    while (true) {
      final via = settle ? job.landed[url] : null;
      final to = Uri.parse(via ?? url);
      // A link that sends the job elsewhere isn't asked with its film's tag: the host it ends on
      // may tell the film apart in its own way.
      final tag = span?.tag;
      final ifRange = range != null && tag != null && to.host == span?.tagAt ? tag : null;
      try {
        final request = await _http(job).getUrl(to);
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        d.headers.forEach(request.headers.set);
        if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
        if (ifRange != null) request.headers.set(HttpHeaders.ifRangeHeader, ifRange);
        final response = await request.close().timeout(_idle);
        if (const {401, 403, 404, 410}.contains(response.statusCode)) {
          // A link that stopped working (expired, or refused): a download can't do without it.
          // Where it led may have expired on its own, so the link is asked again first.
          _drop(response);
          if (via != null) {
            _forget(job, url, via);
            continue;
          }
          throw _Gone();
        }
        if (ifRange != null && response.statusCode == 200) {
          _drop(response);
          // Another server behind the same name, with an ETag of its own for the same film: it's
          // the same size, and says it changed when the first did. Parts are asked for without
          // the tag from now on, as most of them would land elsewhere too.
          final stamp = response.headers.value(HttpHeaders.lastModifiedHeader);
          if (span!.stamp != null &&
              stamp == span.stamp &&
              response.contentLength == span.total &&
              tag != span.stamp) {
            span
              ..tag = null
              ..tagAt = null;
            // The film's own span shares the download's parts, and its tag is saved with them.
            if (identical(span.parts, d.parts)) {
              d
                ..tag = null
                ..tagAt = null;
            }
            continue;
          }
          throw const _Changed();
        }
        if (settle && via == null) _landed(job, url, response);
        return response;
      } on SocketException {
        if (via != null && !job.stopped) {
          _forget(job, url, via);
          continue;
        }
        if (!again || job.stopped) rethrow;
      } on HttpException {
        if (via != null && !job.stopped) {
          _forget(job, url, via);
          continue;
        }
        if (!again || job.stopped) rethrow;
      } on TimeoutException {
        if (via == null || job.stopped) rethrow;
        _forget(job, url, via);
        continue;
      }
      again = false;
    }
  }

  // Where [url] sent the request on to, if anywhere, for the job's later parts.
  static void _landed(_Job job, String url, HttpClientResponse response) {
    if (response.redirects.isEmpty) return;
    var at = Uri.parse(url);
    for (final r in response.redirects) {
      at = at.resolveUri(r.location);
    }
    job.landed[url] = '$at';
  }

  static void _forget(_Job job, String url, String via) {
    if (job.landed[url] == via) job.landed.remove(url);
  }

  // A host with as many connections as it takes for now says so, and perhaps how long to wait.
  static void _refuseBusy(HttpClientResponse response) {
    if (response.statusCode != 429 && response.statusCode != 503) return;
    throw _Busy(_retryAfter(response.headers.value(HttpHeaders.retryAfterHeader)));
  }

  // "Retry-After" as seconds or a date, no longer than [_longestWait].
  @visibleForTesting
  static Duration? retryAfter(String? said) => _retryAfter(said);

  static Duration? _retryAfter(String? said) {
    final text = said?.trim() ?? '';
    if (text.isEmpty) return null;
    Duration wait;
    if (int.tryParse(text) case final seconds?) {
      wait = Duration(seconds: seconds);
    } else {
      try {
        wait = HttpDate.parse(text).difference(DateTime.now());
      } on Object {
        return null;
      }
    }
    if (wait.isNegative) return Duration.zero;
    return wait > _longestWait ? _longestWait : wait;
  }

  // How long a connection a host turned away as busy keeps away: as long as the host asks. Else
  // [soon] (the last one still at work, or one the host took before) a second, then longer each
  // time; and one the host never took, while others carry on, ten seconds, then longer each time,
  // so a host that takes only a few connections isn't asked for more every moment.
  static Duration _busyRest(_Busy busy, {required bool soon, required int waits}) {
    if (busy.wait case final wait?) return wait;
    final rest = retryUnit * ((soon ? 1 : 10) << min(max(waits - 1, 0), 6));
    return rest > _longestWait ? _longestWait : rest;
  }

  // Waits, but no longer than the job runs, or than [until] says there's something to come back
  // for.
  static Future<void> _rest(_Job job, Duration wait, {bool Function()? until}) async {
    final clock = Stopwatch()..start();
    const step = Duration(milliseconds: 200);
    while (!job.stopped && clock.elapsed < wait && !(until?.call() ?? false)) {
      final left = wait - clock.elapsed;
      await Future<void>.delayed(left < step ? left : step);
    }
  }

  // Where a request for [url] goes, and how many connections every download together may have open
  // to it. The torrent helper on this device takes any number.
  (String, int) _where(_Job job, String url) {
    final at = job.landed[url] ?? url;
    final host = Uri.tryParse(at)?.host.toLowerCase() ?? '';
    if (job.item.kind == 'torrent') return (host, 1 << 20);
    return (host, isDebrid(at) || isDebrid(url) ? _debridMost : _hostMost);
  }

  // An answer's bytes as they are. A host that compressed them anyway, against what was asked, is
  // undone for a whole file; a compressed part can't be placed, so it's refused.
  static Stream<List<int>> _body(HttpClientResponse response, {bool part = false}) {
    if (response.compressionState != HttpClientResponseCompressionState.compressed) {
      return response;
    }
    if (part) throw const HttpException('A compressed part');
    return response.transform(gzip.decoder);
  }

  // Bytes gathered in memory go to disk together; [p]'s count of what's written goes up after,
  // noted in [span] as not yet flushed.
  static Future<void> _write(
    RandomAccessFile raf,
    BytesBuilder gathered, [
    List<int>? p,
    _Span? span,
  ]) async {
    if (gathered.isEmpty) return;
    final n = gathered.length;
    await raf.writeFrom(gathered.takeBytes());
    if (p != null) {
      span?.unflushed.putIfAbsent(p, () => p[2]);
      p[2] += n;
    }
  }

  // Makes sure what's written of [p] is on disk, so the saved list may say so. One that can't be
  // flushed is left unclaimed, and fetched again after a restart.
  static Future<void> _flushPart(RandomAccessFile raf, List<int> p, _Span span) async {
    if (!span.unflushed.containsKey(p)) return;
    try {
      await raf.flush();
      span.unflushed.remove(p);
    } on Object {
      // Claimed only once it's there.
    }
  }

  // A finished file flushed to disk before it's put in place.
  static Future<void> _sync(File file) async {
    final raf = await file.open(mode: FileMode.append);
    try {
      await raf.flush();
    } finally {
      await raf.close();
    }
  }

  // Parts of 8 to 16 MB, so a slow connection takes fewer of them; a small film is shared out
  // between the connections instead.
  static int _partSize(int total, int boost) {
    final connections = max(1, boost);
    final size = (total / (connections * 8)).ceil().clamp(_smallPart, _bigPart);
    return total / size >= connections ? size : max(_minPart, (total / connections).ceil());
  }

  // How big the file is, and whether the host sends parts of it, decide how it's split. The same
  // question the player asks a host (probe.dart's askHost), with what tells this copy of the file
  // apart and where the link led kept too. Only the headers are wanted: a host that ignores the
  // range would send the whole film, so the connection is cut.
  Future<_Span> _plan(_Job job, String address, File into) async {
    final d = job.item;
    final http = _client(job);
    final clock = Stopwatch()..start();
    HostAnswer a;
    String? tag, tagAt, stamp;
    try {
      final request = await http.getUrl(Uri.parse(address));
      d.headers.forEach(request.headers.set);
      request.headers
        ..set(HttpHeaders.rangeHeader, 'bytes=0-0')
        ..set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(_idle);
      _drop(response);
      final status = response.statusCode;
      final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
      final total = status == 206
          ? int.tryParse(range.split('/').last)
          : status == 200 && response.contentLength >= 0
          ? response.contentLength
          : null;
      a = HostAnswer(
        status: status,
        total: total != null && total > 0 ? total : null,
        fromStart: status == 206 && range.startsWith('bytes 0-'),
        type: response.headers.contentType?.mimeType,
        waited: clock.elapsed,
      );
      if (status == 429 || status == 503) _refuseBusy(response);
      _landed(job, address, response);
      // A strong ETag, else when the file last changed. A weak ETag can't be asked with a part.
      // The torrent helper's film fills in as it downloads, so it isn't told apart this way.
      final etag = response.headers.value(HttpHeaders.etagHeader);
      stamp = response.headers.value(HttpHeaders.lastModifiedHeader);
      tag = d.kind == 'torrent'
          ? null
          : etag != null && !etag.startsWith('W/')
          ? etag
          : stamp;
      tagAt = Uri.parse(job.landed[address] ?? address).host;
    } on _Busy {
      rethrow;
    } on TimeoutException {
      a = const HostAnswer(timedOut: true);
    } on IOException {
      a = HostAnswer(unreachable: true, waited: clock.elapsed);
    } on Object {
      // A header the request refused, an address with no host: nothing to say about the host.
      a = const HostAnswer();
    } finally {
      http.close(force: true);
      job.clients.remove(http);
    }
    if (job.stopped) throw _Stopped();
    // A torrent comes from the helper on this device, which says nothing about any host.
    if (!address.startsWith('http://127.0.0.1')) heard?.call(address, a);
    // A download can't do without what a refusal holds back, unlike the player, which tries.
    if (const {401, 403, 404, 410}.contains(a.status)) throw _Gone();
    if (a.timedOut) throw TimeoutException('The host didn’t answer');
    final status = a.status;
    if (status == null) throw const HttpException('The host couldn’t be reached');
    if (status >= 400) throw HttpException('$status');
    // A part's total comes only from "bytes 0-0/total"; "*" or nothing means it isn't known,
    // and a film of unknown size is fetched whole.
    final ranged = status == 206;
    final total = a.total ?? -1;
    final ranges = ranged && total > 0;
    final size = ranges ? _partSize(total, boost) : 0;
    // A film that clearly won't fit isn't started, rather than fill the drive and fail part way.
    if (total > 0) {
      final free = await freeSpace(into.parent.path);
      if (free != null && free < total) throw _NoRoom(total, free);
    }
    final raf = await into.open(mode: FileMode.write);
    if (ranges) await raf.truncate(total);
    await raf.close();
    return _Span(
      [
        if (ranges)
          for (var at = 0; at < total; at += size) [at, min(total, at + size) - 1, 0]
        else
          [0, -1, 0],
      ],
      total: max(total, 0),
      ranges: ranges,
      tag: ranges ? tag : null,
      tagAt: ranges && tag != null ? tagAt : null,
      stamp: ranges && tag != null ? stamp : null,
    );
  }

  // Every part of a file, fetched by as many connections as boost says, each taking the next part
  // as it finishes one, each waiting its turn while the host has as many as it takes from every
  // download together. A connection that can't get its part hands it back for the others and
  // stops; so does one the host turns away as busy. The download fails only when none is left
  // that could carry on, or on what none could get past (the link gone, a full disk).
  Future<void> _fetchAll(_Job job, String address, File part, _Span span) async {
    final d = job.item;
    final queue = _Queue(span.parts, span.unflushed);
    // A file of unknown size comes whole, on one connection.
    final count = span.ranges ? max(1, boost) : 1;
    var live = count;
    final together = Stopwatch()..start();
    Future<void> worker() async {
      // Each connection keeps the film open from one part to the next: opening and closing a
      // large file for every part is slow where a virus scanner looks at each close.
      final writer = _Writer(together);
      // Counted out of [live] as it gives up, before it waits on anything, so of two failing
      // together the second sees it's the last and fails the download with its reason.
      var counted = true;
      var waits = 0;
      // Whether the host has taken this connection before: one turned away after that was only
      // unlucky in its moment, unlike one the host never took.
      var served = false;
      try {
        while (queue.error == null && !job.stopped) {
          final (host, most) = _where(job, address);
          await _budget.take(host, most, job);
          List<int>? p;
          Duration? rest;
          try {
            p = queue.take();
            if (p == null) return;
            d.connections = queue.busy;
            if (span.ranges) writer.file ??= await part.open(mode: FileMode.append);
            await _fetch(job, address, part, p, queue, writer, span);
            if (p[1] < 0) queue.ended(p);
            waits = 0;
            served = true;
          } on _Stopped {
            return;
          } on _Busy catch (busy) {
            // Its part goes back for the others (this one still counts among the busy here),
            // with what's written of it on disk first, as another connection writes to it next.
            await writer.sync(span, queue);
            final alone = queue.busy <= 1;
            if (alone && ++waits > _mostWaits) {
              queue.failed(busy);
              return;
            }
            if (!alone) waits++;
            rest = _busyRest(busy, soon: alone || served, waits: waits);
          } on Object catch (e) {
            live--;
            counted = false;
            if (_lasting(e) || live <= 0) queue.failed(e);
            await writer.sync(span, queue);
            return;
          } finally {
            if (p != null) queue.letGo(p);
            _budget.give(host);
            d.connections = queue.busy;
          }
          if (rest != null) await _rest(job, rest, until: () => !queue.open);
        }
      } finally {
        if (counted) live--;
        try {
          await writer.sync(span, queue);
          await writer.file?.close();
        } on FileSystemException {
          // Nothing more to write.
        }
      }
    }

    await Future.wait([for (var i = 0; i < count; i++) worker()]);
    if (queue.error case final e?) throw e;
  }

  // One part, written to the [writer]'s file when the file comes in parts, else to [part] from its
  // start.
  Future<void> _fetch(
    _Job job,
    String address,
    File part,
    List<int> p,
    _Queue queue,
    _Writer writer,
    _Span span,
  ) async {
    final d = job.item;
    final file = writer.file;
    if (file != null) writer.dirty.add(p);
    for (var attempt = 1; ; attempt++) {
      if (job.stopped || queue.error != null) throw _Stopped();
      final from = p[0] + p[2];
      queue.again(p);
      HttpClientResponse? response;
      var reading = false;
      RandomAccessFile? raf;
      final gathered = BytesBuilder(copy: false);
      try {
        response = await _ask(
          job,
          address,
          range: span.ranges ? 'bytes=$from-${p[1]}' : null,
          settle: true,
          span: span.ranges ? span : null,
        );
        _refuseBusy(response);
        // Only the part asked for is written where it belongs: a whole film, a different part,
        // a part of another film or an error page in its place would make a broken film that
        // looks finished.
        if (span.ranges) {
          final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
          final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(range.trim());
          if (response.statusCode != 206 || m == null || int.parse(m[1]!) != from) {
            throw const HttpException('No parts');
          }
          if (int.parse(m[3]!) != span.total) throw const _Changed();
        } else if (response.statusCode != 200) {
          throw HttpException('${response.statusCode}');
        }
        _refuseWebPage(response);
        final body = _body(response, part: span.ranges);
        if (!span.ranges) {
          // Without parts, a retry starts again from the beginning, on an emptied file.
          d.received -= p[2];
          p[2] = 0;
          queue.again(p);
        }
        raf = file ?? await part.open(mode: FileMode.write);
        await raf.setPosition(file != null ? from : 0);
        reading = true;
        await for (var chunk in body.timeout(_idle)) {
          if (job.stopped || queue.error != null) throw _Stopped();
          // Nothing past the part's end, which is the next part's. The end can come closer
          // while this runs, when another connection takes the back half.
          if (span.ranges && chunk.length > queue.left(p)) {
            chunk = chunk.sublist(0, queue.left(p));
          }
          gathered.add(chunk);
          d.received += chunk.length;
          queue.arrived(p, chunk.length);
          if (gathered.length >= _gather) {
            await _write(raf, gathered, p, span);
            if (file != null && writer.due) await writer.syncAll(span, queue);
          }
          if (span.ranges && queue.left(p) <= 0) break;
        }
        await _write(raf, gathered, p, span);
        final length = p[1] - p[0] + 1;
        if (span.ranges && p[2] < length) {
          // The host closed the part early. What arrived is kept, and the rest asked for at
          // once; only an answer that brought nothing counts as a failed try.
          if (p[0] + p[2] > from) attempt = 0;
          throw const HttpException('The part ended early');
        }
        final whole = response.compressionState == HttpClientResponseCompressionState.notCompressed;
        if (!span.ranges && whole && response.contentLength > 0 && p[2] < response.contentLength) {
          throw const HttpException('The film ended early');
        }
        if (!span.ranges) span.total = p[2];
        return;
      } on _Stopped {
        rethrow;
      } on _Busy {
        // Not a failed try: the part goes back for a connection the host will take.
        rethrow;
      } on Object catch (e) {
        // The disk, not the host, or what trying again wouldn't help with.
        if (_lasting(e)) rethrow;
        if (job.stopped) throw _Stopped();
        // A torrent with few peers can go quiet for minutes: it's waited for, not given up on.
        // (The helper gone, or refusing, still fails as before.)
        if (keepsWaiting(d.kind, e)) attempt = 0;
        if (attempt >= _tries) rethrow;
        await _flush(d, raf, gathered, p, span);
        await _rest(job, retryUnit * (2 << attempt));
      } finally {
        // What arrived is kept, also when stopped or cut off. A film that comes whole is made
        // sure of on disk at once; one in parts with its connection's next flush.
        await _flush(d, raf, gathered, p, span);
        if (raf != null && raf != file) {
          await _flushPart(raf, p, span);
          await raf.close();
        }
        if (response != null && !reading) _drop(response);
      }
    }
  }

  // Writes what's gathered before a part stops; what can't be written isn't counted.
  static Future<void> _flush(
    Download d,
    RandomAccessFile? raf,
    BytesBuilder gathered,
    List<int>? p, [
    _Span? span,
  ]) async {
    final n = gathered.length;
    if (raf == null || n == 0) return;
    try {
      await _write(raf, gathered, p, span);
    } on Object {
      d.received -= n;
    }
  }

  // HLS and DASH: every piece of the picture, and of the sound when it's separate, several at a
  // time, then joined in order into one file each.
  Future<void> _runPieces(_Job job, String address) async {
    final d = job.item;
    // A list the host turns away for now (busy, or failing) is asked again a few times, longer
    // apart each time, or as long as a busy host asks; a stop cuts the wait short. Still turned
    // away, the download fails as one the host was busy for, and is tried again later.
    Future<Fetched> fetch(String url) async {
      for (var attempt = 1; ; attempt++) {
        try {
          return await fetchText(url, d.headers, client: _http(job));
        } on PlaylistUnavailable catch (e) {
          if (job.stopped) throw _Stopped();
          final busy = e.status == 429 || e.status == 503;
          final asked = busy ? _retryAfter(e.retryAfter) : null;
          if (attempt >= _tries) throw busy ? _Busy(asked) : HttpException('${e.status}');
          await _rest(job, asked ?? retryUnit * (2 << attempt));
          if (job.stopped) throw _Stopped();
        }
      }
    }

    // The sound chosen the first time is the one a resumed download carries on with.
    final speaks = d.language ??= soundFor(d.slug);
    // The sharpest picture this device decodes smoothly, not simply the sharpest.
    final plays = await fits();
    final Plan plan;
    try {
      plan = d.kind == 'hls'
          ? await planHls(address, fetch, language: speaks, fits: plays)
          : await planDash(address, fetch, language: speaks, fits: plays);
    } on PlaylistError catch (e) {
      throw _Refused(e.message);
    }
    final base = d.file.replaceFirst(RegExp(r'\.[a-z0-9]+$'), '');
    final named = '$base.${plan.video.type}';
    if (d.file != named) {
      // The first time, the ending changes from the .mkv it was added as, so the name is
      // checked again: two downloads mustn't write one file, or over one that was kept.
      String sound(String to) => '$to.sound.${plan.audio?.type}';
      bool taken(String to) =>
          _taken('$to.${plan.video.type}', d) || plan.audio != null && _taken(sound(to), d);
      var to = base;
      for (var n = 2; taken(to); n++) {
        to = '$base ($n)';
      }
      d.file = '$to.${plan.video.type}';
      d.audio = plan.audio == null ? null : sound(to);
      save();
    } else {
      d.audio = plan.audio == null ? null : '$base.sound.${plan.audio!.type}';
    }
    // Where its pieces go is noted with it: the film may yet move to another name.
    if (d.piecesAt == null) {
      d.piecesAt = d.piecesFolder;
      save();
    }
    final folder = Directory(d.piecesFolder);
    final tracks = [('v', plan.video), if (plan.audio != null) ('a', plan.audio!)];
    // What the pieces are of, noted beside them. A resumed download whose stream now plans
    // differently (another picture chosen, the host's list changed) starts its pieces again
    // rather than joining pieces of two plans. A host that puts a fresh token in the pieces'
    // folders each time it's asked plans the same, so only a piece's own name counts, beside
    // which picture or sound it is. (The note of a download begun before this took the whole
    // path, and still matches.)
    final fingerprint = [
      for (final (tag, track) in tracks)
        '$tag ${track.id} ${Uri.parse(track.pieces.first.url).pathSegments.lastOrNull ?? ''} '
            '${track.pieces.length} ${track.start != null}',
    ].join('\n');
    final before = [
      for (final (tag, track) in tracks)
        '$tag ${Uri.parse(track.pieces.first.url).path} ${track.pieces.length} ${track.start != null}',
    ].join('\n');
    final note = File('${folder.path}/plan');
    final noted = await note.exists() ? await note.readAsString() : null;
    if (await folder.exists() && noted != fingerprint && noted != before) {
      await folder.delete(recursive: true);
      d.received = 0;
    }
    await folder.create(recursive: true);
    await note.writeAsString(fingerprint, flush: true);
    // Each track's pieces in order, its start piece first.
    final names = {
      for (final (tag, track) in tracks)
        tag: [
          if (track.start != null) '$tag-start',
          for (var i = 0; i < track.pieces.length; i++) '$tag-$i',
        ],
    };
    final wanted = <(String, Piece)>[
      for (final (tag, track) in tracks) ...[
        if (track.start != null) ('$tag-start', track.start!),
        for (final (i, p) in track.pieces.indexed) ('$tag-$i', p),
      ],
    ];
    d.pieces = wanted.length;
    // A track of more than one piece is joined into its file as its pieces arrive, so there's no
    // wait at the end and never two copies of the film on disk. A track that's one piece is moved
    // into place at the end instead.
    final joins = _Joins(folder.path, [
      for (final MapEntry(key: tag, value: list) in names.entries)
        if (list.length > 1) _Track(tag, list),
    ]);
    final trackOf = {for (final t in joins.tracks) t.tag: t};
    String tagOf(String name) => name.substring(0, name.indexOf('-'));
    // What no connection could get past: the others take nothing more after it.
    Object? failed;
    // Pieces that arrived are joined one after another, never two at once.
    var joining = Future<void>.value();
    void join() {
      joining = joining.then((_) async {
        if (failed != null || job.stopped) return;
        try {
          await joins.catchUp();
        } on Object catch (e) {
          failed ??= e;
        }
      });
    }

    var finished = false;
    try {
      // What's here from before a pause or a restart.
      final here = <String>{};
      await for (final e in folder.list()) {
        if (e is File) here.add(e.path.substring(folder.path.length + 1));
      }
      await joins.open(here);
      final joined = {for (final t in joins.tracks) ...t.names.take(t.count)};
      final missing = <(String, Piece)>[];
      var done = 0;
      for (final w in wanted) {
        if (joined.contains(w.$1)) {
          done++;
        } else if (here.contains(w.$1)) {
          done++;
          trackOf[tagOf(w.$1)]?.ready.add(w.$1);
        } else {
          missing.add(w);
        }
      }
      d.piecesDone = done;
      // Pieces fetched before, not yet joined.
      join();
      // A track that is one whole file (a DASH track with no pieces of its own, often gigabytes)
      // comes in parts at once like a film, not over a single connection.
      final whole = {
        for (final (tag, track) in tracks)
          if (d.kind == 'dash' &&
              track.start == null &&
              track.pieces.length == 1 &&
              track.pieces.single.from == null &&
              track.pieces.single.to == null &&
              track.pieces.single.key == null)
            '$tag-0',
      };
      final pieces = [
        for (final w in missing)
          if (!whole.contains(w.$1)) w,
      ];
      final keys = <String, Future<Uint8List>>{};
      var next = 0;
      // Pieces handed back by a connection that couldn't get them, or that the host turned away
      // as busy, for the others to take.
      final back = <(String, Piece)>[];
      // Pieces are small, so each spends much of its time waiting for its first byte: more are
      // asked for at once than boost's parts of a film, but never more than the host takes.
      final count = pieces.isEmpty
          ? 0
          : min((2 * max(1, boost)).clamp(6, 12), _where(job, pieces.first.$2.url).$2);
      var live = count;
      Future<void> worker() async {
        var waits = 0;
        var served = false;
        try {
          while (failed == null) {
            if (job.stopped) throw _Stopped();
            final w = back.isNotEmpty
                ? back.removeLast()
                : next < pieces.length
                ? pieces[next++]
                : null;
            if (w == null) return;
            final (name, piece) = w;
            final into = File('${folder.path}/$name.tmp');
            final (host, most) = _where(job, piece.url);
            try {
              await _budget.take(host, most, job);
            } on _Stopped {
              back.add(w);
              rethrow;
            }
            Duration? rest;
            d.connections++;
            try {
              if (piece.key == null) {
                await _pieceToFile(job, piece, into);
              } else {
                await into.writeAsBytes(await _piece(job, piece, keys), flush: true);
              }
              await into.rename('${folder.path}/$name');
              d.piecesDone++;
              d.total = d.piecesDone > 0 ? d.received * d.pieces ~/ d.piecesDone : 0;
              trackOf[tagOf(name)]?.ready.add(name);
              join();
              waits = 0;
              served = true;
            } on _Stopped {
              rethrow;
            } on _Busy catch (busy) {
              // Its piece goes back for the others (this one still counts among the busy here).
              back.add(w);
              final alone = d.connections <= 1;
              if (alone && ++waits > _mostWaits) {
                failed ??= busy;
                return;
              }
              if (!alone) waits++;
              rest = _busyRest(busy, soon: alone || served, waits: waits);
            } on Object catch (e) {
              // Handed to another connection, unless no other could get past it either.
              if (_lasting(e) || live <= 1) {
                failed ??= e;
              } else {
                back.add(w);
              }
              return;
            } finally {
              d.connections--;
              _budget.give(host);
            }
            if (rest != null) {
              await _rest(
                job,
                rest,
                until: () => back.isEmpty && next >= pieces.length && d.connections == 0,
              );
            }
          }
        } finally {
          live--;
        }
      }

      await Future.wait([for (var i = 0; i < count; i++) worker()]);
      await joining;
      if (failed case final e?) throw e;
      for (final (name, piece) in missing) {
        if (!whole.contains(name)) continue;
        await _wholeTrack(job, piece.url, File('${folder.path}/$name.tmp'));
        await File('${folder.path}/$name.tmp').rename('${folder.path}/$name');
        d.piecesDone++;
      }
      await joins.catchUp();
      for (final t in joins.tracks) {
        if (t.count < t.names.length) throw const HttpException('A piece is missing');
      }
      // On disk before it's put in place.
      await joins.flush();
      await joins.close();
      File fileOf(String tag) => trackOf.containsKey(tag)
          ? _Joins.fileOf(folder.path, tag)
          : File('${folder.path}/${names[tag]!.single}');
      await _putInPlace(d, fileOf('v'), plan.audio == null ? null : fileOf('a'));
      finished = true;
    } finally {
      await joining;
      // Paused or failed part way: what's joined is claimed, so its pieces needn't wait on disk.
      if (!finished) {
        try {
          await joins.claim();
        } on Object {
          // Claimed next time.
        }
      }
      await joins.close();
    }
    // The film is whole by now: a pieces folder that won't go (a scan holding it) is left
    // behind rather than failing a finished download.
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Removing the download clears it later.
    }
  }

  // A track that is one whole file, fetched in parts like a film into [into]. What it has is
  // noted beside it, so a paused download carries on from there.
  Future<void> _wholeTrack(_Job job, String url, File into) async {
    final note = File('${into.path}.parts');
    final saved = _Saved(note);
    _Span? span;
    try {
      if (await into.exists() && await note.exists()) {
        span = _Span.fromJson(jsonDecode(await note.readAsString()) as Map<String, dynamic>);
      }
    } on Object {
      // Not noted, or damaged: planned again.
    }
    span ??= await _plan(job, url, into);
    final kept = (span, saved);
    job.tracks.add(kept);
    job.item._growing.add(span);
    var changed = false;
    try {
      await _fetchAll(job, url, into, span);
      if (job.stopped) throw _Stopped();
      if (!span.whole) throw const HttpException('A part is missing');
      await _sync(into);
    } on _Changed {
      changed = true;
      rethrow;
    } finally {
      job.tracks.remove(kept);
      job.item._growing.remove(span);
      // What's here of a file that changed is of the old one: it's fetched again from its start.
      if (changed || span.whole) {
        saved.forget();
        try {
          await note.delete();
        } on FileSystemException {
          // Never noted.
        }
      } else {
        saved.now(jsonEncode(span.toJson()));
      }
    }
  }

  Future<Uint8List> _piece(_Job job, Piece piece, Map<String, Future<Uint8List>> keys) async {
    final d = job.item;
    for (var attempt = 1; ; attempt++) {
      if (job.stopped) throw _Stopped();
      try {
        var bytes = await _bytes(job, piece.url, piece.from, piece.to, count: true);
        if (piece.key != null) {
          // Only a key that arrived is kept: a failed fetch is tried again with the next attempt
          // instead of failing every piece after it.
          final fetching = keys[piece.key!] ??= _bytes(job, piece.key!, null, null);
          final Uint8List key;
          try {
            key = await fetching;
          } on Object catch (e) {
            if (identical(keys[piece.key!], fetching)) keys.remove(piece.key!);
            // Every piece shares the key: one busy answer for it is tried again like any
            // failure, rather than sending all their connections away.
            if (e is _Busy) throw const HttpException('The key’s host is busy');
            rethrow;
          }
          if (key.length != 16) {
            throw const PlaylistError('The stream’s key isn’t one this can use.');
          }
          bytes = decrypt(bytes, key, piece.iv!);
        }
        return bytes;
      } on _Stopped {
        rethrow;
      } on _Busy {
        rethrow;
      } on Object catch (e) {
        if (_lasting(e)) rethrow;
        if (job.stopped) throw _Stopped();
        if (attempt >= _tries) rethrow;
        await _rest(job, retryUnit * (2 << attempt));
        d.error = '';
      }
    }
  }

  // A piece with nothing to decrypt goes to its file as it arrives, so a DASH track that is one
  // whole file (gigabytes) is never held in memory. One cut off carries on from what the file
  // already has, when the host sends parts.
  Future<void> _pieceToFile(_Job job, Piece piece, File into) async {
    final d = job.item;
    for (var attempt = 1; ; attempt++) {
      if (job.stopped) throw _Stopped();
      HttpClientResponse? response;
      var reading = false;
      RandomAccessFile? raf;
      final gathered = BytesBuilder(copy: false);
      try {
        var have = await into.exists() ? await into.length() : 0;
        final from = (piece.from ?? 0) + have;
        // All of a piece of known size is here already (the app stopped before it was put in
        // place): nothing is left to ask for, and a host would answer that with 416. One longer
        // than it should be starts again.
        if (piece.to != null && from > piece.to!) {
          if (from == piece.to! + 1) return;
          await into.delete();
          d.received -= have;
          throw const HttpException('A piece longer than it should be');
        }
        response = await _ask(
          job,
          piece.url,
          range: piece.from != null || have > 0 ? 'bytes=$from-${piece.to ?? ''}' : null,
        );
        _refuseBusy(response);
        final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        if (response.statusCode == 416 && have > 0) {
          // Asked from past its end: a whole piece the host says is just this long is all here.
          // Anything else here doesn't fit, so the piece starts again.
          final size = RegExp(r'^bytes \*/(\d+)$').firstMatch(range.trim())?[1];
          if (piece.from == null && size != null && int.parse(size) == have) return;
          await into.delete();
          d.received -= have;
          throw const HttpException('416');
        }
        if (response.statusCode >= 400) throw HttpException('${response.statusCode}');
        _refuseWebPage(response);
        if (response.statusCode == 206) {
          // Only the bytes asked for are written where they belong.
          if (!range.startsWith('bytes $from-')) throw const HttpException('Wrong part');
        } else if (piece.from != null) {
          // A whole file in place of a piece of it.
          throw const HttpException('No parts');
        } else if (have > 0) {
          // No parts from this host: the piece starts again from its beginning.
          d.received -= have;
          have = 0;
        }
        final body = _body(response, part: response.statusCode == 206);
        raf = await into.open(mode: have > 0 ? FileMode.append : FileMode.write);
        var got = 0;
        reading = true;
        await for (final chunk in body.timeout(_idle)) {
          if (job.stopped) throw _Stopped();
          gathered.add(chunk);
          if (gathered.length >= _gather) await _write(raf, gathered);
          got += chunk.length;
          d.received += chunk.length;
        }
        await _write(raf, gathered);
        await raf.flush();
        final expected = piece.to != null
            ? piece.to! - from + 1
            : response.compressionState == HttpClientResponseCompressionState.notCompressed
            ? response.contentLength
            : -1;
        if (expected > 0 && got < expected) {
          // Cut off: what arrived is kept, and a try that brought something isn't a failed one.
          if (got > 0) attempt = 0;
          throw const HttpException('The piece ended early');
        }
        return;
      } on _Stopped {
        rethrow;
      } on _Busy {
        rethrow;
      } on Object catch (e) {
        if (_lasting(e)) rethrow;
        if (job.stopped) throw _Stopped();
        if (attempt >= _tries) rethrow;
        await _rest(job, retryUnit * (2 << attempt));
      } finally {
        await _flush(d, raf, gathered, null);
        await raf?.close();
        if (response != null && !reading) _drop(response);
      }
    }
  }

  // A sign-in or error page in place of the film would be saved as video that never plays.
  static void _refuseWebPage(HttpClientResponse response) {
    if (response.headers.contentType?.mimeType == 'text/html') {
      throw const _Refused('The host sent a web page, not the film. Choose another stream.');
    }
  }

  Future<Uint8List> _bytes(_Job job, String url, int? from, int? to, {bool count = false}) async {
    final d = job.item;
    final response = await _ask(job, url, range: from == null ? null : 'bytes=$from-$to');
    var reading = false;
    final buffer = BytesBuilder(copy: false);
    try {
      _refuseBusy(response);
      if (response.statusCode >= 400) throw HttpException('${response.statusCode}');
      _refuseWebPage(response);
      // A part of a file is held in memory whole until it's decrypted: a host that ignores the
      // range would send the whole film there instead.
      if (from != null) {
        final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        if (response.statusCode != 206 || !range.trim().startsWith('bytes $from-')) {
          throw const HttpException('No parts');
        }
      }
      final body = _body(response, part: from != null);
      reading = true;
      await for (final chunk in body.timeout(_idle)) {
        if (job.stopped) throw _Stopped();
        buffer.add(chunk);
        if (count) d.received += chunk.length;
      }
      return buffer.takeBytes();
    } on Object {
      // A piece that's fetched again is counted again.
      if (count) d.received -= buffer.length;
      rethrow;
    } finally {
      if (!reading) _drop(response);
    }
  }

  @override
  void dispose() {
    _ticker.cancel();
    _rereading?.cancel();
    _probing?.cancel();
    for (final t in _retries.values) {
      t.cancel();
    }
    for (final job in _jobs.values) {
      job.stop();
    }
    save();
    // Written now, and then let go: nothing is tried again.
    _list
      ..flushNow()
      ..file = null;
    super.dispose();
  }
}

// "1.2 GB", for sizes and speeds.
String bytes(num n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = n.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value >= 100 || unit == 0 ? value.round() : value.toStringAsFixed(1)} ${units[unit]}';
}

String timeLeft(Duration d) {
  if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min left';
  if (d.inMinutes > 0) return '${d.inMinutes} min left';
  return '${d.inSeconds} s left';
}

// A phone has no file manager to point at; the page doesn't offer it there.
Future<void> showInFolder(String path) => Platform.isAndroid
    ? Future<void>.value()
    : Platform.isWindows
    ? Process.start('explorer.exe', ['/select,', path], mode: ProcessStartMode.detached)
    : Platform.isMacOS
    ? Process.start('open', ['-R', path], mode: ProcessStartMode.detached)
    : Process.start('xdg-open', [File(path).parent.path], mode: ProcessStartMode.detached);
