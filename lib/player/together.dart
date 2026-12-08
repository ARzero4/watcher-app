// Play on another of my devices, and watch together, as the app sees them (the service's side
// is server/src/together.js). Each signed-in app keeps one stream open to the service
// (GET /v1/live, Server-Sent Events): through it the app hears which of the person's other
// devices are on, what one of them asks of it (open a title at a place, play, pause, skip,
// the next episode, the volume, subtitles), how a device it steers is playing, and what the
// room it's in does. What it asks or says goes as small POSTs. Nothing reaches another device
// directly: no address on the home network is ever used.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:window_manager/window_manager.dart';

import '../app.dart';
import '../data/hidden.dart';
import '../design/tokens.dart' show onTv;
import '../shell/router.dart';
import 'room_sync.dart';
import 'streams.dart' show watchHref;
import 'system_media.dart';

// One of the person's other devices that is on.
class LiveDevice {
  const LiveDevice({required this.id, required this.label, required this.kind});

  factory LiveDevice.from(Map<String, dynamic> m) =>
      LiveDevice(id: '${m['id']}', label: '${m['label'] ?? ''}', kind: '${m['kind'] ?? 'pc'}');

  final String id, label;
  // 'pc', 'phone' or 'tv'.
  final String kind;

  String get name => label.isNotEmpty
      ? label
      : switch (kind) {
          'tv' => 'TV',
          'phone' => 'Phone',
          _ => 'Computer',
        };
}

// How a device being steered says it's playing.
class DeviceStatus {
  const DeviceStatus({
    this.slug,
    this.ep,
    this.title = '',
    this.position = 0,
    this.duration = 0,
    this.playing = false,
    this.volume,
    this.subtitles,
    this.hasNext = false,
    this.at = 0,
    this.skip = 10,
    this.skipOffer,
    this.sounds = const [],
    this.sound,
    this.subtitleLangs = const [],
    this.subtitleLang,
  });

  static List<({String id, String label})> _choices(Object? list) => [
    for (final c in (list is List ? list : const []))
      if (c is Map) (id: '${c['id']}', label: '${c['label']}'),
  ];

  factory DeviceStatus.from(Map<String, dynamic> m) => DeviceStatus(
    slug: m['slug'] as String?,
    ep: m['ep'] as String?,
    title: '${m['title'] ?? ''}',
    position: (m['position'] as num?)?.toDouble() ?? 0,
    duration: (m['duration'] as num?)?.toDouble() ?? 0,
    playing: m['playing'] == true,
    volume: (m['volume'] as num?)?.toDouble(),
    subtitles: m['subtitles'] as bool?,
    hasNext: m['hasNext'] == true,
    at: (m['at'] as num?)?.toInt() ?? 0,
    skip: (m['skip'] as num?)?.toInt() ?? 10,
    skipOffer: m['skipOffer'] as String?,
    sounds: _choices(m['sounds']),
    sound: m['sound'] as String?,
    subtitleLangs: _choices(m['subtitleLangs']),
    subtitleLang: m['subtitleLang'] as String?,
  );

  final String? slug, ep;
  final String title;
  final double position, duration;
  final bool playing, hasNext;
  final double? volume;
  final bool? subtitles;
  // When it was said, by the service's clock.
  final int at;
  // Its own "Skip by", in seconds, and the intro or recap it offers to skip now.
  final int skip;
  final String? skipOffer;
  // Its sound tracks and subtitle languages, and those in use (subtitles '' when off).
  final List<({String id, String label})> sounds, subtitleLangs;
  final String? sound, subtitleLang;

  Map<String, Object?> toJson() => {
    'slug': ?slug,
    'ep': ?ep,
    'title': title,
    'position': position,
    'duration': duration,
    'playing': playing,
    'volume': ?volume,
    'subtitles': ?subtitles,
    'hasNext': hasNext,
    'skip': skip,
    'skipOffer': ?skipOffer,
    'sounds': [
      for (final c in sounds) {'id': c.id, 'label': c.label},
    ],
    'sound': ?sound,
    'subtitleLangs': [
      for (final c in subtitleLangs) {'id': c.id, 'label': c.label},
    ],
    'subtitleLang': ?subtitleLang,
  };

  // Where it is by now, moved on while it plays.
  double positionAt(int serverNow) {
    final at = roomPlace(playing: playing, position: position, at: this.at, serverNow: serverNow);
    return duration > 0 && at > duration ? duration : at;
  }
}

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
      members: [
        for (final x in (m['members'] as List? ?? const []))
          if (x is Map) (name: '${x['name']}', on: x['on'] == true),
      ],
    );
  }

  final String code, slug, title;
  final String? ep, by, host;
  final bool playing;
  final double position;
  final int at, version;
  final List<({String name, bool on})> members;

  // Where the room's film is now, by the service's clock.
  double placeAt(int serverNow) =>
      roomPlace(playing: playing, position: position, at: at, serverNow: serverNow);

  // Whether it's playing [slug] and [ep].
  bool plays(String slug, String? ep) => this.slug == slug && this.ep == ep;
}

// What the player playing now does for the live stream: answer a device that steers it, and say
// how it's playing.
abstract interface class LivePlayer {
  void onRemote(Map<String, dynamic> command);
}

class Live {
  Live._();
  static final shared = Live._();

  // The person's other devices that are on, and how each one this device steers is playing.
  final devices = ValueNotifier<List<LiveDevice>>(const []);
  final statuses = ValueNotifier<Map<String, DeviceStatus>>(const {});
  // The room this person is in, as the service last said.
  final room = ValueNotifier<Room?>(null);
  // Reactions in the room as they come.
  final reactions = StreamController<({String name, String reaction})>.broadcast();
  final clock = ServerClock();
  // This device's id, as the service knows it, and the person's name.
  String? me;
  String? myName;
  AppRouter? _router;
  // The newest player open, which a steering device's commands go to.
  LivePlayer? player;
  // The device this one last handed a film to (Play on), whose remote can be opened again.
  String? remoteFor;
  // Steered by another device lately: the player says how it's playing while this lasts.
  DateTime steeredUntil = DateTime(2000);
  bool get steered => DateTime.now().isBefore(steeredUntil);

  bool _running = false;
  StreamSubscription<String>? _lines;
  Timer? _quiet;
  // Which run of the loop is the live one: a loop from before end() that wakes from a wait after
  // begin() started another sees it isn't, and stops, so there's never two streams open (each
  // command would be done twice).
  int _run = 0;
  // The stream being read now, ended at once by end().
  Completer<void>? _reading;

  // From the shell, once the app is signed in: keeps the stream open from now on, opening it
  // again when it closes or the connection drops.
  void begin(AppRouter router) {
    _router = router;
    // Tests have no service to keep a stream open to.
    if (_running || Platform.environment.containsKey('FLUTTER_TEST')) return;
    _running = true;
    unawaited(_loop(++_run));
  }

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
    me = null;
    myName = null;
    remoteFor = null;
    devices.value = const [];
    statuses.value = const {};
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

  void _gone() {
    _quiet?.cancel();
    devices.value = const [];
  }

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
      case 'devices':
        devices.value = [
          for (final d in (m['devices'] as List? ?? const []))
            if (d is Map<String, dynamic>) LiveDevice.from(d),
        ];
        // A device gone is no longer steered.
        final on = {for (final d in devices.value) d.id};
        statuses.value = {
          for (final e in statuses.value.entries)
            if (on.contains(e.key)) e.key: e.value,
        };
        for (final d in (m['devices'] as List? ?? const [])) {
          if (d is Map<String, dynamic> && d['status'] is Map<String, dynamic>) {
            statuses.value = {
              ...statuses.value,
              '${d['id']}': DeviceStatus.from(d['status'] as Map<String, dynamic>),
            };
          }
        }
      case 'status':
        if (m['status'] is Map<String, dynamic>) {
          statuses.value = {
            ...statuses.value,
            '${m['from']}': DeviceStatus.from(m['status'] as Map<String, dynamic>),
          };
        }
      case 'command':
        if (m['command'] is Map<String, dynamic>) _command(m['command'] as Map<String, dynamic>);
      case 'room':
        take(Room.from(m['room']));
      case 'reaction':
        reactions.add((name: '${m['name']}', reaction: '${m['reaction']}'));
      // The titles with no source changed, or this is the version as the stream opens.
      case 'hidden':
        HiddenTitles.shared.heard(m['version'] as String?);
    }
  }

  // Asked by another of the person's devices.
  void _command(Map<String, dynamic> c) {
    steeredUntil = DateTime.now().add(const Duration(minutes: 15));
    if (c['type'] == 'open') {
      final slug = c['slug'] as String?;
      final router = _router;
      if (slug == null || router == null) return;
      final at = (c['position'] as num?)?.toDouble() ?? 0;
      final href = watchHref(slug, c['ep'] as String?, {if (at > 0) 't': at.toStringAsFixed(1)});
      // Over a film playing here, in its place; otherwise as Play would.
      router.go(href, replace: router.path.startsWith('/watch/'));
      unawaited(_comeForward('${c['title'] ?? ''}', href));
      return;
    }
    player?.onRemote(c);
  }

  // Watcher isn't what's showing (minimised, behind another window, or left on a phone or TV):
  // a computer's window comes back and to the front, as far as the system lets it (Windows may
  // only flash it in the taskbar); Android doesn't let an app come forward by itself, so a
  // notification asks for a tap that opens it at the film.
  Future<void> _comeForward(String title, String place) async {
    final showing = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    try {
      if (Platform.isAndroid) {
        if (!showing) await SystemMedia.shared.askToOpen(title, place);
      } else if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
        if (await windowManager.isMinimized()) await windowManager.restore();
        await windowManager.show();
        await windowManager.focus();
      }
    } on Object {
      // Left where it is; the film is open in it all the same.
    }
  }

  // ---- Asking the service ----

  // Asks [to] (one of [devices]) to do [command]; false when it couldn't be reached.
  Future<bool> send(String to, Map<String, Object?> command) async =>
      (await app.api.send('POST', '/v1/live/command', body: {'to': to, ...command})).ok;

  Future<void> tell(DeviceStatus status) async {
    await app.api.send('POST', '/v1/live/status', body: status.toJson());
  }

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

  Future<({Room? room, String? error})> _room(String path, Map<String, Object?> body) async {
    final a = await app.api.send('POST', path, body: body);
    if (a.data['now'] case final num now) clock.heard(now.toInt());
    if (!a.ok) {
      final said = (a.data['error'] as Map?)?['message'] as String?;
      return (room: null, error: said ?? 'Watcher couldn’t be reached. Try again.');
    }
    final found = Room.from(a.data['room']);
    room.value = found;
    return (room: found, error: null);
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

  Future<void> leave() async {
    final r = room.value;
    room.value = null;
    if (r != null) await app.api.send('POST', '/v1/rooms/leave', body: {'code': r.code});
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
    final a = await app.api.send(
      'POST',
      '/v1/rooms/state',
      body: {
        'code': r.code,
        'playing': playing,
        'position': position,
        'slug': ?slug,
        if (slug != null) 'ep': ep,
        if (slug != null) 'title': ?title,
      },
    );
    if (a.data['now'] case final num now) clock.heard(now.toInt());
    // Left, or moved to another room, while it was said: that's what counts now.
    if (room.value?.code != r.code) return;
    if (a.ok) {
      if (Room.from(a.data['room']) case final next?) take(next);
    }
    // The room went (closed after everyone left, or the service restarted).
    if (a.http == 404) room.value = null;
  }

  Future<void> react(String reaction) async {
    final r = room.value;
    if (r == null) return;
    await app.api.send('POST', '/v1/rooms/react', body: {'code': r.code, 'reaction': reaction});
  }
}

// The reactions a room offers, as the service lists them.
const roomReactions = ['👍', '😂', '😮', '😢', '❤️', '🔥'];
