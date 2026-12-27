// HLS through the fast lane. An HLS stream is a list of lists: the main one names the pictures
// and sounds on offer, and each of those names its segments, a few seconds of film each. The
// player fetches segments one at a time, so a host that caps each connection holds the film to
// that cap; and as a stream opens, the player reads every list it's offered and the first
// segment of each, to learn what they hold, which takes seconds on a stream with many.
//
// Here the lane offers the player one picture (chosen by the connection's speed and the screen)
// and one sound track (in the language wanted), so it opens at once. Every address points back
// to this server; the lane fetches the segments several at once, half a minute to a minute
// ahead, and tries a failed one again rather than let the player skip it. While the film plays,
// the lane can step to a sharper or softer picture when the speed allows or demands it: the
// player keeps reading the same list, and the lane hands it the segment from the other picture.
// That's done only where the pictures line up segment for segment and carry the same kinds of
// streams, so the player can't tell.
//
// Segments locked with a plain AES-128 key are unlocked here as they come, and the player is
// handed them plain, so those can be stepped between too. A live stream is offered the same way,
// one picture and one sound, but starts at its live edge and has only the next segment or two
// fetched ahead (see _Hls._goLive).
//
// Byte ranges, breaks between programmes and subtitles stay as the host wrote them; only the
// addresses change. A stream with something the lane can't vouch for (one protected for other
// players, a list that doesn't read, a live list of byte ranges) plays directly, as before.
part of 'fast_lane.dart';

// One segment or start piece: where it is, the bytes of it when only some are meant, how long it
// plays, and the key and starting block (IV) it's locked with, if it is.
class _Seg {
  const _Seg(this.uri, [this.from, this.to, this.seconds = 0, this.key, this.iv]);

  final Uri uri;
  final int? from, to; // inclusive
  final double seconds;
  final Uri? key;
  final Uint8List? iv;

  int? get length => from == null || to == null ? null : to! - from! + 1;
}

// One of the stream's lists (a picture, a sound track or subtitles), as last read.
class _List {
  _List(this.uri, {this.frames = false});

  final Uri uri;
  // A list of single pictures for previews, which the player doesn't read.
  final bool frames;
  // Segments by number, and the start pieces (EXT-X-MAP) by the number each was given when
  // found (its address on the lane: a live list's that it no longer names are let go, so the
  // numbers aren't places in a list), and the start piece in force for each segment.
  final segs = SplayTreeMap<int, _Seg>();
  final starts = SplayTreeMap<int, _Seg>();
  final startOf = <int, int>{};
  int _nextStart = 0;
  // Where the player last asked, and whether it reads this list: only then is it fetched ahead.
  int? at;
  bool reading = false;
  DateTime used = DateTime.now();
  // The host's text as the lane read it before the player asked: used for the player's first
  // ask (a live list's only while it's fresh), and always for a list that has ended (one that's
  // not live doesn't change).
  ({String text, Uri base})? _kept;
  DateTime keptAt = DateTime.now();
  ({String text, Uri base})? get kept => _kept;
  set kept(({String text, Uri base})? got) {
    _kept = got;
    keptAt = DateTime.now();
  }

  bool ended = false;
  // The segment numbers the list named when last read.
  List<int> listed = const [];
  // A live list: the last text that came, handed over again when the host has trouble; and,
  // when the list marks where to start (EXT-X-START), the stretch it's cut to until the player
  // reads from it, so the player starts there.
  ({String text, Uri base})? last;
  ({int from, int to})? window;
  // The longest a segment plays, as the list says.
  double longest = 6;
  // Made rather than read: a DASH track's list, its segments found from its index only when
  // it's wanted (lane_dash.dart).
  Future<({String text, Uri base})?> Function()? make;
  // A film resuming part-way: the player first reads the list's opening two segments to learn
  // what it holds, then jumps. Until it asks for a segment from here on (or [resumeUntil]
  // passes), the stretch from here is kept and fetched ahead, whatever it reads meanwhile.
  int? resumeAt;
  DateTime resumeUntil = DateTime.now();

  int? get first => segs.isEmpty ? null : segs.firstKey();

  // Where the film resumes, while the player hasn't got there yet.
  int? resuming(DateTime now) {
    if (resumeAt != null && now.isAfter(resumeUntil)) resumeAt = null;
    return resumeAt;
  }
}

// A picture on offer in the main list.
class _Variant {
  _Variant(this.list, this.line, Map<String, String> a)
    : bandwidth =
          int.tryParse(a['AVERAGE-BANDWIDTH'] ?? '') ?? int.tryParse(a['BANDWIDTH'] ?? '') ?? 0,
      height = int.tryParse(a['RESOLUTION']?.split('x').last ?? ''),
      codecs = a['CODECS'],
      audio = a['AUDIO'],
      subtitles = a['SUBTITLES'],
      captions = a['CLOSED-CAPTIONS'];

  final int list;
  final String line;
  // Bits a second: the average when the list gives it (the peak can be twice that).
  final int bandwidth;
  final int? height;
  final String? codecs, audio, subtitles, captions;

  // The kinds of streams it carries ("avc1", "mp4a"), without their profiles.
  Set<String> get kinds =>
      {for (final c in (codecs ?? '').split(',')) c.trim().split('.').first.toLowerCase()}
        ..remove('');
}

// A sound track, subtitles or captions in the main list.
class _Media {
  _Media(this.line, Map<String, String> a, this.list)
    : type = a['TYPE'] ?? '',
      group = a['GROUP-ID'] ?? '',
      language = (a['LANGUAGE'] ?? '').toLowerCase(),
      main = a['DEFAULT'] == 'YES';

  final String line, type, group, language;
  final bool main;
  // Its own list, when it has one (a sound track can be inside the picture's segments).
  final int? list;
}

// What the host said instead of the bytes, passed on to the player as it is.
class _HostSaid implements Exception {
  const _HostSaid(this.status);

  final int status;
}

// A segment from another picture turned out not to carry the same streams.
class _Mismatch implements Exception {
  const _Mismatch();
}

// A host too busy to answer now (429, 503): asked again, after what it said to wait if it did,
// and with fewer at once from it.
class _Busy implements Exception {
  const _Busy(this.status, this.wait);

  final int status;
  final Duration? wait;
}

// A segment's bytes as they arrive. Its length is often known only once the host answers, or
// once it's all here.
class _Piece {
  _Piece(this.seg, {this.list, this.number, this.variant});

  // Where its bytes come from: for the picture, from whichever picture the lane chose when it
  // was asked for.
  _Seg seg;
  // The list and number the player knows it by; null for keys and start pieces.
  final int? list, number;
  // The list its bytes come from.
  int? variant;
  Uint8List _bytes = Uint8List(0);
  int filled = 0;
  int? length;
  // At most this long, when its length isn't known exactly: a locked segment, a little shorter
  // once unlocked than the host's length for it. Its memory is set aside once, rather than
  // doubled as it grows.
  int? most;
  int? status;
  String? type;
  bool started = false, done = false, dropped = false;
  // The player is waiting for it: it goes before any fetched ahead (see _Hls._makeRoom).
  bool awaited = false;
  // The request fetching it now, stopped at once when it's let go.
  LaneRequest? request;
  Object? _error;
  Completer<void> _changed = Completer<void>();

  bool get failed => _error != null;

  void add(Uint8List chunk) {
    final need = filled + chunk.length;
    if (need > _bytes.length) {
      final known = length ?? most;
      // Its length known: just that (a start piece is a few hundred bytes); otherwise room to
      // grow into.
      final room = known != null && known >= need
          ? known
          : max(max(need, _bytes.length * 2), 256 * 1024);
      _bytes = Uint8List(room)..setRange(0, filled, _bytes);
    }
    _bytes.setRange(filled, need, chunk);
    filled = need;
    _tell();
  }

  void answered(int status, String? type) {
    this.status ??= status;
    this.type ??= type;
    _tell();
  }

  void finish() {
    done = true;
    length = filled;
    // Memory set aside past its end (its length wasn't known as it came) is given back.
    if (_bytes.length - filled > 64 * 1024) _bytes = Uint8List.fromList(view(0, filled));
    _tell();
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

  Future<void> _wait() async {
    if (_error != null) throw _error!;
    await _changed.future;
  }

  // Waits for the host's answer; throws if there was none, or it was a refusal.
  Future<void> heard() async {
    while (status == null) {
      await _wait();
    }
  }

  // Waits until there are bytes past [offset], or it's all here.
  Future<void> beyond(int offset) async {
    while (filled <= offset && !done) {
      await _wait();
    }
  }

  Future<void> whole() async {
    while (!done) {
      await _wait();
    }
  }

  Uint8List view(int from, int to) => Uint8List.sublistView(_bytes, from, to);

  // Bytes [from] to [to] on to the player (see _addBytes): with no copy when they're all of its
  // memory.
  void sendTo(IOSink sink, int from, int to) => _addBytes(sink, _bytes, from, to);
}

// What streams an MPEG-TS segment carries, from the tables at its start: each stream's kind and
// number, as "27:256,15:257". Null when the start isn't MPEG-TS or doesn't say.
String? tsStreams(Uint8List b) {
  int? payload(int at) {
    if (at + 188 > b.length || b[at] != 0x47) return null;
    final control = b[at + 3] >> 4 & 3;
    if (control == 0 || control == 2) return null;
    var p = at + 4;
    if (control == 3) p += 1 + b[at + 4];
    return p < at + 188 ? p : null;
  }

  int pid(int at) => (b[at + 1] & 0x1f) << 8 | b[at + 2];
  int? map;
  for (var at = 0; at + 188 <= b.length; at += 188) {
    if (b[at] != 0x47) return null;
    final p = payload(at);
    if (p == null || b[at + 1] & 0x40 == 0) continue;
    // Past the pointer to where the table starts.
    final t = p + 1 + b[p];
    // The table's head, as far as the stream map's (PMT) programme info length.
    if (t + 12 > at + 188) continue;
    final length = (b[t + 1] & 0x0f) << 8 | b[t + 2];
    final end = min(t + 3 + length - 4, at + 188);
    if (pid(at) == 0 && b[t] == 0x00) {
      for (var q = t + 8; q + 4 <= end; q += 4) {
        final programme = b[q] << 8 | b[q + 1];
        if (programme != 0) {
          map = (b[q + 2] & 0x1f) << 8 | b[q + 3];
          break;
        }
      }
    } else if (map != null && pid(at) == map && b[t] == 0x02) {
      final info = (b[t + 10] & 0x0f) << 8 | b[t + 11];
      final streams = <String>[];
      for (var q = t + 12 + info; q + 5 <= end;) {
        streams.add('${b[q]}:${(b[q + 1] & 0x1f) << 8 | b[q + 2]}');
        q += 5 + ((b[q + 3] & 0x0f) << 8 | b[q + 4]);
      }
      return streams.isEmpty ? null : (streams..sort()).join(',');
    }
  }
  return null;
}

class _Hls extends _Film {
  _Hls(this.uri, this.headers, this.hint);

  @override
  final Uri uri;
  final Map<String, String> headers;
  final StreamHint hint;
  // This film's address on the lane's server, without the slash after it.
  String base = '';
  final lists = <_List>[];
  final _listOf = <Uri, int>{};
  // Keys by address, each fetched once (a live stream that changes its key now and then keeps
  // the last few).
  final _keys = <Uri, Future<Uint8List>>{};
  // The picture played is a live list.
  bool _live = false;
  final _pieces = <String, _Piece>{};
  // Segments and start pieces whose fetch failed, by key: how many times in a row, what the host
  // said, and until when the player asking again hears the same at once instead of the host
  // being asked (a link whose token expired would otherwise be asked again and again). A failed
  // one isn't fetched ahead again: only the player asking for it tries it again.
  final _failed = <String, ({int times, int? status, DateTime until})>{};
  // The main list, as the host sent it (or as made from a DASH stream's); null when the stream
  // is a single list of segments.
  ({String text, Uri base})? _main;
  final _variants = <_Variant>[];
  final _medias = <_Media>[];
  // The list offered as the picture, the picture its segments come from now, and the sound
  // track and subtitles offered with it.
  int? _slot, _choice;
  _Media? _sound;
  // Pictures not stepped to, until when: found not to carry the same streams as the one offered
  // (null: for good), or whose host wouldn't give a segment the lane stepped to (a while), and
  // what streams each carries.
  final _unlike = <int, DateTime?>{};
  final _streams = <int, String?>{};
  // The speed of the last moments, in bytes a second, over a short and a longer memory; how much
  // has been measured; and when the picture last changed.
  double? _quick, _steady;
  int _measured = 0, _sinceTick = 0;
  // Segments being fetched now, since when any have been, and for how long in this second: the
  // speed is the bytes over the time something was coming, so a quick burst counts as much as
  // a second of steady fetching, and time with nothing to fetch doesn't count against it.
  int _running = 0;
  DateTime? _busySince;
  Duration _busy = Duration.zero;
  DateTime _switched = DateTime.now();
  // Each new segment of the picture the player asked for: when, and how long it plays. A
  // player that asks for more than twice the time that passes is getting segments faster than
  // it plays them, whatever's held here (it reads as fast as they come until its own store is
  // full, so the lane rarely has many ready).
  final _asks = <(DateTime, double)>[];
  int? _lastAsked;
  // The other pictures' lists are read once two segments of the picture are here, so they
  // don't hold up the first ones (or a few seconds after starting, whatever's here).
  DateTime? _began;
  int _picturesDone = 0;
  bool _picturesAsked = false;
  // What hosts asked to have sent back (cookies), by host, as a player keeps them.
  final _cookies = <String, Map<String, String>>{};
  final _asking = <LaneRequest>{};
  bool _closed = false;
  // Ticks from [begin], once segments are fetched, while there's work: they stop after a few
  // seconds with nothing being fetched (a film paused with its stretch here), and start again
  // with the next fetch or the player's next ask. Before [begin] there's nothing to measure or
  // fetch, and a stream the lane can't carry never starts them.
  Timer? _tidy;
  int _idle = 0;
  static const _idleTicks = 8;

  void _wake() {
    if (_tidy != null || _closed || _began == null) return;
    _idle = 0;
    _tidy = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  // At full speed, segments fetched at once in all and from one host, and how many seconds are
  // kept ready ahead of the player; otherwise as a player fetches them, with one more on the way.
  static int get atOnce => !FastLane.full ? 2 : (Platform.isAndroid ? 6 : 8);
  static int get perHost => !FastLane.full ? 2 : 4;

  // Open extra slots only for sustained, single-origin demand. A host that
  // refuses requests always falls back to its observed limit.
  final _parallel = <String, int>{};
  bool _readingInOrder = false;
  double? _trialRate;
  String? _trialOrigin;
  int _trialWeak = 0;
  final _tuneAgain = <String, DateTime>{};

  void _tuneSegments(double rate) {
    if (!FastLane.full || FastLane.small || !_readingInOrder || _failed.isNotEmpty) {
      return;
    }
    final active = _pieces.values.where((p) => p.started && !p.done && !p.failed);
    if (active.length < perHost) return;
    final uri = active.first.seg.uri;
    final origin = _Host._origin(uri);
    if (active.any((p) => _Host._origin(p.seg.uri) != origin) ||
        accountOf(uri) != null ||
        _hostMost.containsKey(origin) ||
        _Host._learned[origin]?.limit != null) {
      return;
    }
    final slots = _mostFrom(uri);
    if (active.length < slots) return;
    final again = _tuneAgain[origin];
    if (again != null && DateTime.now().isBefore(again)) return;
    if (_trialOrigin == origin && _trialRate != null && rate < _trialRate! * 1.08) {
      // A plateau is not a server refusal. Wait for sustained evidence, then retry
      // later rather than permanently treating a transient slowdown as a host cap.
      if (++_trialWeak < 3) return;
      _parallel[origin] = max(perHost, slots - 2);
      _tuneAgain[origin] = DateTime.now().add(const Duration(seconds: 20));
      _trialOrigin = null;
      _trialRate = null;
      _trialWeak = 0;
      return;
    }
    _trialWeak = 0;
    if (slots >= atOnce) {
      _trialRate = null;
      _trialOrigin = null;
      return;
    }
    _trialRate = rate;
    _trialOrigin = origin;
    _parallel[origin] = min(atOnce, slots + 2);
  }

  // A learned limit or a busy response overrides the adaptive slots. Honor
  // Retry-After for up to a minute before fetching ahead again.
  final _hostMost = <String, int>{};
  final _hostRest = <String, DateTime>{};

  int _mostFrom(Uri u) {
    final origin = _Host._origin(u);
    final had = _hostMost[origin];
    if (had != null) return had.clamp(1, FastLane.small ? perHost : atOnce);
    final limit = _Host._learned[origin]?.limit;
    if (limit != null) return limit.clamp(1, perHost);
    if (!FastLane.full || FastLane.small || accountOf(u) != null) return perHost;
    return _parallel[origin] ?? perHost;
  }

  bool _resting(Uri u, DateTime now) {
    final until = _hostRest[_Host._origin(u)];
    return until != null && now.isBefore(until);
  }

  // A host said it's too busy with [working] of this film's under way to it.
  void _busyHost(Uri u, int working, Duration? wait) {
    final origin = _Host._origin(u);
    _hostMost[origin] = max(1, min(_mostFrom(u), working) - 1);
    if (wait != null && wait > Duration.zero) {
      final until = DateTime.now().add(
        wait > const Duration(minutes: 1) ? const Duration(minutes: 1) : wait,
      );
      final had = _hostRest[origin];
      if (had == null || until.isAfter(had)) _hostRest[origin] = until;
    }
  }

  // Fetches under way from [u]'s host.
  int _workingAt(Uri u) {
    final origin = _Host._origin(u);
    return _pieces.values
        .where((p) => p.started && !p.done && !p.failed && _Host._origin(p.seg.uri) == origin)
        .length;
  }

  static double get target => !FastLane.full ? 20 : (Platform.isAndroid ? 30 : 60);
  // The most held in memory at once, so 4K segments don't pile up on a phone.
  static int get _most => (Platform.isAndroid ? 96 : 192) * 1024 * 1024;

  String get address => '$base/m/${_name(uri, list: true)}';

  @override
  bool get busy => false;

  // Got ready ahead of Play (FastLane.warmHls), and whether a player has opened it since: until
  // one does, only a few seconds are fetched ahead, and they don't count towards how fast a film
  // arrives.
  bool warming = false, opened = false;
  bool get _forSpeed => !warming || opened;
  double get _ahead => warming && !opened ? 12.0 : target;

  @override
  ({int hosts, int connections, int fetching, int ahead}) get summary => (
    hosts: 1,
    connections: atOnce,
    fetching: _pieces.values.where((p) => p.started && !p.done && !p.failed).length,
    ahead: _pieces.values
        .where((p) => p.list != null && p.number! > (lists[p.list!].at ?? 1 << 40))
        .fold(0, (n, p) => n + p.filled),
  );

  // Development only: the bandwidth of the picture offered, and of the one it comes from now.
  (int, int)? get picture {
    final slot = _slot, choice = _choice;
    if (slot == null || choice == null) return null;
    return (_variantOf(slot)!.bandwidth, _variantOf(choice)!.bandwidth);
  }

  _Variant? _variantOf(int list) => _variants.where((v) => v.list == list).firstOrNull;

  // Reads the stream's lists before the player does, so it can be told whether the lane can
  // carry it: the main list and the picture and sound chosen, several at once, kept for the
  // player's first ask. False when it can't (see [_safe]). A DASH stream's list is turned into
  // HLS lists first (lane_dash.dart). Subtitles' lists are read meanwhile, without waiting.
  Future<bool> prepare({({String text, Uri base})? first}) async {
    final got = first ?? await _textOrNull(uri);
    if (got == null) return false;
    var main = got;
    final dash = !got.text.trimLeft().startsWith('#EXTM3U');
    if (dash) {
      if (!got.text.contains('<MPD')) return false;
      final made = await _dashToHls(got.text, got.base, _bytesOf);
      if (made == null) return false;
      main = (text: made.main, base: got.base);
      for (final e in made.lists.entries) {
        final make = e.value;
        lists[_list(e.key)].make = () async {
          final text = await make();
          return text == null ? null : (text: text, base: got.base);
        };
      }
    }
    if (!main.text.contains('#EXT-X-STREAM-INF')) {
      // A single list of segments.
      _listOf[uri] = 0;
      lists.add(_List(uri)..kept = main);
      if (!_safe(main.text, main.base)) return false;
      _rewriteList(0, main.text, main.base, base);
      return _goLive([0]);
    }
    if (!_safe(main.text, main.base)) return false;
    _main = main;
    _readMain(main.text, main.base);
    if (_variants.isEmpty) return false;
    // The lane can step only between pictures of MPEG-TS segments (plain, or locked with a key
    // it unlocks) in a film with an end; on any other kind the first picture is the one it
    // plays, so it's chosen with more room to spare. DASH is known not to step; an HLS list is
    // known only once read, so both pictures' lists are read at once and the one to play chosen
    // after.
    final bold = _choose(0.7), careful = _choose(0.5);
    final pictures = dash ? [careful] : {bold, careful}.toList();
    final read = {
      for (final p in pictures) ...[p.list, ?_soundFor(p)?.list],
    }.toList();
    final texts = await _readLists(read);
    // A DASH track's list is the lane's own: one it couldn't make (its index didn't read) has no
    // host to ask instead, so the stream plays directly.
    if (dash && texts.contains(null)) return false;
    final unsafe = <int>{};
    for (final (i, t) in texts.indexed) {
      // A list that didn't come is the player's to ask for, and the host's answer is passed on.
      if (t == null) continue;
      if (!_safe(t.text, t.base)) {
        unsafe.add(read[i]);
        continue;
      }
      lists[read[i]].kept = t;
      _rewriteList(read[i], t.text, t.base, base);
    }
    final bolder = lists[bold.list];
    final picture = pictures.length == 1 || bolder.kept == null || _steppable(bold.list)
        ? pictures.first
        : careful;
    _slot = _choice = picture.list;
    _sound = _soundFor(picture);
    final sound = _sound?.list;
    if (sound != null && !read.contains(sound)) {
      // A sound track in another group than the other picture's: read now.
      final [t] = await _readLists([sound]);
      if (t != null && !_safe(t.text, t.base)) unsafe.add(sound);
      if (t != null && !unsafe.contains(sound)) {
        lists[sound].kept = t;
        _rewriteList(sound, t.text, t.base, base);
      }
    }
    if (unsafe.contains(picture.list) || (sound != null && unsafe.contains(sound))) return false;
    if (!_goLive([picture.list, ?sound])) return false;
    for (final m in _medias) {
      if (m.type == 'SUBTITLES' && m.group == picture.subtitles && m.list != null) {
        unawaited(_readAside(m.list!));
      }
    }
    return true;
  }

  // A live stream (its picture's list has no end): where the player starts in each list played
  // is found, at its live edge, so those segments come first. False for a live list the lane
  // won't carry: one of byte ranges (each segment a stretch of a file that grows).
  bool _goLive(List<int> playing) {
    for (final n in playing) {
      final list = lists[n];
      final kept = list.kept;
      if (list.ended || kept == null) continue;
      if (kept.text.contains('#EXT-X-BYTERANGE')) return false;
      _live = true;
      final (:number, :marked) = _liveStart(list, kept.text) ?? (number: null, marked: false);
      if (number == null) continue;
      list.at = number - 1;
      // A player starts three segments from the end; cut to three from the start marked, it
      // starts there.
      if (marked) list.window = (from: number, to: number + 2);
    }
    return true;
  }

  // The segment a player starts a live list at: where the list marks (EXT-X-START, from its
  // start or, below zero, from its end), else three segments from the end, as mpv is set to
  // (live_start_index=-3). Whether it was marked. Null when the list names no segments.
  static ({int number, bool marked})? _liveStart(_List list, String text) {
    final numbers = list.listed;
    if (numbers.isEmpty) return null;
    final line = const LineSplitter()
        .convert(text)
        .map((l) => l.trim())
        .where((l) => l.startsWith('#EXT-X-START:'))
        .firstOrNull;
    final offset = line == null ? null : double.tryParse(_attributes(line)['TIME-OFFSET'] ?? '');
    if (offset == null) return (number: numbers[max(0, numbers.length - 3)], marked: false);
    double length(int n) {
      final s = list.segs[n]?.seconds ?? 0;
      return s > 0 ? s : list.longest;
    }

    final total = numbers.fold(0.0, (t, n) => t + length(n));
    final at = (offset < 0 ? total + offset : offset).clamp(0.0, total);
    var start = 0.0;
    for (final n in numbers) {
      start += length(n);
      if (at < start) return (number: n, marked: true);
    }
    return (number: numbers.last, marked: true);
  }

  // Lists [read], several at once. One that's slow is left for the player to ask for, so it
  // doesn't hold up the rest.
  Future<List<({String text, Uri base})?>> _readLists(List<int> read) => Future.wait([
    for (final n in read)
      lists[n].kept != null
          ? Future.value(lists[n].kept)
          : (lists[n].make?.call() ?? _textOrNull(lists[n].uri)).timeout(
              const Duration(seconds: 8),
              onTimeout: () => null,
            ),
  ]);

  // Reads list [n] while the film starts, kept for when the player asks; one that doesn't come
  // (or the lane couldn't vouch for) is read when the player asks, as before.
  Future<void> _readAside(int n) async {
    final list = lists[n];
    if (list.kept != null) return;
    await _roomAhead(list.uri);
    if (_closed || list.kept != null) return;
    final t = await _textOrNull(list.uri);
    if (t == null || _closed || list.kept != null || !_safe(t.text, t.base)) return;
    list.kept = t;
    _rewriteList(n, t.text, t.base, base);
  }

  // The picture to start on: the sharpest the screen can show and the connection can carry
  // with room to spare (taking no more than [share] of the speed); with nothing known, the
  // sharpest of all, as the player would choose.
  _Variant _choose(double share) {
    final byRate = [..._variants]..sort((a, b) => a.bandwidth - b.bandwidth);
    final height = hint.height;
    var fits = [
      for (final v in byRate)
        if (height == null || v.height == null || v.height! <= height) v,
    ];
    if (fits.isEmpty) fits = [byRate.first];
    final speed = hint.bitsPerSecond;
    if (speed == null) return fits.last;
    return fits.lastWhere((v) => v.bandwidth <= speed * share, orElse: () => fits.first);
  }

  // The sound track for [picture]: in the first language wanted that's on offer, else the one
  // the stream marks as its own, else the first.
  _Media? _soundFor(_Variant picture) {
    final sounds = [
      for (final m in _medias)
        if (m.type == 'AUDIO' && m.group == picture.audio) m,
    ];
    if (sounds.isEmpty) return null;
    for (final wanted in hint.languages) {
      final found = sounds.where((m) => sameSound(m.language, wanted));
      if (found.isNotEmpty) return found.first;
    }
    return sounds.where((m) => m.main).firstOrNull ?? sounds.first;
  }

  // The pictures and tracks on offer in the main list; each list is given its number here.
  void _readMain(String text, Uri at) {
    final lines = const LineSplitter().convert(text);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        final next = lines
            .skip(i + 1)
            .map((l) => l.trim())
            .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
        final u = _resolve(at, next);
        if (next.isEmpty || u == null || !_web(u)) continue;
        _variants.add(_Variant(_list(u), line, _attributes(line)));
      } else if (line.startsWith('#EXT-X-MEDIA:')) {
        final a = _attributes(line);
        final address = a['URI'];
        final u = address == null ? null : _resolve(at, address);
        _medias.add(_Media(line, a, u != null && _web(u) ? _list(u) : null));
      }
    }
  }

  // Once the lane has this film's address: the first segments of the picture and sound (from
  // where the film resumes), their start pieces and keys are fetched before the player asks.
  // Resuming part-way, the opening two segments of each come too, as the player reads those
  // first to learn what the list holds. The other pictures' lists are read once the first
  // segments are here, for stepping between them. A live list starts at its live edge, found
  // in [_goLive], and resumes nowhere.
  void begin() {
    final now = DateTime.now();
    _began = now;
    _wake();
    final resuming = (hint.start ?? Duration.zero) > Duration.zero;
    for (final n in [?_slot ?? (lists.isEmpty ? null : 0), ?_sound?.list]) {
      final list = lists[n];
      final first = list.first;
      if (first == null) continue;
      final live = !list.ended && list.at != null;
      final at = live ? list.at! : _numberAt(list, hint.start) - 1;
      list
        ..at = at
        ..reading = true
        ..used = now;
      // The start piece in force where the player reads first (and, resuming, at the opening it
      // reads before that), not every one the list names: a live list's earlier ones are past.
      for (final j in {?list.startOf[at + 1], if (resuming && !live) ?list.startOf[first]}) {
        if (list.starts[j] case final s?) _early('i$n/$j', s);
      }
      if (resuming && !live && at > first) {
        list
          ..resumeAt = at
          ..resumeUntil = now.add(const Duration(seconds: 15));
        for (final number in list.segs.keys.take(2)) {
          final key = 's$n/$number';
          final piece = _pieces[key] ??= _newPiece(n, number);
          if (!piece.started) _start(key, piece);
        }
      }
    }
    _pump();
  }

  // Reads the other pictures' lists once two segments of the picture are here, or a few
  // seconds after starting, so they don't take the connection from the first segments.
  void _readLater() {
    final began = _began;
    if (_picturesAsked || _closed || began == null) return;
    final slot = _slot;
    if (slot == null || !_canStep(slot)) {
      _picturesAsked = true;
      return;
    }
    if (_picturesDone < 2 && DateTime.now().difference(began) < const Duration(seconds: 6)) {
      return;
    }
    _picturesAsked = true;
    unawaited(_readPictures());
  }

  void _early(String key, _Seg seg) {
    final piece = _pieces[key] ??= _Piece(seg);
    if (!piece.started) _start(key, piece);
  }

  // The number of the segment playing at [start] into the list; its first with none.
  int _numberAt(_List list, Duration? start) {
    var left = (start?.inMilliseconds ?? 0) / 1000;
    for (final e in list.segs.entries) {
      left -= e.value.seconds;
      if (left < 0) return e.key;
    }
    return list.first!;
  }

  // Whether the picture in list [n] can be stepped from: a film with an end, its segments
  // MPEG-TS with no start piece, so a segment from another picture can stand in. Segments locked
  // with a key are handed over unlocked, so they can stand in too.
  bool _steppable(int n) {
    final list = lists[n];
    // A DASH track's list is the lane's own (made, not read from a host), and DASH pictures
    // don't step: its address is the DASH list's, which isn't an HLS one to read.
    return list.make == null && list.ended && list.starts.isEmpty && list.segs.isNotEmpty;
  }

  // Whether the picture in list [n] can be stepped from or to, either kind: MPEG-TS
  // ([_steppable]), or fragmented MP4 (CMAF) with one start piece, not locked, whose segments
  // another picture's can stand in for once made to fit it (see [_restyle]).
  bool _canStep(int n) {
    final list = lists[n];
    if (_steppable(n)) return true;
    // A DASH track's list is the lane's own, and DASH pictures don't step. Fragmented MP4 only
    // once turned on (FastLane.fmp4Steps).
    return FastLane.fmp4Steps &&
        list.make == null &&
        list.ended &&
        list.segs.isNotEmpty &&
        list.starts.length == 1 &&
        list.starts.values.single.key == null;
  }

  bool _fmp4(int n) => lists[n].starts.isNotEmpty;

  // What each fragmented-MP4 picture's start piece says of its picture track (null when it says
  // nothing the lane can use), by list. The picture offered's comes as the player reads it; the
  // others' are read with their lists.
  final _inits = <int, _Init?>{};
  final _initBytes = <int, Uint8List>{};

  _Init? _initOf(int n) {
    if (_inits.containsKey(n)) return _inits[n];
    final starts = lists[n].starts;
    final piece = starts.isEmpty ? null : _pieces['i$n/${starts.firstKey()}'];
    final bytes =
        _initBytes[n] ?? (piece != null && piece.done ? piece.view(0, piece.filled) : null);
    if (bytes == null) return null;
    return _inits[n] = _Init.read(bytes);
  }

  // Reads the other pictures' lists, one host request each, all at once; for fragmented MP4,
  // their start pieces too.
  Future<void> _readPictures() async {
    final slot = _variantOf(_slot!)!;
    await Future.wait([
      for (final v in _variants)
        if (v.list != slot.list && v.audio == slot.audio && lists[v.list].kept == null)
          () async {
            await _roomAhead(lists[v.list].uri);
            if (_closed || lists[v.list].kept != null) return;
            final t = await _textOrNull(lists[v.list].uri);
            if (t == null || _closed || !_safe(t.text, t.base)) return;
            lists[v.list].kept = t;
            _rewriteList(v.list, t.text, t.base, base);
            if (!_fmp4(slot.list) || !_canStep(v.list) || !_fmp4(v.list)) return;
            final start = lists[v.list].starts.values.single;
            final bytes = start.from == null
                ? (await _whole(start.uri).catchError((Object _) => null))?.bytes
                : await _bytesOf(start.uri, start.from!, start.to!);
            if (bytes != null && !_closed) _initBytes[v.list] = bytes;
          }(),
    ]);
  }

  // Whether picture [m] lines up with the one offered: as many segments, each as long, the same
  // kinds of streams, no keys; MPEG-TS with no start pieces, or fragmented MP4 whose start
  // pieces agree (see _Init.fits).
  bool _aligned(int m) {
    final slot = lists[_slot!], other = lists[m];
    if (!_canStep(m) || other.segs.length != slot.segs.length) return false;
    if (_fmp4(_slot!) != _fmp4(m)) return false;
    if (_fmp4(m)) {
      final mine = _initOf(_slot!), theirs = _initOf(m);
      if (mine == null || theirs == null || !theirs.fits(mine)) return false;
    }
    final a = _variantOf(_slot!)!.kinds, b = _variantOf(m)!.kinds;
    if (a.isNotEmpty && b.isNotEmpty && (a.length != b.length || !a.containsAll(b))) return false;
    final x = slot.segs.values.toList(), y = other.segs.values.toList();
    for (var i = 0; i < x.length; i++) {
      if ((x[i].seconds - y[i].seconds).abs() > 0.5) return false;
    }
    return true;
  }

  // The pictures the lane can step between, softest first; none when the one offered can't.
  List<_Variant> _ladder() {
    final slot = _slot;
    if (slot == null || !_canStep(slot)) return const [];
    // What a segment from another picture is checked against: the streams the offered one's
    // carry (MPEG-TS), or its start piece (fragmented MP4).
    if (_fmp4(slot) ? _initOf(slot) == null : _streams[slot] == null) return const [];
    final seen = <int>{};
    return [
      for (final v in _variants)
        if (seen.add(v.list) && (v.list == slot || (_liked(v.list) && _aligned(v.list)))) v,
    ]..sort((a, b) => a.bandwidth - b.bandwidth);
  }

  // Whether picture [n] may be stepped to now (see [_unlike]).
  bool _liked(int n) {
    if (!_unlike.containsKey(n)) return true;
    final until = _unlike[n];
    if (until == null || DateTime.now().isBefore(until)) return false;
    _unlike.remove(n);
    return true;
  }

  // Seconds of the picture here ahead of where the player reads.
  double _loaded() {
    final slot = _slot;
    if (slot == null) return 0;
    final list = lists[slot];
    final at = list.at;
    if (at == null) return 0;
    var seconds = 0.0;
    for (final e in list.segs.entries.where((e) => e.key > at)) {
      final p = _pieces['s$slot/${e.key}'];
      if (p == null || !p.done) break;
      seconds += e.value.seconds;
    }
    return seconds;
  }

  // Each second: the speed is measured while segments are coming, the picture stepped when it
  // should be, and segments fetched as connections come free.
  void _tick() {
    if (_closed) return;
    if (_running > 0) {
      _idle = 0;
    } else if (++_idle > _idleTicks) {
      _tidy?.cancel();
      _tidy = null;
      return;
    }
    final now = DateTime.now();
    if (_busySince != null) {
      _busy += now.difference(_busySince!);
      _busySince = now;
    }
    final took = _busy.inMicroseconds / 1e6;
    final bytes = _sinceTick;
    _busy = Duration.zero;
    _sinceTick = 0;
    if (bytes >= 16 * 1024 && took >= 0.05) {
      final rate = bytes / took;
      // With half of [target] here (and at least 25 seconds, below which the picture steps
      // down), segments are fetched only as the player moves on, one or two at a time, which on
      // a host that caps each connection reads lower than the line is: then the readings may
      // rise but don't fall, or a full store would hold the picture down for good.
      final full = _loaded() >= max(25.0, target / 2);
      // Two memories: half of the short one fades in 3 seconds, of the long one in 9.
      double blend(double? old, double half) {
        final keep = pow(0.5, took / half).toDouble();
        if (old == null) return rate;
        final next = old * keep + rate * (1 - keep);
        return full ? max(old, next) : next;
      }

      if (took >= 0.5) _tuneSegments(rate);
      _quick = blend(_quick, 3);
      _steady = blend(_steady, 9);
      _measured += bytes;
    }
    _step(now);
    _readLater();
    _pump();
  }

  // Seconds of the picture the player asked for in the last 10 seconds.
  double _askedLately(DateTime now) {
    _asks.removeWhere((a) => now.difference(a.$1) > const Duration(seconds: 10));
    return _asks.fold(0.0, (n, a) => n + a.$2);
  }

  // The player asked for segment [number] of the picture: a new one further on is counted.
  void _asked(_List list, int number) {
    final last = _lastAsked;
    _lastAsked = number;
    if (last == null || number <= last) return;
    final seconds = list.segs[number]?.seconds ?? 0;
    final now = DateTime.now();
    _askedLately(now);
    _asks.add((now, seconds > 0 ? seconds : list.longest));
  }

  // Steps the picture up or down. Up when a sharper one would take no more than 0.7 of the
  // speed and either 10 seconds are here or the player has asked for more than twice the time
  // that passed (it reads as fast as segments come, so few are ever held here): to the
  // sharpest that fits, not one step at a time. Down one when this one takes more than 0.9 of
  // the speed and less than 25 seconds are here, at once when less than 5 are. Never twice
  // within 8 seconds.
  void _step(DateTime now) {
    final quick = _quick, steady = _steady;
    if (quick == null || steady == null || _measured < 128 * 1024) return;
    final ladder = _ladder();
    if (ladder.length < 2) return;
    final i = ladder.indexWhere((v) => v.list == _choice);
    if (i < 0) return;
    final speed = min(quick, steady) * 8;
    final loaded = _loaded();
    final since = now.difference(_switched);
    final height = hint.height;
    var to = i;
    final now_ = ladder[i].bandwidth;
    if (i > 0 && loaded < 5 && now_ > speed * 0.9 && since > const Duration(seconds: 2)) {
      to = i - 1;
    } else if (since >= const Duration(seconds: 8)) {
      var top = i;
      for (var j = i + 1; j < ladder.length; j++) {
        final up = ladder[j];
        if (height != null && up.height != null && up.height! > height) break;
        if (up.bandwidth > speed * 0.7) break;
        top = j;
      }
      final hungry = _askedLately(now) > 2 * 10;
      if (top > i && (loaded >= 10 || hungry)) {
        to = top;
      } else if (i > 0 && now_ > speed * 0.9 && loaded < 25) {
        to = i - 1;
      }
    }
    if (to == i) return;
    _choice = ladder[to].list;
    _switched = now;
  }

  // Whether the lane can carry a list as it is: its keys are plain AES-128 from a web address
  // (or none), which the lane unlocks, and its segments, start pieces and other lists are on the
  // web. Anything else, such as a stream protected for other players (SAMPLE-AES, a key in
  // another format), or one that points the player at a file on this device or an address that
  // doesn't read, is left to the player.
  static bool _safe(String text, Uri base) {
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.startsWith('#EXT-X-KEY:') || line.startsWith('#EXT-X-SESSION-KEY:')) {
        final a = _attributes(line);
        final method = a['METHOD'] ?? 'NONE';
        if (method == 'NONE') continue;
        if (method != 'AES-128') return false;
        final format = a['KEYFORMAT'];
        if (format != null && format != 'identity') return false;
        final key = a['URI'];
        if (key == null || !_web(_resolve(base, key))) return false;
      } else if (line.startsWith('#')) {
        // Any other tag's address (a start piece, another list, a preview's).
        final address = line.contains('URI=') ? _attributes(line)['URI'] : null;
        if (address != null && !_web(_resolve(base, address))) return false;
      } else if (line.isNotEmpty && !_web(_resolve(base, line))) {
        return false;
      }
    }
    return true;
  }

  static bool _web(Uri? u) => u != null && (u.isScheme('http') || u.isScheme('https'));

  // [address] as read from [base]; null when it doesn't read as an address.
  static Uri? _resolve(Uri base, String address) {
    final u = Uri.tryParse(address.trim());
    if (u == null) return null;
    try {
      return base.resolveUri(u);
    } on Object {
      return null;
    }
  }

  static Map<String, String> _attributes(String line) => {
    for (final m in RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)').allMatches(line))
      m[1]!: m[3] ?? m[2]!,
  };

  // The last part of an address, as the player would see it: players judge a segment by its
  // ending, so the lane's addresses keep the host's. A list's always ends in .m3u8.
  static String _name(Uri u, {bool list = false}) {
    var name = u.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? (list ? 'index' : 'seg');
    if (list && !RegExp(r'\.m3u8?$', caseSensitive: false).hasMatch(name)) name = '$name.m3u8';
    return Uri.encodeComponent(name);
  }

  // A segment's name as the player sees it. Players check a segment's ending, and some hosts
  // disguise theirs (".jpg", ".html", or none, as DASH templates often have): those get the
  // ending of what they are.
  static String _segName(Uri u, {required bool fmp4}) {
    final name = _name(u);
    final ending = RegExp(r'\.([A-Za-z0-9]+)$').firstMatch(name)?[1]?.toLowerCase();
    if (_endings.contains(ending)) return name;
    return '$name.${fmp4 ? 'm4s' : 'ts'}';
  }

  static const _endings = {
    'ts',
    'm2t',
    'm2ts',
    'mts',
    'mpg',
    'mpeg',
    'm4s',
    'mp4',
    'm4a',
    'm4v',
    'aac',
    'ac3',
    'ec3',
    'mp3',
    'vtt',
    'webvtt',
    'cmfv',
    'cmfa',
    'cmft',
    'fmp4',
    'mkv',
    'webm',
    'srt',
  };

  int _list(Uri u, {bool frames = false}) => _listOf.putIfAbsent(u, () {
    lists.add(_List(u, frames: frames));
    return lists.length - 1;
  });

  static final _uriAttribute = RegExp(r'URI="([^"]*)"');

  // The main list the player is offered: the stream's own settings, the picture chosen, its
  // sound track (marked as the one to play), its subtitles and captions, every list pointing
  // here. [at] is this film's address on the lane (for the stills, a different one).
  String _mainText(String at) {
    final main = _main!;
    final picture = _variantOf(_slot!)!;
    final out = StringBuffer('#EXTM3U\n');
    // (The main list was found safe (see [_safe]): every address in it is on the web.)
    String here(Map<String, String> a, String line) => line.replaceFirstMapped(_uriAttribute, (m) {
      final u = _resolve(main.base, m[1]!);
      return u != null && _web(u) ? 'URI="$at/l/${_list(u)}/${_name(u, list: true)}"' : 'URI=""';
    });
    for (final raw in const LineSplitter().convert(main.text)) {
      final line = raw.trim();
      if (!line.startsWith('#EXT-X-') ||
          line.startsWith('#EXT-X-STREAM-INF:') ||
          line.startsWith('#EXT-X-MEDIA:') ||
          line.startsWith('#EXT-X-I-FRAME-STREAM-INF:')) {
        continue;
      }
      out.writeln(_absolute(line, main.base));
    }
    final sound = _sound;
    if (sound != null) {
      var line = here(_attributes(sound.line), sound.line);
      for (final flag in ['DEFAULT', 'AUTOSELECT']) {
        line = line.contains('$flag=')
            ? line.replaceFirst(RegExp('$flag=(YES|NO)'), '$flag=YES')
            : '$line,$flag=YES';
      }
      out.writeln(line);
    }
    for (final m in _medias) {
      final subtitles = m.type == 'SUBTITLES' && m.group == picture.subtitles;
      final captions = m.type == 'CLOSED-CAPTIONS' && m.group == picture.captions;
      if (subtitles || captions) out.writeln(here(_attributes(m.line), m.line));
    }
    out.writeln(picture.line);
    final u = lists[picture.list].uri;
    out.writeln('$at/l/${picture.list}/${_name(u, list: true)}');
    return '$out';
  }

  // Any other address in a tag, made whole, as it no longer sits beside the host's list.
  static String _absolute(String line, Uri at) =>
      line.replaceFirstMapped(_uriAttribute, (m) => 'URI="${_resolve(at, m[1]!) ?? ''}"');

  // A list of segments with each segment and start piece pointing to [here]. Byte ranges go:
  // each of the lane's segments is just those bytes. Keys go too: the lane unlocks each segment
  // with the key in force where it's listed, starting from the list's IV or, with none, its
  // number in the list (as players do).
  String _rewriteList(int n, String text, Uri at, String here) {
    final list = lists[n];
    final out = StringBuffer();
    var number = 0;
    var seconds = 0.0;
    int? from, to;
    Uri? key;
    Uint8List? iv;
    Uint8List? ivFor(int number) => key == null ? null : iv ?? _sequenceIv(number);
    // Where a range with no start begins: after the last one from the same file.
    final next = <Uri, int>{};
    final listed = <int>{};
    // The start piece in force, and those the list names.
    int? start;
    final named = <int>{};
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        number = int.tryParse(line.substring(22).trim()) ?? 0;
        out.writeln(line);
      } else if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        list.longest = double.tryParse(line.substring(22).trim()) ?? list.longest;
        out.writeln(line);
      } else if (line.startsWith('#EXTINF:')) {
        seconds = double.tryParse(line.substring(8).split(',').first.trim()) ?? 0;
        out.writeln(line);
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        (from, to) = _range(line.substring(17), null);
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final a = _attributes(line);
        final u = _resolve(at, a['URI'] ?? '');
        // Not reached: a list with a start piece off the web plays directly (_safe).
        if (u == null || !_web(u)) continue;
        final (f, t) = a['BYTERANGE'] == null ? (null, null) : _range(a['BYTERANGE']!, 0);
        // Locked with the key in force, as the following segment is (mpv does the same).
        var j = list.starts.entries
            .where((e) => e.value.uri == u && e.value.from == f && e.value.to == t)
            .firstOrNull
            ?.key;
        if (j == null) {
          j = list._nextStart++;
          list.starts[j] = _Seg(u, f, t, 0, key, ivFor(number));
        }
        start = j;
        named.add(j);
        out.writeln('#EXT-X-MAP:URI="$here/i/$n/$j/${_name(u)}"');
      } else if (line.startsWith('#EXT-X-KEY:')) {
        final a = _attributes(line);
        final method = a['METHOD'] ?? 'NONE';
        if (method == 'AES-128' && a['URI'] != null) {
          // (Found on the web by [_safe] before any list is rewritten.)
          key = _resolve(at, a['URI']!);
          iv = a['IV'] == null ? null : _hex(a['IV']!);
        } else if (method == 'NONE') {
          key = iv = null;
        } else {
          // Not reached: a list with any other key plays directly (_safe).
          out.writeln(_absolute(line, at));
        }
      } else if (!line.startsWith('#')) {
        final u = _resolve(at, line);
        if (u == null) {
          // Not reached: a list with an address that doesn't read plays directly (_safe).
          number++;
          from = to = null;
          seconds = 0;
          continue;
        }
        if (from != null && to == null) {
          // A range with only a length: from where the last one ended.
          final length = from;
          from = next[u] ?? 0;
          to = from + length - 1;
        }
        if (to != null) next[u] = to + 1;
        if (_web(u)) {
          list.segs[number] = _Seg(u, from, to, seconds, key, ivFor(number));
          if (start != null) list.startOf[number] = start;
          listed.add(number);
          out.writeln('$here/s/$n/$number/${_segName(u, fmp4: list.starts.isNotEmpty)}');
        } else {
          out.writeln('$u');
        }
        number++;
        from = to = null;
        seconds = 0;
      } else {
        out.writeln(_absolute(line, at));
      }
    }
    list.ended = text.contains('#EXT-X-ENDLIST');
    list.listed = listed.toList()..sort();
    // A live list moves on: segments it no longer names are forgotten, past a few, and so are
    // start pieces neither it nor those few name (a live stream whose start piece's address
    // changes, with a fresh token or for each break, would otherwise keep every one).
    if (listed.isNotEmpty) {
      final oldest = listed.reduce(min) - 8;
      list.segs.removeWhere((k, _) => k < oldest);
      list.startOf.removeWhere((k, _) => k < oldest);
    }
    if (!list.ended) {
      final keep = {...named, ...list.startOf.values};
      for (final j in list.starts.keys.where((j) => !keep.contains(j)).toList()) {
        list.starts.remove(j);
        if (_pieces.remove('i$n/$j') case final p?) _letGo(p);
      }
    }
    return '$out';
  }

  // "length@start" or "length". With no start, [from] here is the length and [to] null, and the
  // segment line works out the start; for a start piece [next] is where it begins.
  static (int?, int?) _range(String text, int? next) {
    final [length, ...at] = text.trim().split('@');
    final n = int.tryParse(length);
    if (n == null) return (null, null);
    final start = at.isEmpty ? next : int.tryParse(at.first);
    if (start == null) return (n, null);
    return (start, start + n - 1);
  }

  // A list's text from its host, and where it came from in the end (after any redirect), which
  // the addresses in it are found from. Null when it didn't come; a refusal throws _HostSaid.
  Future<({String text, Uri base})?> _textOrNull(Uri u) async {
    try {
      return await _text(u);
    } on Object {
      return null;
    }
  }

  Future<({String text, Uri base})?> _text(Uri u) async {
    final got = await _whole(u);
    return got == null
        ? null
        : (text: utf8.decode(got.bytes, allowMalformed: true), base: got.base);
  }

  // A key for segments locked with AES-128: its 16 bytes, fetched once however many segments
  // it locks. One that doesn't come is asked for again next time.
  Future<Uint8List> _keyFor(Uri u) {
    final had = _keys[u];
    if (had != null) return had;
    if (_keys.length >= 32) _keys.remove(_keys.keys.first);
    final key = () async {
      final got = await _whole(u);
      if (got == null || got.bytes.length != 16) throw const HttpException('No key');
      return got.bytes;
    }();
    _keys[u] = key;
    unawaited(
      key.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_keys[u], key)) _keys.remove(u);
        },
      ),
    );
    return key;
  }

  // A small file whole (a list or a key), and where it came from in the end. Null when it
  // didn't come; a refusal throws _HostSaid.
  Future<({Uint8List bytes, Uri base})?> _whole(Uri u) async {
    LaneRequest? request;
    final account = _take(u);
    try {
      request = await _laneGet(FastLane._clientFor(u), u);
      _asking.add(request);
      _ask(request, u);
      final response = await _laneAnswer(request, const Duration(seconds: 15));
      _heard(response, u);
      if (response.statusCode >= 400) {
        FastLane._discard(response);
        throw _HostSaid(response.statusCode);
      }
      final at = response.movedTo ?? u;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.add(chunk);
        FastLane.shared._count(chunk.length, speed: _forSpeed);
        // No list is this long: something else was sent.
        if (bytes.length > 16 * 1024 * 1024) return null;
      }
      var body = bytes.takeBytes();
      // A host that compresses lists whatever it's asked.
      if (_packed(response)) body = Uint8List.fromList(gzip.decode(body));
      return (bytes: body, base: at);
    } on _HostSaid {
      rethrow;
    } on Object catch (e) {
      if (e is TimeoutException) request?.abort(const HttpException('No answer'));
      return null;
    } finally {
      _give(account);
      if (request != null) _asking.remove(request);
    }
  }

  static bool _packed(LaneResponse r) => r.packed;

  // [from] to [to] of [u], for a DASH stream's index; null when it doesn't come.
  Future<Uint8List?> _bytesOf(Uri u, int from, int to) async {
    LaneRequest? request;
    final account = _take(u);
    try {
      request = await _laneGet(FastLane._clientFor(u), u);
      _asking.add(request);
      _ask(request, u);
      request.set(HttpHeaders.rangeHeader, 'bytes=$from-$to');
      final response = await _laneAnswer(request, const Duration(seconds: 15));
      _heard(response, u);
      final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
      if (response.statusCode != 206 || !range.startsWith('bytes $from-')) {
        FastLane._discard(response);
        return null;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.add(chunk);
        if (bytes.length > to - from + 1) break;
      }
      return bytes.takeBytes();
    } on Object catch (e) {
      if (e is TimeoutException) request?.abort(const HttpException('No answer'));
      return null;
    } finally {
      _give(account);
      if (request != null) _asking.remove(request);
    }
  }

  // A debrid account counts every connection to it as one (wherever the lane opens them: films,
  // checks, mirrors, and these), and bans one that opens too many: a segment, list or key from
  // one is counted with the rest while it's asked (_Host._accounts). Gives the account, to give
  // back with [_give].
  static String? _take(Uri u) {
    final account = accountOf(u);
    if (account != null) _Host._accounts[account] = (_Host._accounts[account] ?? 0) + 1;
    return account;
  }

  static void _give(String? account) {
    if (account == null) return;
    _Host._accounts[account] = max(0, (_Host._accounts[account] ?? 0) - 1);
  }

  // A list read in the background (one the player hasn't asked for yet) waits while [u]'s
  // debrid account has its most under way, a while at most, as the lane's checks do.
  Future<void> _roomAhead(Uri u) async {
    for (var waited = 0; !_roomAt(u) && !_closed && waited < 50; waited++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  // Whether a segment from [u] may be fetched ahead now: always, but on a debrid account only
  // while it has fewer than its most under way. The one the player asks for goes regardless, as
  // the film's own parts do over the one connection kept free.
  static bool _roomAt(Uri u) {
    final account = accountOf(u);
    return account == null || (_Host._accounts[account] ?? 0) < _Host.debridMost;
  }

  // A header the request refuses (an add-on's with letters outside ASCII) stops it there, so it
  // doesn't hold one of the host's connections while nobody sends it.
  void _ask(LaneRequest request, Uri u) {
    try {
      headers.forEach(request.set);
      request.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final cookies = _cookies[u.host];
      if (cookies != null &&
          cookies.isNotEmpty &&
          !headers.keys.any((k) => k.toLowerCase() == 'cookie')) {
        request.set(
          HttpHeaders.cookieHeader,
          cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
        );
      }
    } on Object {
      request.abort();
      rethrow;
    }
  }

  void _heard(LaneResponse response, Uri u) {
    try {
      for (final c in response.cookies) {
        (_cookies[u.host] ??= {})[c.name] = c.value;
      }
    } on Object {
      // A cookie that doesn't read is left out, as a player would.
    }
  }

  // The player asks for a list, a segment or a start piece. For the timeline's stills
  // ([still]), segments are handed over only when the lane has them already; none is fetched.
  // A live stream has no timeline to take stills along.
  Future<void> serve(HttpRequest request, List<String> path, {bool still = false}) async {
    final response = request.response;
    final here = still ? '$base${FastLane._still}' : base;
    if (!still) _wake();
    try {
      final kind = path.firstOrNull;
      final at = path.length > 1 ? int.tryParse(path[1]) : null;
      final n = at != null && at >= 0 ? at : null;
      switch (still && _live ? null : kind) {
        case 'm':
          if (_main == null) return await _sendList(request, 0, here);
          return await _sendText(request, _mainText(here));
        case 'l' when n != null && n < lists.length:
          return await _sendList(request, n, here);
        case 's' when n != null && n < lists.length && path.length > 2:
          final number = int.tryParse(path[2]);
          final list = lists[n];
          final seg = number == null ? null : list.segs[number];
          if (seg == null) break;
          final key = 's$n/$number';
          var piece = _pieces[key];
          if (still) {
            if (piece == null || piece.failed) break;
            return await _send(request, piece);
          }
          _reading(list, number!);
          // At the stretch the film resumes from: the opening segments read first are let go.
          if (number >= (list.resumeAt ?? 1 << 62)) list.resumeAt = null;
          // A live list cut to where it starts is handed over whole from now on.
          list.window = null;
          if (n == _slot) _asked(list, number);
          if (piece == null && await _refuse(request, key)) return;
          // (Another may have started it while the refusal was looked up.)
          piece = _pieces[key] ??= _newPiece(n, number);
          piece.awaited = true;
          if (!piece.started) {
            _makeRoom(piece);
            _start(key, piece);
          }
          _pump();
          return await _send(request, piece);
        case 'i' when n != null && n < lists.length && path.length > 2:
          final j = int.tryParse(path[2]);
          final start = j == null ? null : lists[n].starts[j];
          if (start == null) break;
          final key = 'i$n/$j';
          if (_pieces[key] == null && await _refuse(request, key)) return;
          final piece = _pieces[key] ??= _Piece(start);
          piece.awaited = true;
          if (!piece.started) {
            _makeRoom(piece);
            _start(key, piece);
          }
          return await _send(request, piece);
      }
      response.statusCode = HttpStatus.notFound;
      await response.close();
    } on Object {
      // Something went wrong before an answer was sent: the player hears so, rather than an
      // empty list or segment. (Once the answer has begun its status can't change.)
      try {
        response.statusCode = HttpStatus.badGateway;
      } on Object {
        // Already begun.
      }
      try {
        await response.close();
      } on Object {
        // Already gone.
      }
    }
  }

  // The player waits for [piece], whose host has its most at once under way for this film:
  // the fetch ahead furthest from where its list is read (one the player isn't waiting for) is
  // let go, so the one waited for doesn't queue behind it, or go over what the host allows.
  void _makeRoom(_Piece piece) {
    final uri = piece.seg.uri;
    if (_workingAt(uri) < _mostFrom(uri) && _running < atOnce) return;
    final origin = _Host._origin(uri);
    final mine = [
      for (final e in _pieces.entries)
        if (e.value.started &&
            !e.value.done &&
            !e.value.failed &&
            !e.value.awaited &&
            e.value.list != null &&
            _Host._origin(e.value.seg.uri) == origin)
          e,
    ];
    if (mine.isEmpty) return;
    final now = DateTime.now();
    // How far it is from where its list is read, or where a film resuming part-way resumes.
    int far(_Piece p) {
      final list = lists[p.list!];
      final resume = list.resuming(now);
      final from = (p.number! - (list.at ?? 0)).abs();
      return resume == null ? from : min(from, (p.number! - resume).abs());
    }

    final e = mine.reduce((a, b) => far(a.value) >= far(b.value) ? a : b);
    _pieces.remove(e.key);
    _letGo(e.value);
  }

  // A piece no one will read: its fetch stops at once, so its connection is free for the next
  // (after a seek, the stretch skipped would otherwise hold the host's connections a while).
  static void _letGo(_Piece p) {
    p
      ..dropped = true
      ..fail(const HttpException('Let go'));
    p.request?.abort(const HttpException('Let go'));
  }

  // A segment that failed a moment ago is answered as it was then, without asking the host:
  // after its first failure for 2 s, then 4, 8, 16, and 30 at most. True when it was answered.
  Future<bool> _refuse(HttpRequest request, String key) async {
    final failed = _failed[key];
    if (failed == null || !DateTime.now().isBefore(failed.until)) return false;
    request.response.statusCode = failed.status ?? HttpStatus.badGateway;
    await request.response.close();
    return true;
  }

  // Segment [number] of list [n], from the picture the lane has chosen when [n] is the picture
  // offered.
  _Piece _newPiece(int n, int number) {
    final seg = lists[n].segs[number]!;
    final slot = _slot, choice = _choice;
    if (slot != null && n == slot && choice != null && choice != slot) {
      final mine = lists[slot], theirs = lists[choice];
      final other = theirs.segs[theirs.first! + number - mine.first!];
      if (other != null) return _Piece(other, list: n, number: number, variant: choice);
    }
    return _Piece(seg, list: n, number: number, variant: n);
  }

  // The player reads segment [number] of [list]: the list is fetched ahead from there.
  void _reading(_List list, int number) {
    // Avoid scaling up for the initial probe, a seek or a live playlist.
    if (list == lists[_slot ?? 0] && list.at != number) {
      _readingInOrder = list.ended && list.reading && list.at == number - 1;
    }
    list
      ..used = DateTime.now()
      ..reading = true
      ..at = number;
  }

  Future<void> _sendList(HttpRequest request, int n, String here) async {
    final list = lists[n];
    var got = list.kept;
    // A live list is read fresh each time the player asks, as a player would (the one read
    // before it asked only while it's younger than a segment); one that has ended is read once.
    final stale = DateTime.now().difference(list.keptAt).inMilliseconds > list.longest * 1000;
    if (!list.ended && stale) got = null;
    if (got == null || !list.ended) list.kept = null;
    try {
      got ??= list.make != null ? await list.make!() : await _text(list.uri);
      // A list that now points somewhere the lane won't send the player (see [_safe]).
      if (got != null && !_safe(got.text, got.base)) {
        list.kept = null;
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
    } on _HostSaid catch (e) {
      // A live list's host in trouble for a moment: the last list again, which the player
      // reads as nothing new yet, rather than an error that can end the stream.
      if (list.ended || e.status < 500 || list.last == null) {
        request.response.statusCode = e.status;
        await request.response.close();
        return;
      }
    }
    if (got == null && !list.ended) got = list.last;
    if (got == null) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }
    var text = _rewriteList(n, got.text, got.base, here);
    if (list.ended) {
      list.kept = got;
    } else {
      list.last = got;
      final w = list.window;
      if (w != null) text = _window(text, w.from, w.to);
    }
    await _sendText(request, text);
  }

  // A live list cut to its segments [from] to [to], for a player that starts three from the
  // end to start at [from]. The start piece in force is kept, and breaks cut away are counted
  // in the list's break number (EXT-X-DISCONTINUITY-SEQUENCE), as a host does when segments
  // fall off its list. Where to start isn't marked again.
  static String _window(String text, int from, int to) {
    const whole = {
      '#EXTM3U',
      '#EXT-X-VERSION',
      '#EXT-X-TARGETDURATION',
      '#EXT-X-PLAYLIST-TYPE',
      '#EXT-X-INDEPENDENT-SEGMENTS',
      '#EXT-X-ALLOW-CACHE',
      '#EXT-X-PART-INF',
      '#EXT-X-SERVER-CONTROL',
      '#EXT-X-DEFINE',
      '#EXT-X-ENDLIST',
    };
    final head = <String>[], body = <String>[];
    var pending = <String>[];
    var number = 0, breaks = 0, cut = 0;
    String? map;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final tag = line.split(':').first;
      if (tag == '#EXT-X-MEDIA-SEQUENCE') {
        number = int.tryParse(line.substring(22).trim()) ?? 0;
      } else if (tag == '#EXT-X-DISCONTINUITY-SEQUENCE') {
        breaks = int.tryParse(line.substring(30).trim()) ?? 0;
      } else if (tag == '#EXT-X-START') {
        continue;
      } else if (whole.contains(tag)) {
        head.add(line);
      } else if (line.startsWith('#')) {
        pending.add(line);
        if (tag == '#EXT-X-MAP') map = line;
      } else {
        if (number >= from && number <= to) {
          if (body.isEmpty && map != null && !pending.contains(map)) body.add(map);
          body
            ..addAll(pending)
            ..add(line);
        } else if (number < from) {
          cut += pending.where((l) => l == '#EXT-X-DISCONTINUITY').length;
        }
        pending = [];
        number++;
      }
    }
    // The stretch has fallen off the list: the list as it is.
    if (body.isEmpty) return text;
    return [
      ...head,
      '#EXT-X-MEDIA-SEQUENCE:$from',
      if (breaks + cut > 0) '#EXT-X-DISCONTINUITY-SEQUENCE:${breaks + cut}',
      ...body,
      '',
    ].join('\n');
  }

  Future<void> _sendText(HttpRequest request, String text) async {
    final bytes = utf8.encode(text);
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..contentLength = bytes.length;
    if (request.method != 'HEAD') request.response.add(bytes);
    await request.response.close();
  }

  // Hands a piece to the player as it arrives, the whole of it or the range it asked for.
  Future<void> _send(HttpRequest request, _Piece piece) async {
    final response = request.response;
    try {
      await piece.heard();
    } on _HostSaid catch (e) {
      response.statusCode = e.status;
      await response.close();
      return;
    } on Object {
      response.statusCode = HttpStatus.badGateway;
      await response.close();
      return;
    }
    final m = RegExp(r'^bytes=(\d+)-(\d*)$')
        .firstMatch(request.headers.value(HttpHeaders.rangeHeader)?.trim() ?? '');
    var from = 0;
    int? to;
    if (m != null) {
      from = int.parse(m[1]!);
      to = int.tryParse(m[2]!);
    }
    final ranged = from > 0 || to != null;
    // A range needs the whole length to answer with.
    if (ranged && piece.length == null) {
      try {
        await piece.whole();
      } on Object {
        response.statusCode = HttpStatus.badGateway;
        await response.close();
        return;
      }
    }
    final length = piece.length;
    if (ranged && from >= length!) {
      response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      await response.close();
      return;
    }
    final last = length == null ? null : min(to ?? length - 1, length - 1);
    response.statusCode = ranged ? HttpStatus.partialContent : HttpStatus.ok;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (piece.type != null) response.headers.set(HttpHeaders.contentTypeHeader, piece.type!);
    if (last != null) response.contentLength = last - from + 1;
    if (ranged) response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$last/$length');
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    var at = from;
    try {
      while (true) {
        await piece.beyond(at);
        final end = last == null ? piece.filled : min(piece.filled, last + 1);
        if (end > at) {
          piece.sendTo(response, at, end);
          await response.flush();
          at = end;
        }
        if ((last != null && at > last) || (piece.done && at >= piece.filled)) break;
      }
      await response.close();
    } on Object {
      // The player let go, or the host failed: the player asks again.
      try {
        await response.close();
      } on Object {
        // Already gone.
      }
    }
  }

  void _start(String key, _Piece piece) {
    if (_closed) return;
    _wake();
    piece.started = true;
    if (_running++ == 0) _busySince = DateTime.now();
    unawaited(
      _fetch(piece)
          .then((_) {
            _failed.remove(key);
            if (piece.list != null && piece.list == _slot) _picturesDone++;
          })
          .catchError((Object e) {
            // Asked for again when the player asks, not fetched ahead again (see _failed).
            if (identical(_pieces[key], piece)) _pieces.remove(key);
            if (!_closed && !piece.dropped) {
              final times = (_failed[key]?.times ?? 0) + 1;
              _failed[key] = (
                times: times,
                status: e is _HostSaid ? e.status : null,
                until: DateTime.now().add(Duration(seconds: min(30, 1 << times))),
              );
            }
            piece.fail(e);
          })
          .whenComplete(() {
            if (--_running == 0 && _busySince != null) {
              _busy += DateTime.now().difference(_busySince!);
              _busySince = null;
            }
            _readLater();
            _pump();
          }),
    );
  }

  // The last segment number of [list] within [seconds] past segment [at].
  int _until(_List list, int at, double seconds) {
    var left = seconds;
    var last = at;
    for (final e in list.segs.entries.where((e) => e.key > at)) {
      if (left <= 0) break;
      left -= e.value.seconds > 0 ? e.value.seconds : list.longest;
      last = e.key;
    }
    return last;
  }

  // Lets go of segments no one will read (behind the player or far past it), and fetches those
  // ahead of it, soonest to play first, as connections come free: up to [target] seconds ahead
  // of each list read, [perHost] at once from any one host. A segment that's here stays while
  // the player isn't reading (paused, or its own store full): it's let go only past the most
  // held in memory, from a list not read lately, furthest ahead first. While a film resuming
  // part-way hasn't got there, the stretch it resumes from is kept and fetched, and so are the
  // list's opening segments the player reads first. A live list has only the next [liveAhead]
  // segments fetched: there's little past the live edge, and the player reads at its pace. A
  // segment that failed isn't fetched again here, only when the player asks (see _failed).
  static const liveAhead = 2;

  void _pump() {
    if (_closed) return;
    final now = DateTime.now();
    bool idle(_List l) => now.difference(l.used) > const Duration(seconds: 20);
    void drop(String key, _Piece p) {
      _pieces.remove(key);
      _letGo(p);
    }

    for (final e in _pieces.entries.toList()) {
      final p = e.value;
      if (p.list == null) {
        if (!_startWanted(e.key, now)) drop(e.key, p);
        continue;
      }
      final list = lists[p.list!];
      final number = p.number!;
      bool within(int? at) =>
          at != null &&
          number >= at - 1 &&
          number <= (list.ended ? _until(list, at, target * 1.5) : at + liveAhead + 1);
      final resume = list.resuming(now);
      final near =
          within(list.at) ||
          (resume != null && (within(resume) || list.segs.keys.take(2).contains(number)));
      if (!near) drop(e.key, p);
    }
    var held = _pieces.values.fold(0, (n, p) => n + p.filled);
    if (held > _most) {
      final spare =
          _pieces.entries
              .where((e) => e.value.done && e.value.list != null && idle(lists[e.value.list!]))
              .toList()
            ..sort(
              (a, b) =>
                  (b.value.number! - (lists[b.value.list!].at ?? 0)) -
                  (a.value.number! - (lists[a.value.list!].at ?? 0)),
            );
      for (final e in spare) {
        if (held <= _most) break;
        held -= e.value.filled;
        drop(e.key, e.value);
      }
    }
    final live = _pieces.values.where((p) => p.started && !p.done && !p.failed).toList();
    var running = live.length;
    final byHost = <String, int>{};
    String hostOf(Uri u) => _Host._origin(u);
    for (final p in live) {
      byHost.update(hostOf(p.seg.uri), (n) => n + 1, ifAbsent: () => 1);
    }
    if (running >= atOnce || held >= _most) return;
    final waiting = <(double, String, int, int)>[];
    for (final (n, list) in lists.indexed) {
      final at = list.resuming(now) ?? list.at;
      if (!list.reading || at == null || idle(list)) continue;
      var ahead = 0.0;
      for (final e in list.segs.entries.where((e) => e.key > at)) {
        if (ahead >= _ahead || (!list.ended && e.key > at + liveAhead)) break;
        final number = e.key;
        final when = ahead;
        ahead += e.value.seconds > 0 ? e.value.seconds : list.longest;
        final have = _pieces['s$n/$number'];
        if (have != null && have.started) continue;
        if (_failed.containsKey('s$n/$number')) continue;
        waiting.add((when, 's$n/$number', n, number));
      }
    }
    waiting.sort((a, b) => a.$1.compareTo(b.$1));
    for (final (_, key, n, number) in waiting) {
      if (running >= atOnce || held >= _most) break;
      final piece = _pieces[key] ?? _newPiece(n, number);
      final host = hostOf(piece.seg.uri);
      if ((byHost[host] ?? 0) >= _mostFrom(piece.seg.uri) ||
          _resting(piece.seg.uri, now) ||
          !_roomAt(piece.seg.uri)) {
        continue;
      }
      _pieces[key] = piece;
      _start(key, piece);
      running++;
      byHost.update(host, (n) => n + 1, ifAbsent: () => 1);
      // A guess, so a run of big segments doesn't all start at once on a phone.
      final bits = _variantOf(piece.variant ?? -1)?.bandwidth ?? 0;
      held += piece.seg.length ?? (bits > 0 ? (bits * piece.seg.seconds / 8).round() : 0);
      if (piece.seg.length == null && bits == 0) held += 2 * 1024 * 1024;
    }
  }

  // Whether start piece [key] ("i<list>/<number>") is still wanted: its list still names it, and
  // for a live list, it's in force where the player reads (or the player is waiting for it). A
  // film with an end keeps its few.
  bool _startWanted(String key, DateTime now) {
    final m = RegExp(r'^i(\d+)/(\d+)$').firstMatch(key);
    if (m == null) return true;
    final n = int.parse(m[1]!), j = int.parse(m[2]!);
    if (n >= lists.length) return false;
    final list = lists[n];
    if (!list.starts.containsKey(j)) return false;
    final piece = _pieces[key];
    if (list.ended || (piece != null && piece.awaited && !piece.done)) return true;
    final at = list.at;
    if (at == null) return true;
    for (var k = at - 1; k <= at + liveAhead + 1; k++) {
      if (list.startOf[k] == j) return true;
    }
    return false;
  }

  // Fetches one piece, carrying on after a dropped connection from the byte it reached, and
  // trying again after a failure, waiting longer each time (half a second up to 8), rather than
  // let the player skip it. A host that ignores the range sends the whole file, and the bytes
  // before the piece are passed over. A segment from another picture than the one offered is
  // checked to carry the same streams before any of it is handed over; one that doesn't is
  // fetched from the picture offered instead, and that picture isn't used again. A segment
  // locked with a key is unlocked as it comes (its key fetched alongside), all but its last
  // block, which holds the padding and is unlocked once it's all here.
  Future<void> _fetch(_Piece piece) async {
    var tries = 0;
    Object? last;
    // Its address was renewed once already (see [_renew]).
    var renewed = false;
    // For a locked segment: how much of it has come (a retry carries on from there, as the
    // unlocking does), and its length once known.
    _Unlock? unlock;
    _Seg? unlocking;
    var got = 0;
    int? size;
    // How long the host last asked to be left (Retry-After).
    Duration? rest;
    while (!piece.done) {
      final seg = piece.seg;
      if (_closed || piece.dropped) throw const HttpException('Stopped');
      // A picture stepped to whose segment keeps failing: the picture offered instead, for this
      // segment and a while (it may be a moment's trouble), not for good.
      if (tries >= 2 && _fallBack(piece, forGood: false)) tries = 0;
      if (tries >= 6) throw last ?? const HttpException('Stopped');
      if (tries > 0) {
        var wait = Duration(milliseconds: min(8000, 500 << (tries - 1)));
        // A host that said how long to wait is waited for that long (a minute at most).
        if (rest != null && rest > wait) {
          wait = rest > const Duration(minutes: 1) ? const Duration(minutes: 1) : rest;
        }
        rest = null;
        await Future<void>.delayed(wait);
        if (_closed || piece.dropped) throw const HttpException('Stopped');
      }
      final locked = seg.key != null;
      // Nothing handed over yet, or another segment now: it's unlocked from its start.
      if (piece.filled == 0 || !identical(unlocking, seg)) {
        unlock = unlocking = size = null;
        got = 0;
      }
      final keyBytes = locked ? _keyFor(seg.key!) : null;
      final before = piece.filled;
      final start = (seg.from ?? 0) + (locked ? got : piece.filled);
      final slot = _slot;
      // Checked before it's handed over: a segment from another picture. A fragmented-MP4 one is
      // held until it's all here, then made to fit the picture offered (see [_restyle]).
      final check = piece.list != null && piece.list == slot && piece.variant != slot;
      final fmp4 = check && _fmp4(slot!);
      // Learned from the first segment of the picture offered.
      final learn = piece.list != null && piece.list == slot && piece.variant == slot;
      LaneRequest? request;
      final account = _take(seg.uri);
      try {
        request = await _laneGet(FastLane._clientFor(seg.uri), seg.uri);
        _asking.add(request);
        piece.request = request;
        if (_closed || piece.dropped) {
          request.abort();
          throw const HttpException('Stopped');
        }
        _ask(request, seg.uri);
        if (start > 0 || seg.to != null) {
          request.set(HttpHeaders.rangeHeader, 'bytes=$start-${seg.to ?? ''}');
        }
        final response = await _laneAnswer(request, const Duration(seconds: 15));
        _heard(response, seg.uri);
        final status = response.statusCode;
        final range = response.header(HttpHeaders.contentRangeHeader) ?? '';
        final ranged = status == 206 && range.startsWith('bytes $start-');
        final packed = _packed(response);
        if ((!ranged && status != 200) || (packed && (start > 0 || seg.to != null))) {
          FastLane._discard(response);
          // Too busy: fewer at once from that host, and as long a wait as it asked for.
          if (status == 429 || status == 503) {
            final wait = _retryAfter(response.header(HttpHeaders.retryAfterHeader));
            _busyHost(seg.uri, _workingAt(seg.uri), wait);
            throw _Busy(status, wait);
          }
          // A refusal that asking again won't change is the player's to hear; others are tried
          // again.
          if (status >= 400 && status < 500 && status != 408) {
            throw _HostSaid(status);
          }
          throw HttpException('Host answered $status');
        }
        var skip = ranged ? 0 : start;
        final total = int.tryParse(range.split('/').last);
        final length =
            seg.length ??
            (ranged
                ? (total == null ? null : total - (seg.from ?? 0))
                : (response.contentLength >= 0 ? response.contentLength - (seg.from ?? 0) : null));
        if (locked) {
          // Unlocked, it's a little shorter: its length is known once it's all here.
          if (unlock == null) {
            final Uint8List key;
            try {
              key = await keyBytes!;
            } on Object {
              request.abort(const HttpException('Let go'));
              rethrow;
            }
            unlock = _Unlock(key, seg.iv!);
            unlocking = seg;
          }
          if (!packed) size ??= length;
          piece.most = size;
        } else if (piece.length == null && !packed) {
          piece.length = length;
        }
        final opener = unlock;
        final type = response.contentType?.toString();
        // Bytes held back until the segment's streams are checked.
        BytesBuilder? waiting = check && before == 0 ? BytesBuilder(copy: false) : null;
        void pass(Uint8List c) {
          final length = piece.length;
          if (length != null) {
            final room = length - piece.filled;
            if (room <= 0) return;
            if (c.length > room) c = Uint8List.sublistView(c, 0, room);
          }
          piece.add(c);
          // Read from as much of its start as a segment from another picture is checked by
          // ([release]): a shorter first look can miss the tables, and stepping would be off for
          // the whole film.
          if (learn && !_streams.containsKey(slot) && piece.filled >= 188 * 20) {
            _streams[slot!] = tsStreams(piece.view(0, 188 * 20));
          }
        }

        void release() {
          final held = waiting!.takeBytes();
          waiting = null;
          if (fmp4) {
            final made = _closed ? held : _restyle(held, piece.variant!, slot);
            if (made == null) throw const _Mismatch();
            piece
              ..length = made.length
              ..most = null
              ..answered(200, type);
            pass(made);
            return;
          }
          if (!_closed && slot != null && tsStreams(held) != _streams[slot]) {
            throw const _Mismatch();
          }
          piece.answered(200, type);
          if (held.isNotEmpty) pass(held);
        }

        void take(Uint8List c) {
          if (waiting != null) {
            waiting!.add(c);
            if (!fmp4 && waiting!.length >= 188 * 20) release();
            return;
          }
          pass(c);
        }

        if (waiting == null) piece.answered(200, type);
        var cut = false;
        final body = packed
            ? response.cast<List<int>>().transform(gzip.decoder)
            : response.cast<List<int>>();
        await for (final chunk in body.timeout(const Duration(seconds: 20))) {
          if (_closed || piece.dropped) {
            cut = true;
            break;
          }
          FastLane.shared._count(chunk.length, speed: _forSpeed);
          _sinceTick += chunk.length;
          var c = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
          if (skip > 0) {
            if (c.length <= skip) {
              skip -= c.length;
              continue;
            }
            c = Uint8List.sublistView(c, skip);
            skip = 0;
          }
          if (opener != null) {
            final room = size == null ? null : size - got;
            if (room != null && room <= 0) {
              // More than the segment: the rest isn't wanted.
              cut = true;
              break;
            }
            if (room != null && c.length > room) c = Uint8List.sublistView(c, 0, room);
            got += c.length;
            c = opener.add(c);
            if (c.isEmpty) continue;
          } else if (piece.length != null &&
              piece.filled + (waiting?.length ?? 0) >= piece.length!) {
            // More than the piece: the rest isn't wanted.
            cut = true;
            break;
          }
          take(c);
        }
        if (cut) request.abort(const HttpException('Let go'));
        // A locked segment all here: its last block, without the padding.
        final opened =
            opener != null && !_closed && !piece.dropped && (size != null ? got >= size : !cut);
        if (opened) take(opener.close());
        if (waiting != null) {
          // A segment that came short (or was let go, after a seek) before enough of it was here
          // to check: fetched again from its start, and nothing judged of its picture. Only one
          // all here is checked, however short.
          final all = opener != null
              ? opened
              : (piece.length != null ? waiting!.length >= piece.length! : !cut);
          if (!all || piece.dropped || _closed) {
            waiting = null;
          } else {
            release();
          }
        }
        final whole = piece.length;
        if (opener != null ? opened : (whole != null ? piece.filled >= whole : !cut)) {
          // A segment shorter than the look its streams are learned from.
          if (learn && !_streams.containsKey(slot)) {
            _streams[slot!] = tsStreams(piece.view(0, min(piece.filled, 188 * 20)));
          }
          piece.finish();
        } else {
          last = const HttpException('Came short');
        }
      } on _HostSaid catch (e) {
        // A signed address that expired: the list is read again for a fresh one, once.
        if (!renewed && const [401, 403, 410].contains(e.status) && await _renew(piece)) {
          renewed = true;
          tries = 0;
          continue;
        }
        // From a picture stepped to: the picture offered instead, rather than the player
        // hearing a refusal for a segment it can have.
        if (_fallBack(piece, forGood: false, minutes: 10)) {
          tries = 0;
          continue;
        }
        rethrow;
      } on _Busy catch (e) {
        last = HttpException('Host answered ${e.status}');
        rest = e.wait;
      } on _Mismatch {
        // That picture doesn't carry the same streams: never again, and this segment comes from
        // the picture offered.
        if (_fallBack(piece)) continue;
        rethrow;
      } on Object catch (e) {
        last = e;
        // The host went quiet: the request is stopped, so it doesn't hold its connection.
        if (e is TimeoutException) request?.abort(const HttpException('No answer'));
      } finally {
        _give(account);
        if (request != null) _asking.remove(request);
        if (identical(piece.request, request)) piece.request = null;
      }
      if (piece.filled > before) {
        tries = 0;
      } else if (!piece.done) {
        tries++;
      }
    }
  }

  // Segment [piece]'s address was refused as one whose signature has expired (401, 403, 410):
  // its list is read again (once for every piece refused about then) and the segment takes the
  // address the list names for it now. False when it can't be: a DASH track's list (the lane's
  // own), a list that won't come, or one that no longer names the segment.
  Future<bool> _renew(_Piece piece) async {
    final n = piece.variant;
    if (n == null || piece.list == null || _closed) return false;
    // A locked segment part of which was handed over is unlocked from where it reached, which
    // a fresh address can't carry on from.
    if (piece.filled > 0 && piece.seg.key != null) return false;
    final list = lists[n];
    if (list.make != null) return false;
    final number = _numberOf(piece, list);
    if (number == null) return false;
    final ({String text, Uri base})? got;
    try {
      got = await (_renewing[n] ??= _text(list.uri)
        ..whenComplete(() {
          // Another refusal a little later reads it again.
          Timer(const Duration(seconds: 10), () => _renewing.remove(n));
        }).ignore());
    } on Object {
      return false;
    }
    if (got == null || _closed || piece.dropped || !_safe(got.text, got.base)) return false;
    _rewriteList(n, got.text, got.base, base);
    if (list.ended) list.kept = got;
    final fresh = list.segs[number];
    if (fresh == null || fresh.uri == piece.seg.uri) return false;
    piece.seg = fresh;
    return true;
  }

  // Lists being read again for fresh addresses, by number.
  final _renewing = <int, Future<({String text, Uri base})?>>{};

  // The number [piece]'s segment has in [list], the list its bytes come from. Each reading of a
  // list (a live one every few seconds, a renewal) makes its segments anew, so it's found by
  // number: the one the player asked for, when the piece comes from that list; otherwise the
  // segment at the same address (its path, and its bytes when only some are meant), when only
  // one is.
  int? _numberOf(_Piece piece, _List list) {
    final seg = piece.seg;
    final mine = piece.number;
    if (mine != null && piece.variant == piece.list && list.segs.containsKey(mine)) return mine;
    final same = list.segs.entries.where((e) => identical(e.value, seg)).firstOrNull?.key;
    if (same != null) return same;
    final alike = list.segs.entries
        .where(
          (e) =>
              e.value.uri.path == seg.uri.path &&
              e.value.uri.host == seg.uri.host &&
              e.value.from == seg.from &&
              e.value.to == seg.to,
        )
        .toList();
    return alike.length == 1 ? alike.single.key : null;
  }

  // Segment [bytes] of picture [from], made to stand in for a segment of picture [to], the one
  // offered, whose start piece the player has: see _Init.restyle. Null when it can't be.
  Uint8List? _restyle(Uint8List bytes, int from, int to) {
    final theirs = _initOf(from), mine = _initOf(to);
    if (theirs == null || mine == null) return null;
    return theirs.restyle(bytes, mine);
  }

  // Segment [piece] of the picture offered, being fetched from a picture stepped to, comes from
  // the picture offered instead, and the lane doesn't step to that picture again: for good when
  // its segments don't carry the same streams; for [minutes] when its host refused, or a minute
  // when its segment kept failing (it may be a moment's trouble). False when there's nothing to
  // fall back to: it is the picture offered, or some of it was handed over already.
  bool _fallBack(_Piece piece, {bool forGood = true, int minutes = 1}) {
    final slot = _slot, variant = piece.variant;
    if (slot == null || piece.list != slot || variant == null || variant == slot) return false;
    if (piece.filled > 0) return false;
    final own = lists[slot].segs[piece.number!];
    if (own == null) return false;
    if (forGood) {
      _unlike[variant] = null;
    } else if (!_unlike.containsKey(variant) || _unlike[variant] != null) {
      _unlike[variant] = DateTime.now().add(Duration(minutes: minutes));
    }
    if (_choice == variant) _choice = slot;
    piece
      ..seg = own
      ..variant = slot
      ..length = null
      ..most = null;
    return true;
  }

  @override
  void close() {
    _closed = true;
    _tidy?.cancel();
    for (final p in _pieces.values) {
      p
        ..dropped = true
        ..fail(const HttpException('Stopped'));
    }
    _pieces.clear();
    for (final r in _asking.toList()) {
      r.abort(const HttpException('Stopped'));
    }
    _asking.clear();
  }
}

// An IV written in a list ("0x" and 32 hex digits); null when it doesn't read.
Uint8List? _hex(String text) {
  final digits = text.trim().replaceFirst(RegExp('^0[xX]'), '');
  if (digits.isEmpty || digits.length > 32 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(digits)) {
    return null;
  }
  final whole = digits.padLeft(32, '0');
  return Uint8List.fromList([
    for (var i = 0; i < 32; i += 2) int.parse(whole.substring(i, i + 2), radix: 16),
  ]);
}

// The IV of a segment whose key names none: its number in the list, as 16 bytes.
Uint8List _sequenceIv(int number) {
  final iv = Uint8List(16);
  for (var i = 15, n = number; i >= 8 && n > 0; i--, n >>= 8) {
    iv[i] = n & 0xff;
  }
  return iv;
}

// One locked segment unlocked as its bytes come: whole blocks are unlocked at once, all but the
// last, which may end in padding and waits for [close].
// AES-128 in CBC, as HLS locks segments, from the package the downloads use too.
class _Unlock {
  _Unlock(Uint8List key, Uint8List iv)
    : _cbc = CBCBlockCipher(AESEngine())..init(false, ParametersWithIV(KeyParameter(key), iv));

  final CBCBlockCipher _cbc;
  // Bytes short of a block, and the last block unlocked, held back.
  final _short = Uint8List(16);
  int _shortLength = 0;
  Uint8List? _held;

  // The next locked bytes; what's unlocked of them that can be handed over now.
  Uint8List add(Uint8List c) {
    final total = _shortLength + c.length;
    final blocks = total ~/ 16;
    if (blocks == 0) {
      _short.setRange(_shortLength, total, c);
      _shortLength = total;
      return Uint8List(0);
    }
    final used = blocks * 16 - _shortLength;
    final from = _shortLength == 0
        ? c
        : (Uint8List(blocks * 16)
            ..setRange(0, _shortLength, _short)
            ..setRange(_shortLength, blocks * 16, c));
    final held = _held;
    final out = Uint8List((held == null ? 0 : 16) + blocks * 16);
    if (held != null) out.setRange(0, 16, held);
    final into = held == null ? 0 : 16;
    for (var b = 0; b < blocks; b++) {
      _cbc.processBlock(from, b * 16, out, into + b * 16);
    }
    _shortLength = c.length - used;
    _short.setRange(0, _shortLength, c, used);
    _held = Uint8List.fromList(Uint8List.sublistView(out, out.length - 16));
    return Uint8List.sublistView(out, 0, out.length - 16);
  }

  // The segment is all here: its last block, without the padding. Padding that doesn't read as
  // padding is left on, rather than lose the segment.
  Uint8List close() {
    final held = _held;
    _held = null;
    if (held == null) return Uint8List(0);
    final pad = held[15];
    if (pad < 1 || pad > 16) return held;
    for (var i = 16 - pad; i < 16; i++) {
      if (held[i] != pad) return held;
    }
    return Uint8List.sublistView(held, 0, 16 - pad);
  }
}

// What a fragmented MP4's start piece (an init segment, EXT-X-MAP) says of its one picture track:
// its number, its timescale, its codec (H.264 or HEVC), how many bytes give each NAL unit's
// length, and the parameter sets (SPS and PPS, and VPS for HEVC) its pictures are decoded with.
//
// The player reads a stream's start piece once, so a segment from another picture can't simply
// be handed over: its pictures would be decoded with the offered picture's parameter sets. Nor
// does swapping the start piece mid-stream help, as the player's MP4 reader keeps the first one
// it read and passes over any later one. So the lane makes the segment fit (see [restyle]): its
// track takes the offered picture's number, and its own parameter sets go in front of its first
// picture, where the decoder takes them up and changes size as it would mid-broadcast.
class _Init {
  const _Init(this.track, this.timescale, this.codec, this.lengthSize, this.sets);

  final int track, timescale;
  final String codec;
  final int lengthSize;
  final List<Uint8List> sets;

  // Whether segments of this picture can be made to stand in for [offered]'s: the same codec,
  // the same timescale (so their times line up), the same length before each NAL unit.
  bool fits(_Init offered) =>
      codec == offered.codec && timescale == offered.timescale && lengthSize == offered.lengthSize;

  static _Init? read(Uint8List b) {
    try {
      final moov = _box(b, 0, b.length, 'moov');
      if (moov == null) return null;
      final traks = _boxes(b, moov.content, moov.end).where((x) => x.type == 'trak').toList();
      if (traks.length != 1) return null;
      final trak = traks.single;
      final tkhd = _box(b, trak.content, trak.end, 'tkhd')!;
      final track = _u32(b, tkhd.content + 4 + (b[tkhd.content] == 1 ? 16 : 8));
      final mdia = _box(b, trak.content, trak.end, 'mdia')!;
      final mdhd = _box(b, mdia.content, mdia.end, 'mdhd')!;
      final timescale = _u32(b, mdhd.content + 4 + (b[mdhd.content] == 1 ? 16 : 8));
      final hdlr = _box(b, mdia.content, mdia.end, 'hdlr')!;
      if (String.fromCharCodes(b, hdlr.content + 8, hdlr.content + 12) != 'vide') return null;
      final minf = _box(b, mdia.content, mdia.end, 'minf')!;
      final stbl = _box(b, minf.content, minf.end, 'stbl')!;
      final stsd = _box(b, stbl.content, stbl.end, 'stsd')!;
      final entry = _boxes(b, stsd.content + 8, stsd.end).first;
      final codec = switch (entry.type) {
        'avc1' || 'avc3' => 'avc',
        'hvc1' || 'hev1' => 'hevc',
        _ => null,
      };
      if (codec == null) return null;
      // Past the visual sample entry's own fields, its boxes.
      final config = _box(b, entry.content + 78, entry.end, codec == 'avc' ? 'avcC' : 'hvcC');
      if (config == null) return null;
      final c = config.content;
      final sets = <Uint8List>[];
      Uint8List nal(int at, int length) => Uint8List.fromList(b.sublist(at, at + length));
      int lengthSize;
      if (codec == 'avc') {
        lengthSize = (b[c + 4] & 3) + 1;
        var p = c + 5;
        for (var kind = 0; kind < 2; kind++) {
          // SPS (a count in the low five bits), then PPS.
          final count = kind == 0 ? b[p] & 0x1f : b[p];
          p++;
          for (var i = 0; i < count; i++) {
            final n = _u16(b, p);
            sets.add(nal(p + 2, n));
            p += 2 + n;
          }
        }
      } else {
        lengthSize = (b[c + 21] & 3) + 1;
        final arrays = b[c + 22];
        var p = c + 23;
        for (var a = 0; a < arrays; a++) {
          final count = _u16(b, p + 1);
          p += 3;
          for (var i = 0; i < count; i++) {
            final n = _u16(b, p);
            sets.add(nal(p + 2, n));
            p += 2 + n;
          }
        }
      }
      if (sets.isEmpty || lengthSize == 3) return null;
      return _Init(track, timescale, codec, lengthSize, sets);
    } on Object {
      return null;
    }
  }

  // A segment of this picture made to stand in for one of [offered]'s (see the class above): in
  // its first fragment (moof), the track number becomes the offered one's, and this picture's
  // parameter sets go in front of its first picture, its size and the media box's (mdat) grown
  // to match. Null when the segment isn't laid out so that can be done safely: more than one
  // track in a fragment, sample sizes not given one by one, data placed by absolute offsets.
  Uint8List? restyle(Uint8List b, _Init offered) {
    if (!fits(offered)) return null;
    try {
      final top = _boxes(b, 0, b.length).toList();
      final i = top.indexWhere((x) => x.type == 'moof');
      if (i < 0) return null;
      final moof = top[i];
      final mdat = top.skip(i + 1).where((x) => x.type == 'mdat').firstOrNull;
      if (mdat == null) return null;
      final trafs = _boxes(b, moof.content, moof.end).where((x) => x.type == 'traf').toList();
      if (trafs.length != 1) return null;
      final traf = trafs.single;
      final tfhd = _box(b, traf.content, traf.end, 'tfhd')!;
      if (_u24(b, tfhd.content + 1) & 0x01 != 0) return null;
      final trun = _box(b, traf.content, traf.end, 'trun')!;
      final flags = _u24(b, trun.content + 1);
      // Its data placed from the fragment's start, and each sample's size given.
      if (flags & 0x001 == 0 || flags & 0x200 == 0) return null;
      if (_u32(b, trun.content + 4) == 0) return null;
      var p = trun.content + 8;
      final offset = ByteData.sublistView(b).getInt32(p);
      p += 4;
      if (flags & 0x004 != 0) p += 4;
      if (flags & 0x100 != 0) p += 4;
      final firstSize = p;
      final at = moof.start + offset;
      if (at < mdat.content || at > mdat.end) return null;
      final extra = BytesBuilder(copy: false);
      for (final set in sets) {
        final length = Uint8List(lengthSize);
        for (var k = 0; k < lengthSize; k++) {
          length[k] = (set.length >> (8 * (lengthSize - 1 - k))) & 0xff;
        }
        extra
          ..add(length)
          ..add(set);
      }
      final add = extra.takeBytes();
      final out = Uint8List(b.length + add.length)
        ..setRange(0, at, b)
        ..setRange(at, at + add.length, add)
        ..setRange(at + add.length, b.length + add.length, b, at);
      final d = ByteData.sublistView(out);
      d
        ..setUint32(tfhd.content + 4, offered.track)
        ..setUint32(firstSize, d.getUint32(firstSize) + add.length);
      if (_u32(b, mdat.start) == 1) {
        d.setUint64(mdat.start + 8, d.getUint64(mdat.start + 8) + add.length);
      } else {
        final size = _u32(b, mdat.start);
        if (size == 0) return out;
        if (size + add.length > 0xffffffff) return null;
        d.setUint32(mdat.start, size + add.length);
      }
      return out;
    } on Object {
      return null;
    }
  }

  static int _u16(Uint8List b, int at) => b[at] << 8 | b[at + 1];
  static int _u24(Uint8List b, int at) => b[at] << 16 | b[at + 1] << 8 | b[at + 2];
  static int _u32(Uint8List b, int at) => ByteData.sublistView(b).getUint32(at);

  // The boxes from [from] to [to]: each one's type, where it starts, where its contents start,
  // and where it ends.
  static Iterable<({String type, int start, int content, int end})> _boxes(
    Uint8List b,
    int from,
    int to,
  ) sync* {
    var at = from;
    while (at + 8 <= to) {
      var size = _u32(b, at);
      var header = 8;
      if (size == 1) {
        if (at + 16 > to) return;
        size = ByteData.sublistView(b).getUint64(at + 8);
        header = 16;
      } else if (size == 0) {
        size = to - at;
      }
      if (size < header || at + size > to) return;
      yield (
        type: String.fromCharCodes(b, at + 4, at + 8),
        start: at,
        content: at + header,
        end: at + size,
      );
      at += size;
    }
  }

  static ({String type, int start, int content, int end})? _box(
    Uint8List b,
    int from,
    int to,
    String type,
  ) => _boxes(b, from, to).where((x) => x.type == type).firstOrNull;
}

// Development only: [_Init.restyle], from start pieces and a segment as bytes; null when the
// start pieces don't read or the segment can't be made to fit.
Uint8List? restyleSegment(Uint8List segment, Uint8List from, Uint8List offered) {
  final theirs = _Init.read(from), mine = _Init.read(offered);
  if (theirs == null || mine == null) return null;
  return theirs.restyle(segment, mine);
}
