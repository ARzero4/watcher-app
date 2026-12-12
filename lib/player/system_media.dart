// The system's own media controls for the film playing: headphone and Bluetooth buttons, the
// lock screen, a watch or a car and a TV remote's media keys on Android (MediaControls.kt);
// the media keys and the volume overlay's controls on Windows (windows/runner/media_controls);
// media keys and the desktop's media controls on Linux (MPRIS, here over D-Bus). The player says
// what's playing; presses come back as commands, also when Watcher isn't in front. Headphones
// taken out come back too, for the player to pause.
import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter/services.dart';

enum MediaKey { play, pause, toggle, next, previous, forward, rewind, seek }

class MediaCommand {
  const MediaCommand(this.key, [this.position]);

  final MediaKey key;
  // Where to go, for [MediaKey.seek].
  final Duration? position;

  static MediaCommand? fromMap(Object? args) {
    if (args is! Map) return null;
    final key = switch (args['key']) {
      'play' => MediaKey.play,
      'pause' => MediaKey.pause,
      'toggle' => MediaKey.toggle,
      'next' => MediaKey.next,
      'previous' => MediaKey.previous,
      'forward' => MediaKey.forward,
      'rewind' => MediaKey.rewind,
      'seek' => MediaKey.seek,
      _ => null,
    };
    if (key == null) return null;
    final at = args['position'];
    return MediaCommand(key, at is num ? Duration(milliseconds: at.round()) : null);
  }
}

class NowPlaying {
  const NowPlaying({
    required this.title,
    this.subtitle = '',
    this.duration = Duration.zero,
    this.position = Duration.zero,
    this.playing = false,
    this.hasNext = false,
    this.hasPrevious = false,
    this.rate = 1,
  });

  final String title;
  // The episode, or the year and director.
  final String subtitle;
  final Duration duration, position;
  final bool playing, hasNext, hasPrevious;
  // The playing speed (1.5 for 1.5×), by which the system moves the position on by itself.
  final double rate;

  // Where the film is [later] after this was told: moved on at its speed while playing, and no
  // further than its end.
  Duration positionAfter(Duration later) {
    if (!playing || later <= Duration.zero) return position;
    final at = position + later * rate;
    return duration > Duration.zero && at > duration ? duration : at;
  }

  Map<String, Object> toMap() => {
    'title': title,
    'subtitle': subtitle,
    'duration': duration.inMilliseconds,
    'position': position.inMilliseconds,
    'playing': playing,
    'hasNext': hasNext,
    'hasPrevious': hasPrevious,
    'rate': rate,
  };

  bool sameAs(NowPlaying o) =>
      title == o.title &&
      subtitle == o.subtitle &&
      duration == o.duration &&
      playing == o.playing &&
      hasNext == o.hasNext &&
      hasPrevious == o.hasPrevious &&
      rate == o.rate;
}

abstract class SystemMedia {
  SystemMedia();

  static SystemMedia shared = Platform.isAndroid || Platform.isWindows
      ? _Channel()
      : Platform.isLinux
      ? _Mpris()
      : _None();

  final _commands = StreamController<MediaCommand>.broadcast();
  final _out = StreamController<void>.broadcast();

  Stream<MediaCommand> get commands => _commands.stream;
  // Headphones unplugged, a Bluetooth headset gone, or the speakers changed.
  Stream<void> get headphonesOut => _out.stream;

  // Whether the system's controls take the keyboard's media keys themselves, so the player's own
  // key handling leaves them alone rather than acting on each press twice.
  bool get takesMediaKeys => false;

  NowPlaying? _shown;
  DateTime _at = DateTime(0);

  // What's playing. The same thing again is sent only as the position drifts (every 10 s), since
  // the system works the position out from when it was told, or when it's somewhere else than
  // that works out to (a seek, a pause to load), so the system's position is never far off.
  Future<void> show(NowPlaying now) async {
    final last = _shown;
    final since = DateTime.now().difference(_at);
    final drift = since > const Duration(seconds: 10);
    final jumped =
        last != null &&
        (last.positionAfter(since) - now.position).abs() > const Duration(seconds: 2);
    if (last != null && last.sameAs(now) && !drift && !jumped) return;
    _shown = now;
    _at = DateTime.now();
    await send(now);
  }

  Future<void> clear() async {
    if (_shown == null) return;
    _shown = null;
    await remove();
  }

  Future<void> send(NowPlaying now);
  Future<void> remove();

  // Another app's short sound plays over the film, which should be quieter meanwhile.
  final ducked = ValueNotifier<bool>(false);

  void heard(MediaCommand c) => _commands.add(c);
  void out() => _out.add(null);
}

class _None extends SystemMedia {
  @override
  Future<void> send(NowPlaying now) async {}

  @override
  Future<void> remove() async {}
}

// Android and Windows, whose own code holds the controls.
class _Channel extends SystemMedia {
  _Channel() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'command':
          final c = MediaCommand.fromMap(call.arguments);
          if (c != null) heard(c);
        case 'headphonesOut':
          out();
        // Android 7 and before: another app's short sound, which the player plays quieter for
        // (Android 8 on does that by itself).
        case 'duck':
          ducked.value = call.arguments == true;
      }
      return null;
    });
  }

  static const _channel = MethodChannel('watcher/media');

  @override
  bool get takesMediaKeys => Platform.isWindows && _shown != null;

  Future<void> _call(String method, [Object? args]) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on PlatformException {
      // The system refused; the player still works by its own keys.
    } on MissingPluginException {
      // An older build without the controls.
    }
  }

  @override
  Future<void> send(NowPlaying now) => _call('show', now.toMap());

  @override
  Future<void> remove() => _call('clear');
}

// Linux: MPRIS, which the desktop's media keys and media controls speak.
class _Mpris extends SystemMedia {
  _Mpris([DBusClient Function()? connect]) : _connect = connect ?? DBusClient.session;

  final DBusClient Function() _connect;
  DBusClient? _bus;
  _Player? _player;
  String? _name;
  Future<void>? _starting;
  // When the bus last couldn't be reached: tried again a minute on, not at every update.
  DateTime? _failed;
  // Updates and removal one after another, so an update never goes out on a bus being closed.
  Future<void> _queue = Future.value();

  static const _base = 'org.mpris.MediaPlayer2.watcher';

  Future<void> _inTurn(Future<void> Function() f) {
    final next = _queue.then((_) => f()).catchError((Object _) {
      // The bus dropped: the next update connects again.
      _drop();
    });
    _queue = next;
    return next;
  }

  void _drop() {
    final bus = _bus;
    _bus = null;
    _player = null;
    _name = null;
    _starting = null;
    if (bus != null) unawaited(bus.close().catchError((Object _) {}));
  }

  Future<_Player?> _ready() async {
    if (_player != null) return _player;
    final failed = _failed;
    if (failed != null && DateTime.now().difference(failed) < const Duration(minutes: 1)) {
      return null;
    }
    _starting ??= () async {
      DBusClient? bus;
      try {
        bus = _connect();
        final player = _Player(this);
        await bus.registerObject(player);
        // Another Watcher may hold the plain name: this one takes its own, as MPRIS allows.
        var name = _base;
        var reply = await bus.requestName(name, flags: {DBusRequestNameFlag.doNotQueue});
        if (reply != DBusRequestNameReply.primaryOwner &&
            reply != DBusRequestNameReply.alreadyOwner) {
          name = '$_base.instance$pid';
          reply = await bus.requestName(name, flags: {DBusRequestNameFlag.doNotQueue});
          if (reply != DBusRequestNameReply.primaryOwner &&
              reply != DBusRequestNameReply.alreadyOwner) {
            throw StateError('MPRIS name taken');
          }
        }
        _bus = bus;
        _player = player;
        _name = name;
        _failed = null;
      } on Object {
        // No session bus (a bare window manager): the player's own keys still work.
        if (bus != null) unawaited(bus.close().catchError((Object _) {}));
        _failed = DateTime.now();
        _starting = null;
      }
    }();
    await _starting;
    return _player;
  }

  @override
  Future<void> send(NowPlaying now) => _inTurn(() async => (await _ready())?.update(now));

  @override
  Future<void> remove() => _inTurn(() async {
    final player = _player, bus = _bus, name = _name;
    if (player == null) return;
    try {
      await player.update(null);
      if (bus != null && name != null) await bus.releaseName(name);
    } finally {
      _drop();
    }
  });
}

// The Linux controls, over [connect]'s bus rather than the session's.
@visibleForTesting
SystemMedia mprisOver(DBusClient Function() connect) => _Mpris(connect);

class _Player extends DBusObject {
  _Player(this.owner) : super(DBusObjectPath('/org/mpris/MediaPlayer2'));

  final _Mpris owner;
  NowPlaying? now;

  static const _root = 'org.mpris.MediaPlayer2';
  static const _player = 'org.mpris.MediaPlayer2.Player';
  static final _track = DBusObjectPath('/dev/abhiman/watcher/film');

  // When [now] was told, so the position asked for later is where the film is by then.
  DateTime _told = DateTime.now();

  Duration get _position => now?.positionAfter(DateTime.now().difference(_told)) ?? Duration.zero;

  // MPRIS keeps the position out of PropertiesChanged: the system moves it on by itself, at the
  // rate. Only a jump (a skip, a seek, another film) is told, by Seeked, so it isn't shown
  // jumping back and forth at each update.
  Future<void> update(NowPlaying? next) async {
    final before = now == null ? null : _position;
    final sameFilm = now != null && next != null && now!.title == next.title;
    now = next;
    _told = DateTime.now();
    await emitPropertiesChanged(
      _player,
      changedProperties: _playerProperties()..remove('Position'),
    );
    if (next != null && before != null && jumped(before, next.position, sameFilm: sameFilm)) {
      await emitSignal(_player, 'Seeked', [DBusInt64(next.position.inMicroseconds)]);
    }
  }

  // Whether the film moved from where it was expected to be ([expected]) to [at] by a jump,
  // rather than by playing on: more than a second and a half apart, or another film.
  static bool jumped(Duration expected, Duration at, {bool sameFilm = true}) =>
      !sameFilm || (at - expected).abs() > const Duration(milliseconds: 1500);

  Map<String, DBusValue> _rootProperties() => {
    'CanQuit': const DBusBoolean(false),
    'CanRaise': const DBusBoolean(false),
    'HasTrackList': const DBusBoolean(false),
    'Identity': const DBusString('Watcher'),
    'DesktopEntry': const DBusString('watcher'),
    'SupportedUriSchemes': DBusArray.string(const []),
    'SupportedMimeTypes': DBusArray.string(const []),
  };

  Map<String, DBusValue> _playerProperties() {
    final n = now;
    return {
      'PlaybackStatus': DBusString(
        n == null
            ? 'Stopped'
            : n.playing
            ? 'Playing'
            : 'Paused',
      ),
      'Rate': DBusDouble(n?.rate ?? 1),
      'MinimumRate': const DBusDouble(0.25),
      'MaximumRate': const DBusDouble(4),
      'Volume': const DBusDouble(1),
      'Position': DBusInt64(_position.inMicroseconds),
      'Metadata': DBusDict.stringVariant({
        'mpris:trackid': _track,
        if (n != null) 'xesam:title': DBusString(n.title),
        if (n != null && n.subtitle.isNotEmpty) 'xesam:album': DBusString(n.subtitle),
        if (n != null) 'mpris:length': DBusInt64(n.duration.inMicroseconds),
      }),
      'CanGoNext': DBusBoolean(n?.hasNext ?? false),
      'CanGoPrevious': DBusBoolean(n?.hasPrevious ?? false),
      'CanPlay': DBusBoolean(n != null),
      'CanPause': DBusBoolean(n != null),
      'CanSeek': DBusBoolean(n != null),
      'CanControl': const DBusBoolean(true),
    };
  }

  @override
  List<DBusIntrospectInterface> introspect() => [
    DBusIntrospectInterface(
      _root,
      methods: [DBusIntrospectMethod('Raise'), DBusIntrospectMethod('Quit')],
      properties: [
        for (final e in _rootProperties().entries)
          DBusIntrospectProperty(e.key, e.value.signature, access: DBusPropertyAccess.read),
      ],
    ),
    DBusIntrospectInterface(
      _player,
      methods: [
        for (final m in ['Next', 'Previous', 'Pause', 'PlayPause', 'Stop', 'Play'])
          DBusIntrospectMethod(m),
        DBusIntrospectMethod(
          'Seek',
          args: [
            DBusIntrospectArgument(DBusSignature('x'), DBusArgumentDirection.in_, name: 'Offset'),
          ],
        ),
        DBusIntrospectMethod(
          'SetPosition',
          args: [
            DBusIntrospectArgument(DBusSignature('o'), DBusArgumentDirection.in_, name: 'TrackId'),
            DBusIntrospectArgument(DBusSignature('x'), DBusArgumentDirection.in_, name: 'Position'),
          ],
        ),
      ],
      signals: [
        DBusIntrospectSignal(
          'Seeked',
          args: [
            DBusIntrospectArgument(DBusSignature('x'), DBusArgumentDirection.out, name: 'Position'),
          ],
        ),
      ],
      properties: [
        for (final e in _playerProperties().entries)
          DBusIntrospectProperty(e.key, e.value.signature, access: DBusPropertyAccess.read),
      ],
    ),
  ];

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall call) async {
    if (call.interface == _root) return DBusMethodSuccessResponse();
    if (call.interface != _player) return DBusMethodErrorResponse.unknownInterface();
    final key = switch (call.name) {
      'Play' => MediaKey.play,
      'Pause' || 'Stop' => MediaKey.pause,
      'PlayPause' => MediaKey.toggle,
      'Next' => MediaKey.next,
      'Previous' => MediaKey.previous,
      _ => null,
    };
    if (key != null) {
      owner.heard(MediaCommand(key));
      return DBusMethodSuccessResponse();
    }
    if (call.name == 'Seek' && call.values.isNotEmpty) {
      final by = Duration(microseconds: call.values.first.asInt64());
      final at = _position + by;
      owner.heard(MediaCommand(MediaKey.seek, at < Duration.zero ? Duration.zero : at));
      return DBusMethodSuccessResponse();
    }
    if (call.name == 'SetPosition' && call.values.length == 2) {
      owner.heard(MediaCommand(MediaKey.seek, Duration(microseconds: call.values[1].asInt64())));
      return DBusMethodSuccessResponse();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async {
    final all = interface == _root ? _rootProperties() : _playerProperties();
    final value = all[name];
    return value == null
        ? DBusMethodErrorResponse.unknownProperty()
        : DBusGetPropertyResponse(value);
  }

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) async =>
      DBusGetAllPropertiesResponse(
        interface == _root
            ? _rootProperties()
            : interface == _player
            ? _playerProperties()
            : const {},
      );
}
