// Watch together, as the app sees it (the service's side is server/src/together.js). Each
// signed-in app keeps one stream open to the service (GET /v1/live, Server-Sent Events): through
// it the app hears what the room it's in does, and when the titles with no source change. What it
// asks or says goes as small POSTs. Nothing reaches another device directly.
//
// A room is joined by its six-letter code alone, typed in (there are no links). Everyone in it is
// equal. Each change made here carries an id, and the stream's word of it is let go when it comes
// back (the answer said it already). After leaving, nothing more of that room is taken (an event
// on its way, an answer to a change) until another is joined or started; and of starting or
// joining, only the newest answer counts. As the stream opens, its word of the room is what is
// so: one left here but still listed there is left again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../access/access_client.dart' show Answer;
import '../app.dart';
import '../data/hidden.dart';
import '../design/tokens.dart' show onTv;
import 'room_sync.dart';

// A room's code as the service makes them (server/src/together.js): six of its letters and
// digits, with no 0, O, 1, I or L.
final roomCodePattern = RegExp(r'^[A-HJKMNP-Z2-9]{6}$');

// A code as typed: small letters and spaces (or a dash, "ABC 234" read off a screen) are fine.
String roomCodeTyped(String typed) => typed.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

// A code as it's shown: two groups of three, easier to read out.
String roomCodeShown(String code) =>
    code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

// One person in a room, and how their copy is doing: 'ready', 'loading' or 'behind' (by
// [behindBy] seconds), and [on] false while their app isn't connected (Away).
typedef RoomMember = ({String name, bool on, String state, double behindBy});

// A room of people watching together.
class Room {
  const Room({
    required this.code,
    required this.slug,
    this.ep,
    this.title = '',
    required this.playing,
    required this.position,
    required this.at,
    required this.version,
    this.by,
    this.host,
    this.change,
    this.held = const [],
    this.members = const [],
  });

  static Room? from(Object? m) {
    if (m is! Map<String, dynamic>) return null;
    return Room(
      code: '${m['code']}',
      slug: '${m['slug']}',
      ep: m['ep'] as String?,
      title: '${m['title'] ?? ''}',
      playing: m['playing'] == true,
      position: (m['position'] as num?)?.toDouble() ?? 0,
      at: (m['at'] as num?)?.toInt() ?? 0,
      version: (m['version'] as num?)?.toInt() ?? 0,
      by: m['by'] as String?,
      host: m['host'] as String?,
      change: m['change'] as String?,
      held: [for (final x in (m['held'] as List? ?? const [])) '$x'],
      members: [
        for (final x in (m['members'] as List? ?? const []))
          if (x is Map)
            (
              name: '${x['name']}',
              on: x['on'] == true,
              state: x['state'] is String ? x['state'] as String : 'ready',
              behindBy: (x['behindBy'] as num?)?.toDouble() ?? 0,
            ),
      ],
    );
  }

  final String code, slug, title;
  // [host]: who started it, while they're in it; only a name (everyone steers alike). [change]:
  // the id the app that made this change gave it.
  final String? ep, by, host, change;
  final bool playing;
  final double position;
  final int at, version;
  // Whom the room is waiting for after a change (standing still meanwhile).
  final List<String> held;
  final List<RoomMember> members;

  // Where the room's film is now, by the service's clock.
  double placeAt(int serverNow) =>
      roomPlace(playing: playing, position: position, at: at, serverNow: serverNow);

  // Whether it's playing [slug] and [ep].
  bool plays(String slug, String? ep) => this.slug == slug && this.ep == ep;
}

class Live {
  Live._();
  static final shared = Live._();

  // The room this person is in, as the service last said.
  final room = ValueNotifier<Room?>(null);
  final clock = ServerClock();
  // This device's id, as the service knows it, and the person's name.
  String? me;
  String? myName;
  // The newest player open, which follows the room.
  Object? player;

  bool _running = false;
  StreamSubscription<String>? _lines;
  Timer? _quiet;
  // Which run of the loop is the live one: a loop from before end() that wakes from a wait after
  // begin() started another sees it isn't, and stops, so there's never two streams open (each
  // event would be taken twice).
  int _run = 0;
  // The stream being read now, ended at once by end().
  Completer<void>? _reading;

  // From the shell, once the app is signed in: keeps the stream open from now on, opening it
  // again when it closes or the connection drops.
  void begin() {
    // Tests have no service to keep a stream open to.
    if (_running || Platform.environment.containsKey('FLUTTER_TEST')) return;
    _running = true;
    unawaited(_loop(++_run));
    // In a room, the service's clock is measured as it's joined and every 30 s; and afresh on
    // coming back from the background.
    room.addListener(_keepClock);
    _resumed = AppLifecycleListener(
      onResume: () {
        clock.clear();
        if (room.value != null) unawaited(measure(3));
      },
    );
  }

  AppLifecycleListener? _resumed;
  Timer? _ticking;

  void _keepClock() {
    if (room.value == null) {
      _ticking?.cancel();
      _ticking = null;
    } else if (_ticking == null) {
      unawaited(measure(3));
      _ticking = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(measure()));
    }
  }

  // The service's clock measured [times] times (GET /v1/time), one after another.
  Future<void> measure([int times = 1]) async {
    for (var i = 0; i < times; i++) {
      final sent = clock.local;
      final Answer a;
      try {
        a = await (getFor?.call('/v1/time') ?? app.api.send('GET', '/v1/time'));
      } on Object {
        return;
      }
      if (a.data['now'] case final num now) {
        clock.trip(sent: sent, received: clock.local, serverNow: now.toInt());
      } else {
        return;
      }
    }
  }

  // How the time is asked: the service, or a test's stand-in.
  @visibleForTesting
  Future<Answer> Function(String path)? getFor;

  // Signed out (or the shell closed): the stream let go, and what it said with it. The next
  // account doesn't find itself in the last one's room.
  void end() {
    _running = false;
    _run++;
    unawaited(_lines?.cancel());
    _lines = null;
    _quiet?.cancel();
    final reading = _reading;
    _reading = null;
    if (reading != null && !reading.isCompleted) reading.complete();
    room.value = null;
    _held = null;
    me = null;
    myName = null;
    _left = null;
    _mine.clear();
    _ticking?.cancel();
    _ticking = null;
    _resumed?.dispose();
    _resumed = null;
    room.removeListener(_keepClock);
  }

  Future<void> _loop(int run) async {
    var wait = const Duration(seconds: 2);
    bool live() => _running && run == _run;
    while (live()) {
      if (!app.api.signedIn || app.offline.value) {
        await Future<void>.delayed(const Duration(seconds: 10));
        continue;
      }
      var opened = false;
      try {
        final response = await app.api.open('/v1/live${onTv ? '?kind=tv' : ''}');
        if (!live()) {
          // Ended while it opened: let go unread.
          unawaited(response.drain<void>().catchError((Object _) {}));
          return;
        }
        if (response.statusCode == 200) {
          opened = true;
          // Its first word of the room is what's so (heard, _greet).
          greeting = true;
          await _read(response.transform(utf8.decoder));
        } else {
          await response.drain<void>().catchError((Object _) {});
        }
      } on Object {
        // Dropped; opened again below.
      }
      if (!live()) return;
      _gone();
      // A stream that was open is opened again at once (the service closes each after a few
      // minutes); one that couldn't be is tried again later and later, up to a minute.
      wait = opened ? const Duration(seconds: 1) : (wait * 2 > _most ? _most : wait * 2);
      await Future<void>.delayed(wait);
      if (opened) wait = const Duration(seconds: 2);
    }
  }

  static const _most = Duration(minutes: 1);

  // Reads events until the stream ends. Something comes every 20 s at least; nothing for 50 s is a
  // connection gone quiet, which is let go.
  Future<void> _read(Stream<String> text) {
    final done = _reading = Completer<void>();
    var buffer = '', name = '', data = '';
    void quiet() {
      _quiet?.cancel();
      _quiet = Timer(
        const Duration(seconds: 50),
        () => unawaited(
          _lines?.cancel().then((_) {
            if (!done.isCompleted) done.complete();
          }),
        ),
      );
    }

    quiet();
    _lines = text.listen(
      (chunk) {
        quiet();
        buffer += chunk;
        int at;
        while ((at = buffer.indexOf('\n')) >= 0) {
          final line = buffer.substring(0, at).replaceAll('\r', '');
          buffer = buffer.substring(at + 1);
          if (line.isEmpty) {
            if (name.isNotEmpty) heard(name, data);
            name = data = '';
          } else if (line.startsWith('event:')) {
            name = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            data += line.substring(5).trim();
          }
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object _) {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
    return done.future;
  }

  void _gone() => _quiet?.cancel();

  // One event from the service.
  @visibleForTesting
  void heard(String name, String data) {
    final Map<String, dynamic> m;
    try {
      m = jsonDecode(data) as Map<String, dynamic>;
    } on Object {
      return;
    }
    if (m['now'] case final num now) clock.heard(now.toInt());
    switch (name) {
      case 'hello':
        me = m['device'] as String?;
        myName = m['name'] as String?;
      case 'room':
        final next = Room.from(m['room']);
        if (greeting) return _greet(next);
        // A room left here: what's still on its way of it is let go.
        if (next != null && next.code == _left) return;
        // A change made here, come back: its answer said it already.
        if (next?.change case final id? when _mine.contains(id)) return;
        _fromStream(next);
      // The titles with no source changed, or this is the version as the stream opens.
      case 'hidden':
        HiddenTitles.shared.heard(m['version'] as String?);
    }
  }

  // The stream just opened: its word of the room is what's so, whatever was heard before (events
  // missed while it was closed, the room gone in a restart). A room left here but still listed
  // (the leave lost on the way) is left again.
  @visibleForTesting
  bool greeting = false;

  void _greet(Room? next) {
    greeting = false;
    if (next != null && next.code == _left) {
      unawaited(_post('/v1/rooms/leave', {'code': next.code}).then((_) {}, onError: (Object _) {}));
      return;
    }
    _held = null;
    room.value = next;
  }

  // The room left here, whose news is let go until another is joined or started.
  String? _left;
  // Which ask to start, join or leave is the newest: an answer to an older one isn't taken.
  int _asked = 0;
  // The ids of changes made here lately.
  final _mine = <String>{};
  int _changes = 0;
  final _session = DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  // ---- Asking the service ----

  // A room started for what's playing here; null with what went wrong said.
  Future<({Room? room, String? error})> start({
    required String slug,
    String? ep,
    String title = '',
    required double position,
    required bool playing,
  }) => _room('/v1/rooms', {
    'slug': slug,
    'ep': ?ep,
    'title': title,
    'position': position,
    'playing': playing,
  });

  Future<({Room? room, String? error})> join(String code) =>
      _room('/v1/rooms/join', {'code': code});

  // Started or joined: [room] null with [error] null when a newer ask (or leaving) came first.
  Future<({Room? room, String? error})> _room(String path, Map<String, Object?> body) async {
    final asked = ++_asked;
    _left = null;
    final Answer a;
    try {
      a = await _post(path, body);
    } on Object {
      return (
        room: null,
        error: asked == _asked ? 'Watcher couldn’t be reached. Try again.' : null,
      );
    }
    if (asked != _asked) return (room: null, error: null);
    if (!a.ok) {
      final said = (a.data['error'] as Map?)?['message'] as String?;
      return (room: null, error: said ?? 'Watcher couldn’t be reached. Try again.');
    }
    final found = Room.from(a.data['room']);
    _held = null;
    room.value = found;
    return (room: found, error: null);
  }

  // A POST, its round trip measured against the service's clock.
  Future<Answer> _post(String path, Map<String, Object?> body) async {
    final sent = clock.local;
    final a = await (postFor?.call(path, body) ?? app.api.send('POST', path, body: body));
    if (a.data['now'] case final num now) {
      clock.trip(sent: sent, received: clock.local, serverNow: now.toInt());
    }
    return a;
  }

  // A room's state as the service last said it, unless what's here is newer: the answer to a
  // change made here can come after the live stream's word of a later change by someone else,
  // and taking it would put the room back. Another room (or none before) is always taken.
  @visibleForTesting
  void take(Room? next) {
    final now = room.value;
    if (next != null && now != null && next.code == now.code && next.version < now.version) {
      return;
    }
    room.value = next;
  }

  // Changes made here not yet answered, and the newest state of the room heard meanwhile. The
  // stream's word of an earlier change made here (or the answer to one) can come after a later
  // one is made: taken then, it would put the film back where it was, or play it again just after
  // it was paused here. So while one is out, what's heard of the same room is held, and the
  // newest of it taken once all are answered (another member's later change still counts).
  int _out = 0;
  Room? _held;

  void _fromStream(Room? next) {
    final now = room.value;
    if (_out > 0 && next != null && now != null && next.code == now.code) {
      _hold(next);
      return;
    }
    take(next);
  }

  void _hold(Room next) {
    final held = _held;
    if (held == null || held.code != next.code || next.version >= held.version) _held = next;
  }

  void _settled() {
    if (_out > 0) return;
    final held = _held;
    _held = null;
    if (held != null && room.value?.code == held.code) take(held);
  }

  // How a change is sent: the service, or a test's stand-in.
  @visibleForTesting
  Future<Answer> Function(String path, Map<String, Object?> body)? postFor;

  Future<void> leave() async {
    final r = room.value;
    _asked++;
    _held = null;
    room.value = null;
    if (r == null) return;
    _left = r.code;
    try {
      await _post('/v1/rooms/leave', {'code': r.code});
    } on Object {
      // Left here all the same; the stream's next greeting says if the service missed it.
    }
  }

  // How this copy is doing, for the others to see (and the room to wait for, just after a
  // change): 'loading', 'ready' or 'behind', at [position].
  Future<void> status(String state, double position) async {
    final r = room.value;
    if (r == null) return;
    try {
      await _post('/v1/rooms/status', {'code': r.code, 'state': state, 'pos': position});
    } on Object {
      // Said again at the next change of state.
    }
  }

  // Playing or paused at [position], or on to another title or episode, for the whole room.
  Future<void> move({
    required bool playing,
    required double position,
    String? slug,
    String? ep,
    String? title,
  }) async {
    final r = room.value;
    if (r == null) return;
    final id = '$_session-${++_changes}';
    _mine.add(id);
    if (_mine.length > 32) _mine.remove(_mine.first);
    final body = <String, dynamic>{
      'code': r.code,
      'change': id,
      'playing': playing,
      'position': position,
      'slug': ?slug,
      if (slug != null) 'ep': ep,
      if (slug != null) 'title': ?title,
    };
    _out++;
    final Answer a;
    try {
      a = await _post('/v1/rooms/state', body);
    } on Object {
      _out--;
      return _settled();
    }
    _out--;
    // Left, or moved to another room, while it was said: that's what counts now.
    if (room.value?.code != r.code || _left == r.code) return _settled();
    if (a.ok) {
      if (Room.from(a.data['room']) case final next?) _hold(next);
    }
    // The room went (closed after everyone left, or the service restarted).
    if (a.http == 404) {
      _held = null;
      room.value = null;
      return;
    }
    _settled();
  }
}
