// Watch together: each player keeping to the room's place (room_sync.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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

  test('under 0.3 s is left, to 5 s nudged by more for more, past 5 s jumped', () {
    ({double rate, double? seekTo}) at(double position, {double rate = 1, double load = 0}) =>
        keepInStep(expected: 100, position: position, playing: true, rate: rate, loadTime: load);
    expect(at(100.29), (rate: 1.0, seekTo: null));
    expect(at(99.71), (rate: 1.0, seekTo: null));
    // Ahead: a little slower; behind: a little faster; never past 0.95 to 1.05.
    expect(at(100.5).rate, closeTo(0.98, 1e-9));
    expect(at(99.5).rate, closeTo(1.02, 1e-9));
    expect(at(97).rate, closeTo(1.03, 1e-9));
    expect(at(104.9).rate, closeTo(0.951, 1e-9));
    for (final p in [95.1, 96.0, 98.0, 99.0, 101.0, 102.0, 104.0, 104.99]) {
      final rate = at(p).rate;
      expect(rate, inInclusiveRange(0.95, 1.05));
      expect((rate - 1).sign, -(p - 100).sign, reason: 'towards the room');
    }
    // A nudge carries on until the gap is nearly closed.
    expect(at(100.2, rate: 0.98).rate, lessThan(1));
    expect(at(100.05, rate: 0.98).rate, 1.0);
    // Past 5 s: a jump, to where the room will be once it's loaded there, and a little on.
    expect(at(104.9).seekTo, isNull);
    expect(at(105.1).seekTo, 100.5);
    expect(at(90, rate: 1.05, load: 3), (rate: 1.0, seekTo: 103.5));
    // Paused: only a place more than half a second off is gone to, exactly.
    expect(keepInStep(expected: 100, position: 100.4, playing: false, rate: 1).seekTo, isNull);
    expect(keepInStep(expected: 100, position: 102, playing: false, rate: 1).seekTo, 100);
    // Where the speed can't be changed: jumps only, past a second.
    ({double rate, double? seekTo}) fixed(double p) => keepInStep(
      expected: 100,
      position: p,
      playing: true,
      rate: 1,
      canNudge: false,
      loadTime: 1,
    );
    expect(fixed(100.9), (rate: 1.0, seekTo: null));
    expect(fixed(102), (rate: 1.0, seekTo: 101.5));
  });

  group('the service’s clock', () {
    test('the middle of the three shortest round trips', () {
      var t = 0;
      final clock = ServerClock(elapsed: () => t);
      expect(clock.offset, 0);
      // The service is 5000 ms ahead. Round trips of 40, 30, 50 and 900 ms; the long one was
      // answered late on its way back (it would say 4600).
      void trip(int rtt, int offset) {
        final sent = t;
        t += rtt;
        clock.trip(sent: sent, received: t, serverNow: sent + rtt ~/ 2 + offset);
      }

      trip(900, 4600);
      expect(clock.offset, 4600);
      trip(40, 5010);
      trip(30, 4995);
      trip(50, 5002);
      expect(clock.offset, 5002, reason: 'the middle of 4995, 5002 and 5010; not 900 ms’s');
      expect(clock.now(), t + 5002);
      trip(10, 5000);
      expect(clock.offset, 5000, reason: 'the middle of 4995, 5000 and 5010');
    });

    test('only the last five minutes count; then the stream’s word until measured again', () {
      var t = 1020;
      final clock = ServerClock(elapsed: () => t);
      clock.trip(sent: 1000, received: t, serverNow: 1010 + 7000);
      expect(clock.offset, 7000);
      clock.heard(t + 3000 - 80);
      clock.heard(t + 3000 - 30);
      expect(clock.offset, 7000, reason: 'a round trip beats the stream');
      t += ServerClock.keepMs + 1;
      expect(clock.measured, isFalse);
      // The stream's events, each a little late: the least late is the nearest.
      expect(clock.offset, 2970);
      clock.clear();
      expect(clock.offset, 0);
    });

    test('a steady clock: the device’s date and time changing moves nothing', () {
      var t = 50000;
      final clock = ServerClock(elapsed: () => t);
      clock.trip(sent: 50000, received: 50020, serverNow: 1700000000000);
      final before = clock.now();
      // Whatever the wall clock does, the service's time moves only as the steady one does.
      expect(clock.now(), before);
      t += 1500;
      expect(clock.now(), before + 1500);
      expect(clock.offset, 1700000000000 - 50010);
    });
  });

  group('a member’s player keeping to the room', () {
    // A player on a fake clock whose seeks take [loads] seconds each to play (the last again
    // after), playing at [rate] meanwhile otherwise.
    ({List<int> seeks, double drift, RoomPace pace, bool loading}) run({
      required List<double> loads,
      required double start,
      required double Function(int t) expected,
      required int until,
      bool Function(int t)? held,
      // Loading the room's change as it starts (its first load), not a jump of its own.
      bool changed = false,
    }) {
      var t = 0;
      final pace = RoomPace(now: () => t);
      var position = start;
      var rate = 1.0;
      int? loadedAt;
      var n = 0;
      final seeks = <int>[];
      void seek(double to) {
        seeks.add(t);
        position = to;
        loadedAt = t + (loads[math.min(n++, loads.length - 1)] * 1000).round();
      }

      if (changed) {
        pace.seeking(start);
        loadedAt = (loads[n++] * 1000).round();
      }
      var wasHeld = false;
      for (; t <= until; t += 250) {
        final loading = loadedAt != null && t < loadedAt!;
        final standing = held?.call(t) ?? false;
        if (!loading && !standing) position += 0.25 * rate;
        if (loadedAt != null && !loading) loadedAt = null;
        // The room went on while this copy still loaded (watch_page.dart's applyRoom).
        if (wasHeld && !standing && loading) pace.missedWait();
        wasHeld = standing;
        if (t % 1000 != 0) continue;
        pace.watch(position: position, buffering: loading);
        if (standing) continue;
        final s = pace.step(
          expected: expected(t),
          position: position,
          playing: true,
          buffering: loading,
        );
        if (s.seekTo case final to?) seek(to);
        rate = s.rate;
      }
      return (
        seeks: seeks,
        drift: position - expected(until),
        pace: pace,
        loading: loadedAt != null,
      );
    }

    bool fewJumps(List<int> seeks) {
      for (var i = 0; i + 2 < seeks.length; i++) {
        if (seeks[i + 2] - seeks[i] < RoomPace.window) return false;
      }
      return true;
    }

    test('a late joiner, whatever its load time, jumps at most twice in 30 s', () {
      for (final loads in [
        [1.0],
        [4.0],
        [12.0],
        // Slower the second time: still far off after two jumps in 30 s, so it's Behind.
        [8.0, 20.0],
      ]) {
        final r = run(loads: loads, start: 40, expected: (t) => 100 + t / 1000, until: 120000);
        expect(fewJumps(r.seeks), isTrue, reason: '$loads: ${r.seeks}');
        if (loads.length > 1) {
          expect(r.seeks, hasLength(2));
          expect(r.pace.behind, isTrue);
        } else {
          expect(r.drift.abs(), lessThan(nearGap + 0.1), reason: '$loads in step');
        }
      }
    });

    test('after a change the room waits 10 s: the 4 s loader is in step, the 12 s one Behind', () {
      // Everyone was at 100; at 0 the room goes to 600, waiting for those loading for up to 10 s
      // (the 12 s loader holds it all that while), then plays on from 600.
      double expected(int t) => t < 10000 ? 600 : 600 + (t - 10000) / 1000;
      bool held(int t) => t < 10000;
      for (final load in [1.0, 4.0, 12.0]) {
        final r = run(
          loads: [load],
          start: 600,
          expected: expected,
          until: load == 4 ? 10000 : 30000,
          held: held,
          changed: true,
        );
        expect(r.seeks, isEmpty, reason: 'no jumps of its own');
        if (load == 12) {
          expect(r.pace.behind, isTrue, reason: 'still loading when the room went on');
          expect(r.drift, inInclusiveRange(-2, -1));
        } else {
          expect(r.pace.behind, isFalse);
          expect(r.drift.abs(), lessThan(nearGap), reason: '$load s loader in step');
        }
      }
    });

    test('a jump loading: nothing else, and its count stays', () {
      var t = 0;
      final pace = RoomPace(now: () => t);
      var s = pace.step(expected: 100, position: 50, playing: true, buffering: false);
      expect(s.seekTo, 102.5);
      expect(pace.loading, isTrue);
      // Still far off and loading: no second jump, nothing changes.
      t = 3000;
      s = pace.step(expected: 103, position: 102.5, playing: true, buffering: true);
      expect(s.seekTo, isNull);
      t = 5000;
      s = pace.step(expected: 105, position: 102.5, playing: true, buffering: false);
      expect(pace.loadTime, 5);
      expect(pace.jumpsLately, 1);
      // Asked to catch up: there, with what loading takes here.
      pace.missedWait();
      expect(pace.catchUp(110), 115.5);
      expect((pace.behind, pace.jumpsLately), (false, 0));
    });
  });

  test(
    'the live stream’s events become the room; older events (devices, reactions) are ignored',
    () async {
      final live = Live.shared;
      final now = DateTime.now().millisecondsSinceEpoch;
      live.heard('hello', jsonEncode({'device': 'pc1', 'name': 'ravi', 'now': now}));
      expect((live.me, live.myName), ('pc1', 'ravi'));
      // What an older service still sends is heard and let go.
      live.heard('devices', jsonEncode({'devices': [], 'now': now}));
      live.heard('reaction', jsonEncode({'name': 'sita', 'reaction': '😂', 'now': now}));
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
      // The room closed: none.
      live.heard('room', jsonEncode({'room': null, 'now': now}));
      expect(live.room.value, isNull);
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

  test('the echo of a change made here never undoes a later one made here', () async {
    final live = Live.shared;
    addTearDown(() {
      live.room.value = null;
      live.postFor = null;
    });
    Map<String, dynamic> room(int version, {required bool playing, double position = 10}) => {
      'code': 'ABC234',
      'slug': 'heat',
      'playing': playing,
      'position': position,
      'at': 0,
      'version': version,
    };
    live.take(Room.from(room(1, playing: false)));
    final answers = <Completer<Answer>>[];
    var version = 1;
    live.postFor = (path, body) {
      final c = Completer<Answer>();
      answers.add(c);
      return c.future;
    };
    Answer said(Map<String, dynamic> body) =>
        Answer(http: 200, data: {'room': room(++version, playing: body['playing'] as bool)});
    // Played, then paused at once: two changes out.
    final play = live.move(playing: true, position: 10);
    final pause = live.move(playing: false, position: 10.4);
    // The stream's word of the play comes while the pause is still out: held, not taken.
    live.heard('room', jsonEncode({'room': room(2, playing: true), 'now': 1}));
    expect(live.room.value!.playing, isFalse);
    // The play's answer, then the pause's.
    answers[0].complete(said({'playing': true}));
    await play;
    expect(live.room.value!.playing, isFalse, reason: 'the pause made later still stands');
    answers[1].complete(said({'playing': false}));
    await pause;
    expect((live.room.value!.version, live.room.value!.playing), (3, false));

    // Someone else's later change, heard while one made here is out, is taken once it's answered.
    final mine = live.move(playing: true, position: 12);
    live.heard('room', jsonEncode({'room': room(5, playing: false, position: 30), 'now': 1}));
    answers[2].complete(Answer(http: 200, data: {'room': room(4, playing: true)}));
    await mine;
    expect((live.room.value!.version, live.room.value!.position), (5, 30.0));
  });

  group('leaving, joining again and the stream reopening', () {
    final live = Live.shared;
    final asked = <(String, Map<String, Object?>)>[];
    final answers = <Completer<Answer>>[];
    setUp(() {
      asked.clear();
      answers.clear();
      live.postFor = (path, body) {
        asked.add((path, body));
        final c = Completer<Answer>();
        answers.add(c);
        return c.future;
      };
    });
    tearDown(() {
      live.end();
      live.postFor = null;
      live.greeting = false;
    });
    Map<String, dynamic> room(String code, int version, {String? change, double at = 10}) => {
      'code': code,
      'slug': 'heat',
      'playing': true,
      'position': at,
      'at': 0,
      'version': version,
      'change': ?change,
    };
    String said(Map<String, dynamic> r) => jsonEncode({'room': r, 'now': 1});

    test('what’s still on its way of a room left is let go, until it’s joined again', () async {
      live.take(Room.from(room('ABC234', 3)));
      final left = live.leave();
      expect(live.room.value, isNull);
      // An event sent before the service had the leave.
      live.heard('room', said(room('ABC234', 4)));
      expect(live.room.value, isNull);
      answers.last.complete(const Answer(http: 200, data: {'ok': true}));
      await left;
      live.heard('room', said(room('ABC234', 5)));
      expect(live.room.value, isNull);
      // Joined again: its news counts.
      final joined = live.join('ABC234');
      answers.last.complete(Answer(http: 200, data: {'room': room('ABC234', 6)}));
      expect((await joined).room?.version, 6);
      live.heard('room', said(room('ABC234', 7)));
      expect(live.room.value!.version, 7);
    });

    test('a change’s answer after leaving is let go', () async {
      live.take(Room.from(room('ABC234', 3)));
      final moved = live.move(playing: false, position: 20);
      unawaited(live.leave());
      answers.first.complete(Answer(http: 200, data: {'room': room('ABC234', 4)}));
      await moved;
      expect(live.room.value, isNull);
    });

    test('of two joins, only the newer’s answer counts; leaving cancels one on its way', () async {
      final first = live.join('AAAAAA');
      final second = live.join('BBBBBB');
      answers[1].complete(Answer(http: 200, data: {'room': room('BBBBBB', 1)}));
      answers[0].complete(Answer(http: 200, data: {'room': room('AAAAAA', 9)}));
      expect((await second).room?.code, 'BBBBBB');
      expect(await first, (room: null, error: null));
      expect(live.room.value!.code, 'BBBBBB');
      final third = live.join('CCCCCC');
      unawaited(live.leave());
      answers[2].complete(Answer(http: 200, data: {'room': room('CCCCCC', 1)}));
      expect((await third).room, isNull);
      expect(live.room.value, isNull);
    });

    test('the stream’s greeting is what’s so; a room left still listed is left again', () async {
      live.take(Room.from(room('ABC234', 9)));
      // Reopened: the service says another room (or an older state of this one): taken.
      live.greeting = true;
      live.heard('room', said(room('ABC234', 2)));
      expect(live.room.value!.version, 2);
      live.greeting = true;
      live.heard('room', jsonEncode({'room': null, 'now': 1}));
      expect(live.room.value, isNull);
      // Left here, but the service missed it: left again, and not taken.
      live.take(Room.from(room('ZXY987', 1)));
      unawaited(live.leave());
      answers.last.complete(const Answer(http: 0));
      asked.clear();
      live.greeting = true;
      live.heard('room', said(room('ZXY987', 1)));
      expect(live.room.value, isNull);
      expect((asked.single.$1, asked.single.$2['code']), ('/v1/rooms/leave', 'ZXY987'));
      expect(live.greeting, isFalse);
    });

    test('a change made here, come back down the stream, is let go', () async {
      live.take(Room.from(room('ABC234', 1)));
      final moved = live.move(playing: true, position: 30);
      final id = asked.single.$2['change'] as String;
      expect(id, isNotEmpty);
      final answered = room('ABC234', 2, change: id, at: 30);
      answers.single.complete(Answer(http: 200, data: {'room': answered}));
      await moved;
      final taken = live.room.value;
      expect(taken!.version, 2);
      live.heard('room', said(answered));
      expect(identical(live.room.value, taken), isTrue);
      // Another's change is taken, as is a change with no id (an older app's).
      live.heard('room', said(room('ABC234', 3, change: 'someone-else-1')));
      expect(live.room.value!.version, 3);
      live.heard('room', said(room('ABC234', 4)));
      expect(live.room.value!.version, 4);
    });

    test('the room’s members, their states and whom it waits for', () {
      live.heard(
        'room',
        said({
          ...room('ABC234', 5),
          'playing': false,
          'held': ['sita'],
          'members': [
            {'name': 'ravi', 'on': true, 'state': 'ready', 'behindBy': 0},
            {'name': 'sita', 'on': true, 'state': 'loading', 'behindBy': 0},
            {'name': 'tom', 'on': true, 'state': 'behind', 'behindBy': 7.5},
            // An older service says no state.
            {'name': 'ana', 'on': false},
          ],
        }),
      );
      final r = live.room.value!;
      expect(r.held, ['sita']);
      expect(
        [for (final m in r.members) (m.name, m.on, m.state, m.behindBy)],
        [
          ('ravi', true, 'ready', 0.0),
          ('sita', true, 'loading', 0.0),
          ('tom', true, 'behind', 7.5),
          ('ana', false, 'ready', 0.0),
        ],
      );
      expect(roomCodeTyped(' abc-234 '), 'ABC234');
      expect(roomCodeShown('ABC234'), 'ABC 234');
      expect(roomCodePattern.hasMatch('ABC234'), isTrue);
      expect(roomCodePattern.hasMatch('ABC230'), isFalse);
    });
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
