// Watch together: each player keeping to the room's place (room_sync.dart).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart' show Answer;
import 'package:watcher/data/hidden.dart';
import 'package:watcher/player/room_sync.dart';
import 'package:watcher/player/together.dart';

void main() {
  test('the room’s place moves on while it plays, and stands while paused', () {
    expect(roomPlace(playing: true, position: 100, at: 10000, serverNow: 12500), 102.5);
    expect(roomPlace(playing: false, position: 100, at: 10000, serverNow: 12500), 100);
    // A clock a little behind the room's moment doesn't go back in the film.
    expect(roomPlace(playing: true, position: 100, at: 10000, serverNow: 9000), 100);
  });

  test('a small gap is left, a larger one nudged, a large one jumped', () {
    var step = keepInStep(expected: 100, position: 100.2, playing: true, rate: 1);
    expect((step.rate, step.seekTo), (1.0, null));
    // Ahead: a little slower; behind: a little faster.
    step = keepInStep(expected: 100, position: 101, playing: true, rate: 1);
    expect((step.rate, step.seekTo), (0.95, null));
    step = keepInStep(expected: 100, position: 99, playing: true, rate: 1);
    expect((step.rate, step.seekTo), (1.05, null));
    // A nudge carries on until the gap is nearly closed.
    step = keepInStep(expected: 100, position: 100.2, playing: true, rate: 0.95);
    expect(step.rate, 0.95);
    step = keepInStep(expected: 100, position: 100.05, playing: true, rate: 0.95);
    expect(step.rate, 1.0);
    // Far off (a pause to load, a late joiner): straight there.
    step = keepInStep(expected: 100, position: 90, playing: true, rate: 1.05);
    expect((step.rate, step.seekTo), (1.0, 100.0));
    // Paused: only a place more than a second off is gone to.
    expect(keepInStep(expected: 100, position: 100.8, playing: false, rate: 1).seekTo, isNull);
    expect(keepInStep(expected: 100, position: 102, playing: false, rate: 1).seekTo, 100);
  });

  test('the service’s clock is read from the least delayed of its last readings', () {
    final clock = ServerClock();
    final here = DateTime.fromMillisecondsSinceEpoch(1000000);
    expect(clock.offset, 0);
    // The service is 5 s ahead; readings arrive 80 ms, 30 ms and 400 ms late.
    clock.heard(1000000 + 5000 - 80, at: here);
    clock.heard(1000000 + 5000 - 30, at: here);
    clock.heard(1000000 + 5000 - 400, at: here);
    expect(clock.offset, 4970);
    expect(clock.now(at: here), 1004970);
  });

  test(
    'the live stream’s events become devices, a remote’s status, the room and reactions',
    () async {
      final live = Live.shared;
      final now = DateTime.now().millisecondsSinceEpoch;
      live.heard('hello', jsonEncode({'device': 'pc1', 'name': 'ravi', 'now': now}));
      expect((live.me, live.myName), ('pc1', 'ravi'));
      live.heard(
        'devices',
        jsonEncode({
          'devices': [
            {'id': 'tv1', 'label': '', 'kind': 'tv', 'status': null},
          ],
          'now': now,
        }),
      );
      expect(live.devices.value.single.name, 'TV');
      live.heard(
        'status',
        jsonEncode({
          'from': 'tv1',
          'status': {
            'slug': 'dark',
            'ep': '1:2',
            'position': 300,
            'duration': 3000,
            'playing': true,
            'at': now - 2000,
          },
          'now': now,
        }),
      );
      final status = live.statuses.value['tv1']!;
      expect(status.slug, 'dark');
      // Two seconds after it was said, playing: two seconds on.
      expect(status.positionAt(now), closeTo(302, 0.01));
      final reactions = <String>[];
      final sub = live.reactions.stream.listen((r) => reactions.add('${r.name} ${r.reaction}'));
      live.heard(
        'room',
        jsonEncode({
          'room': {
            'code': 'ABC234',
            'slug': 'heat',
            'ep': null,
            'playing': false,
            'position': 61,
            'at': now,
            'version': 3,
            'host': 'ravi',
            'members': [
              {'name': 'ravi', 'on': true},
              {'name': 'sita', 'on': false},
            ],
          },
          'now': now,
        }),
      );
      final room = live.room.value!;
      expect(
        (room.code, room.plays('heat', null), room.placeAt(now + 5000)),
        ('ABC234', true, 61.0),
      );
      expect(room.members.map((m) => m.on), [true, false]);
      live.heard('reaction', jsonEncode({'name': 'sita', 'reaction': '😂', 'now': now}));
      await Future<void>.delayed(Duration.zero);
      expect(reactions, ['sita 😂']);
      // The room closed: none.
      live.heard('room', jsonEncode({'room': null, 'now': now}));
      expect(live.room.value, isNull);
      // The TV went off: no longer listed, and its status let go.
      live.heard('devices', jsonEncode({'devices': [], 'now': now}));
      expect(live.statuses.value, isEmpty);
      await sub.cancel();
    },
  );

  test('an older state of the same room never replaces a newer one', () {
    final live = Live.shared;
    addTearDown(() => live.room.value = null);
    String room(String code, int version, {bool playing = true}) => jsonEncode({
      'room': {
        'code': code,
        'slug': 'heat',
        'playing': playing,
        'position': 10,
        'at': 0,
        'version': version,
      },
      'now': 1,
    });
    live.heard('room', room('ABC234', 5, playing: false));
    // The answer to an earlier change arrives after the stream said a later one.
    live.heard('room', room('ABC234', 4));
    expect((live.room.value!.version, live.room.value!.playing), (5, false));
    live.take(Room.from(jsonDecode(room('ABC234', 3))['room']));
    expect(live.room.value!.version, 5);
    // A newer one is taken, and another room whatever its number.
    live.heard('room', room('ABC234', 6));
    expect(live.room.value!.version, 6);
    live.heard('room', room('ZXY987', 1));
    expect((live.room.value!.code, live.room.value!.version), ('ZXY987', 1));
    live.heard('room', jsonEncode({'room': null, 'now': 1}));
    expect(live.room.value, isNull);
  });

  test('signing out lets go of the room and who this is, for the next account', () {
    final live = Live.shared;
    final now = DateTime.now().millisecondsSinceEpoch;
    live.heard('hello', jsonEncode({'device': 'pc1', 'name': 'ravi', 'now': now}));
    live.heard(
      'room',
      jsonEncode({
        'room': {'code': 'ABC234', 'slug': 'heat', 'playing': true, 'version': 2},
        'now': now,
      }),
    );
    expect(live.room.value, isNotNull);
    live.end();
    expect((live.room.value, live.me, live.myName), (null, null, null));
    expect(live.devices.value, isEmpty);
  });

  test('the stream saying the titles with no source changed fetches the new list', () async {
    final asked = <Map<String, String>>[];
    final hidden = HiddenTitles.shared
      ..begin((headers) async {
        asked.add(headers);
        return const Answer(
          http: 200,
          data: {
            'version': 'v2',
            'slugs': ['heat'],
          },
        );
      });
    addTearDown(hidden.reset);
    await hidden.refresh();
    asked.clear();
    Live.shared.heard('hidden', jsonEncode({'version': 'v2', 'now': 1}));
    expect(asked, isEmpty);
    Live.shared.heard('hidden', jsonEncode({'version': 'v3', 'now': 1}));
    await hidden.refresh();
    expect(asked.first, {'if-none-match': '"v2"'});
    expect(hidden.slugs, {'heat'});
  });
}
