// The system's own media controls for the film playing: headphone and Bluetooth buttons, the
// lock screen, a watch or a car and a TV remote's media keys on Android (MediaControls.kt);
// the media keys and the volume overlay's controls on Windows (windows/runner/media_controls);
// media keys and the desktop's media controls on Linux (MPRIS, here over D-Bus). The player says
// what's playing; presses come back as commands, also when Watcher isn't in front. Headphones
// taken out come back too, for the player to pause.
import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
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
  });

  final String title;
  // The episode, or the year and director.
  final String subtitle;
  final Duration duration, position;
  final bool playing, hasNext, hasPrevious;

  Map<String, Object> toMap() => {
    'title': title,
    'subtitle': subtitle,
    'duration': duration.inMilliseconds,
    'position': position.inMilliseconds,
    'playing': playing,
    'hasNext': hasNext,
    'hasPrevious': hasPrevious,
  };

  bool sameAs(NowPlaying o) =>
      title == o.title &&
      subtitle == o.subtitle &&
      duration == o.duration &&
      playing == o.playing &&
      hasNext == o.hasNext &&
      hasPrevious == o.hasPrevious;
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
  // the system works the position out from when it was told.
  Future<void> show(NowPlaying now) async {
    final last = _shown;
    final drift = DateTime.now().difference(_at) > const Duration(seconds: 10);
    if (last != null && last.sameAs(now) && !drift) return;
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
  DBusClient? _bus;
  _Player? _player;
  Future<void>? _starting;

  Future<_Player?> _ready() async {
    if (_player != null) return _player;
    _starting ??= () async {
      try {
        final bus = DBusClient.session();
        final player = _Player(this);
        await bus.registerObject(player);
        await bus.requestName(
          'org.mpris.MediaPlayer2.watcher',
          flags: {DBusRequestNameFlag.doNotQueue},
        );
        _bus = bus;
        _player = player;
      } on Object {
        // No session bus (a bare window manager): the player's own keys still work.
      }
    }();
    await _starting;
    return _player;
  }

  @override
  Future<void> send(NowPlaying now) async => (await _ready())?.update(now);

  @override
  Future<void> remove() async {
    final player = _player;
    if (player == null) return;
    await player.update(null);
    await _bus?.releaseName('org.mpris.MediaPlayer2.watcher');
    await _bus?.close();
    _bus = null;
    _player = null;
    _starting = null;
  }
}

class _Player extends DBusObject {
  _Player(this.owner) : super(DBusObjectPath('/org/mpris/MediaPlayer2'));

  final _Mpris owner;
  NowPlaying? now;

  static const _root = 'org.mpris.MediaPlayer2';
  static const _player = 'org.mpris.MediaPlayer2.Player';
  static final _track = DBusObjectPath('/dev/abhiman/watcher/film');

  Future<void> update(NowPlaying? next) async {
    now = next;
    await emitPropertiesChanged(_player, changedProperties: _playerProperties());
  }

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
      'Rate': const DBusDouble(1),
      'MinimumRate': const DBusDouble(1),
      'MaximumRate': const DBusDouble(1),
      'Volume': const DBusDouble(1),
      'Position': DBusInt64((n?.position ?? Duration.zero).inMicroseconds),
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
      final at = (now?.position ?? Duration.zero) + by;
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
