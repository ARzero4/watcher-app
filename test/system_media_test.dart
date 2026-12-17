// What the system's media controls are told, and what their presses become.
import 'dart:io' show Platform, pid;

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/system_media.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('presses from Android, Windows and Linux become the player\'s commands', () {
    expect(MediaCommand.fromMap({'key': 'play'})?.key, MediaKey.play);
    expect(MediaCommand.fromMap({'key': 'next'})?.key, MediaKey.next);
    final seek = MediaCommand.fromMap({'key': 'seek', 'position': 61500});
    expect(seek?.key, MediaKey.seek);
    expect(seek?.position, const Duration(milliseconds: 61500));
    expect(MediaCommand.fromMap({'key': 'eject'}), isNull);
    expect(MediaCommand.fromMap('play'), isNull);
  });

  test('the same film is told again only as its position drifts', () {
    const a = NowPlaying(title: 'Dark', subtitle: 'Season 1, episode 2', playing: true);
    expect(
      a.sameAs(const NowPlaying(title: 'Dark', subtitle: 'Season 1, episode 2', playing: true)),
      isTrue,
    );
    expect(a.sameAs(const NowPlaying(title: 'Dark', subtitle: 'Season 1, episode 2')), isFalse);
    expect(a.toMap()['duration'], 0);
  });

  test('the position moves on at the film’s speed while it plays, to its end', () {
    const playing = NowPlaying(
      title: 'Heat',
      duration: Duration(minutes: 170),
      position: Duration(minutes: 10),
      playing: true,
      rate: 1.5,
    );
    expect(playing.positionAfter(const Duration(seconds: 10)), const Duration(seconds: 615));
    expect(playing.positionAfter(const Duration(hours: 3)), const Duration(minutes: 170));
    const paused = NowPlaying(title: 'Heat', position: Duration(minutes: 10));
    expect(paused.positionAfter(const Duration(seconds: 10)), const Duration(minutes: 10));
    expect(playing.sameAs(const NowPlaying(title: 'Heat', playing: true)), isFalse);
  });

  test(
    'on Windows and Android the controls are a channel both ways',
    // On Linux they go over D-Bus (MPRIS) instead, tested below.
    skip: Platform.isLinux ? 'Linux uses MPRIS, not the channel' : null,
    () async {
      // This test runs on a computer, so the channel is the one used there.
      const channel = MethodChannel('watcher/media');
      final sent = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          sent.add(call);
          return null;
        },
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final media = SystemMedia.shared;
      const now = NowPlaying(title: 'Heat', subtitle: '1995', playing: true);
      await media.show(now);
      await media.show(now);
      expect(sent.map((c) => c.method), ['show']);
      expect((sent.single.arguments as Map)['title'], 'Heat');
      // A seek is told at once, not up to 10 s later.
      await media.show(
        const NowPlaying(
          title: 'Heat',
          subtitle: '1995',
          playing: true,
          position: Duration(minutes: 30),
        ),
      );
      expect(sent.map((c) => c.method), ['show', 'show']);
      sent.removeLast();

      final heard = <MediaKey>[];
      final sub = media.commands.listen((c) => heard.add(c.key));
      var out = 0;
      final outSub = media.headphonesOut.listen((_) => out++);
      Future<void> press(String method, [Object? args]) =>
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
            'watcher/media',
            const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
            (_) {},
          );
      // Android 7: quieter while another app's short sound plays, and back after.
      await press('duck', true);
      expect(media.ducked.value, isTrue);
      await press('duck', false);
      expect(media.ducked.value, isFalse);
      await press('command', {'key': 'pause'});
      await press('command', {'key': 'next'});
      await press('headphonesOut');
      await Future<void>.delayed(Duration.zero);
      expect(heard, [MediaKey.pause, MediaKey.next]);
      expect(out, 1);

      await media.clear();
      expect(sent.last.method, 'clear');
      await sub.cancel();
      await outSub.cancel();
    },
  );

  test('Linux: a bus that fails is closed, and not tried again at every update', () async {
    final buses = <_FakeBus>[];
    final media = mprisOver(() {
      final bus = _FakeBus(refuse: true);
      buses.add(bus);
      return bus;
    });
    const now = NowPlaying(title: 'Heat', playing: true);
    await media.show(now);
    expect(buses, hasLength(1));
    expect(buses.single.closed, isTrue, reason: 'a bus that failed is not left open');

    // Tried again only after a while, not at every update.
    await media.show(const NowPlaying(title: 'Heat'));
    expect(buses, hasLength(1));
  });

  test('Linux: the name another Watcher holds is not taken over; removal always resets', () async {
    final buses = <_FakeBus>[];
    final media = mprisOver(() {
      final bus = _FakeBus(taken: true);
      buses.add(bus);
      return bus;
    });
    await media.show(const NowPlaying(title: 'Heat', playing: true));
    expect(buses.single.names, ['org.mpris.MediaPlayer2.watcher.instance$pid']);
    expect(buses.single.closed, isFalse);

    // The bus drops while the controls go: the next film connects afresh.
    buses.single.broken = true;
    await media.clear();
    expect(buses.single.closed, isTrue);
    await media.show(const NowPlaying(title: 'Dark', playing: true));
    expect(buses, hasLength(2));
    expect(buses.last.closed, isFalse);
  });
}

class _FakeBus implements DBusClient {
  _FakeBus({this.refuse = false, this.taken = false});

  final bool refuse;
  final bool taken;
  bool broken = false;
  bool closed = false;
  final names = <String>[];

  @override
  Future<void> registerObject(DBusObject object) async {
    if (refuse) throw StateError('no bus');
  }

  @override
  Future<DBusRequestNameReply> requestName(
    String name, {
    Set<DBusRequestNameFlag> flags = const {},
  }) async {
    if (taken && name == 'org.mpris.MediaPlayer2.watcher') return DBusRequestNameReply.exists;
    names.add(name);
    return DBusRequestNameReply.primaryOwner;
  }

  @override
  Future<DBusReleaseNameReply> releaseName(String name) async {
    if (broken) throw StateError('bus dropped');
    return DBusReleaseNameReply.released;
  }

  @override
  Future<void> close() async => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
