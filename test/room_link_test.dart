import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/invite_link.dart' show InviteLinks;
import 'package:material_ui/material_ui.dart';
import 'package:watcher/android/watch_next.dart' show placeFrom;
import 'package:watcher/player/room_link.dart';
import 'package:watcher/player/together.dart' show Room;

Room room(String code, {String slug = 'dark', String? ep = '1:2', String? host = 'Asha'}) => Room(
  code: code,
  slug: slug,
  ep: ep,
  playing: true,
  position: 30,
  at: 0,
  version: 1,
  host: host,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an open Watcher handed an invite link takes its code too, not only a room\'s', () async {
    await RoomLinks.start(const []);
    Future<void> hand(String link) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
          'watcher/link',
          const StandardMethodCodec().encodeMethodCall(MethodCall('open', link)),
          (_) {},
        );
    await hand('watcher://invite/K7QM2HXP9RTAW4NC');
    expect(InviteLinks.waiting.value, 'K7QM2HXP9RTAW4NC');
    expect(RoomLinks.waiting.value, isNull);
    await hand('watcher://join/ABC234');
    expect(RoomLinks.waiting.value, 'ABC234');
    InviteLinks.waiting.value = null;
    RoomLinks.waiting.value = null;
  });

  group('room links', () {
    test('take the code from each form a link comes in', () {
      expect(roomCodeFrom('watcher://join/ABC234'), 'ABC234');
      expect(roomCodeFrom('watcher://join/ABC234/'), 'ABC234');
      expect(roomCodeFrom('WATCHER://JOIN/ABC234'), 'ABC234');
      expect(roomCodeFrom(' watcher://join/ABC234 '), 'ABC234');
      expect(roomCodeFrom('https://watcher.abhiman.dev/join/ZXY987'), 'ZXY987');
      expect(roomCodeFrom('/join/HJKMNP'), 'HJKMNP');
    });

    test('refuse anything else', () {
      for (final bad in <Object?>[
        null,
        42,
        '',
        'ABC234',
        'watcher://join/abc234',
        'watcher://join/ABC23',
        'watcher://join/ABC2345',
        // Letters and digits the service never uses: 0, O, 1, I, L.
        'watcher://join/ABC230',
        'watcher://join/ABCO34',
        'watcher://join/ABC134',
        'watcher://join/ABCI34',
        'watcher://join/ABCL34',
        'watcher://join/ABC234?x=1',
        'watcher://join/ABC234#x',
        'watcher://join/ABC234/more',
        'watcher://join//ABC234',
        'watcher://open/ABC234',
        'watcher://user@join/ABC234',
        'watcher://join:80/ABC234',
        'watcher:join/ABC234',
        'http://watcher.abhiman.dev/join/ABC234',
        'https://evil.example/join/ABC234',
        'https://watcher.abhiman.dev.evil.example/join/ABC234',
        'https://watcher.abhiman.dev/joins/ABC234',
        'file:///join/ABC234',
        '//watcher.abhiman.dev/join/ABC234',
        'join/ABC234',
        '/join/ABC234/x',
        '/join/%41BC234',
        'watcher://join/${'A' * 200}',
      ]) {
        expect(roomCodeFrom(bad), isNull, reason: '$bad');
      }
    });

    test('Android hands a link over as a place, which only a good code passes', () {
      expect(placeFrom('watcher://join/ABC234'), '/join/ABC234');
      expect(placeFrom('/join/ABC234'), '/join/ABC234');
      expect(placeFrom('watcher://join/ABC230'), isNull);
      expect(placeFrom('/join/abc234'), isNull);
      expect(placeFrom('watcher://title/dark'), isNull);
      // The places it took before still pass.
      expect(placeFrom('/title/dark'), '/title/dark');
    });

    test('share the link and the code', () {
      expect(roomLink('ABC234'), 'https://watcher.abhiman.dev/join/ABC234');
      final text = roomShareText('ABC234');
      expect(text, contains('https://watcher.abhiman.dev/join/ABC234'));
      expect(text, contains('code ABC234'));
      expect(roomCodeFrom(roomLink('ABC234')), 'ABC234');
    });

    test('a link waits until the shell takes it', () {
      RoomLinks.waiting.value = null;
      RoomLinks.heard('watcher://join/nope');
      expect(RoomLinks.waiting.value, isNull);
      RoomLinks.heard('watcher://join/ABC234');
      expect(RoomLinks.waiting.value, 'ABC234');
      RoomLinks.waiting.value = null;
    });
  });

  group('joining from a link', () {
    test('joins, and opens the room’s film when nothing is playing', () async {
      final asked = <String>[], opened = <String>[];
      final said = await RoomLinks.join(
        'ABC234',
        join: (code) async {
          asked.add(code);
          return (room: room(code), error: null);
        },
        current: () => null,
        playerOpen: () => false,
        open: opened.add,
      );
      expect(asked, ['ABC234']);
      expect(opened, ['/watch/dark?ep=1%3A2']);
      expect(said, 'You joined Asha’s room');
    });

    test('leaves the move to a player already open, which follows the room', () async {
      final opened = <String>[];
      final said = await RoomLinks.join(
        'ABC234',
        join: (code) async =>
            (room: room(code, slug: 'heat-1995', ep: null, host: null), error: null),
        current: () => null,
        playerOpen: () => true,
        open: opened.add,
      );
      expect(opened, isEmpty);
      expect(said, 'You joined the room');
    });

    test('says what went wrong, and opens nothing', () async {
      final opened = <String>[];
      final said = await RoomLinks.join(
        'ABC234',
        join: (_) async => (room: null, error: 'No room has that code.'),
        current: () => null,
        playerOpen: () => false,
        open: opened.add,
      );
      expect(said, 'No room has that code.');
      expect(opened, isEmpty);
    });

    test('in that room already: not joined again, its film opened if need be', () async {
      final opened = <String>[];
      var joins = 0;
      final said = await RoomLinks.join(
        'ABC234',
        join: (code) async {
          joins++;
          return (room: room(code), error: null);
        },
        current: () => room('ABC234', slug: 'heat-1995', ep: null),
        playerOpen: () => false,
        open: opened.add,
      );
      expect(joins, 0);
      expect(opened, ['/watch/heat-1995']);
      expect(said, 'You’re in this room');
    });

    test('a link asks first, and joins nothing when the answer is no', () async {
      final asked = <String>[];
      var joins = 0;
      final opened = <String>[];
      Future<String> follow(bool yes) => RoomLinks.join(
        'ABC234',
        join: (code) async {
          joins++;
          return (room: room(code), error: null);
        },
        current: () => null,
        playerOpen: () => false,
        open: opened.add,
        confirm: (code) async {
          asked.add(code);
          return yes;
        },
      );
      expect(await follow(false), 'You didn’t join the room');
      expect(asked, ['ABC234']);
      expect((joins, opened.length), (0, 0));
      expect(await follow(true), 'You joined Asha’s room');
      expect((joins, opened.length), (1, 1));
    });

    test('already in that room: nothing to ask', () async {
      var asked = 0;
      await RoomLinks.join(
        'ABC234',
        join: (code) async => (room: room(code), error: null),
        current: () => room('ABC234'),
        playerOpen: () => true,
        open: (_) {},
        confirm: (_) async {
          asked++;
          return true;
        },
      );
      expect(asked, 0);
    });

    testWidgets('the question names the code; Join says yes, Not now no', (tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      for (final (button, want) in const [('Join', true), ('Not now', false)]) {
        final answer = askJoinRoom(context, 'ABC234');
        await tester.pumpAndSettle();
        expect(find.text('Join room ABC234?'), findsOneWidget);
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
        expect(await answer, want);
      }
    });

    test('in another room: joins this one', () async {
      var joins = 0;
      await RoomLinks.join(
        'ABC234',
        join: (code) async {
          joins++;
          return (room: room(code), error: null);
        },
        current: () => room('ZXY987'),
        playerOpen: () => true,
        open: (_) {},
      );
      expect(joins, 1);
    });
  });
}
