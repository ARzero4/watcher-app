// Watch together's rooms as links (together.dart). A room's code is passed on as
// https://watcher.abhiman.dev/join/<CODE>: that page (the website's join.html) opens
// watcher://join/<CODE>, which each system hands to Watcher: Android as an intent (MainActivity,
// through placeFrom in watch_next.dart), Windows and Linux as an argument at start and, when
// Watcher is already open, through "watcher/link" from the open one's runner, and macOS through
// the same channel. The code waits here (through the sign-in page, if that's up) until the shell
// is open, which joins the room and opens its film.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../access/invite_link.dart' show InviteLinks;
import '../design/tap.dart' show FilterButton;
import '../design/tokens.dart';
import 'streams.dart' show watchHref;
import 'together.dart' show Room;

// A room's code as the service makes them (server/src/together.js): six of its letters and
// digits, with no 0, O, 1, I or L.
final roomCodePattern = RegExp(r'^[A-HJKMNP-Z2-9]{6}$');

const roomLinkHost = 'watcher.abhiman.dev';

String roomLink(String code) => 'https://$roomLinkHost/join/$code';

// What "Share" or "Copy" gives for a room: the link, and the code for typing in.
String roomShareText(String code) =>
    'Watch with me in Watcher: ${roomLink(code)}\n'
    'Or open any film in Watcher, then Options, Watch together, and join with the code $code.';

// The room code a link names: watcher://join/<CODE>, the website's
// https://watcher.abhiman.dev/join/<CODE>, or the place /join/<CODE>; a slash after the code is
// allowed (some browsers add one). Anything else is null: an argument or an intent any program
// could send.
String? roomCodeFrom(Object? said) {
  if (said is! String || said.length > 100) return null;
  // Nothing encoded: a code is plain letters and digits.
  final link = said.trim();
  if (link.contains('%')) return null;
  final uri = Uri.tryParse(link);
  if (uri == null || uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty || uri.hasPort) {
    return null;
  }
  var parts = uri.pathSegments;
  if (parts.isNotEmpty && parts.last.isEmpty) parts = parts.sublist(0, parts.length - 1);
  final String? code;
  switch (uri.scheme) {
    case 'watcher':
      code = uri.host == 'join' && parts.length == 1 ? parts[0] : null;
    case 'https':
      code = uri.host == roomLinkHost && parts.length == 2 && parts[0] == 'join' ? parts[1] : null;
    case '':
      code =
          !uri.hasAuthority && uri.path.startsWith('/') && parts.length == 2 && parts[0] == 'join'
          ? parts[1]
          : null;
    default:
      code = null;
  }
  return code != null && roomCodePattern.hasMatch(code) ? code : null;
}

class RoomLinks {
  RoomLinks._();

  // The code of a room a link asked to join, until the shell takes it.
  static final waiting = ValueNotifier<String?>(null);

  static const _channel = MethodChannel('watcher/link');

  static void heard(Object? said) {
    if (roomCodeFrom(said) case final code?) waiting.value = code;
  }

  // At start: a link Watcher was started with (Windows and Linux pass it as an argument), and
  // from now on those an open Watcher is handed. macOS holds one that came before Dart was
  // listening until asked ("waiting").
  static Future<void> start(List<String> args) async {
    for (final a in args) {
      heard(a);
    }
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) return;
    // A link handed over is a room's or an invite's (watcher://invite/<CODE>): macOS hands both
    // only this way, and an open Watcher on Windows and Linux gets them only this way.
    void either(Object? said) {
      heard(said);
      InviteLinks.heard(said);
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') either(call.arguments);
      return null;
    });
    if (!Platform.isMacOS) return;
    try {
      either(await _channel.invokeMethod<String>('waiting'));
    } on PlatformException {
      // None.
    } on MissingPluginException {
      // None.
    }
  }

  // Joins the room [code] names, as a link asked, and says how it went. Already in it, or once
  // joined: a player open here follows the room by itself (watch_page.dart, onRoom); with none,
  // the room's film opens, at the room's place.
  //
  // [confirm] is asked first ("Join room ABC234?", askJoinRoom): any web page or program can send
  // a link, and joining shows this person's name in the room and hands play, pause and the film
  // playing to its members. Not asked when already in that room.
  static Future<String> join(
    String code, {
    required Future<({Room? room, String? error})> Function(String code) join,
    required Room? Function() current,
    required bool Function() playerOpen,
    required void Function(String href) open,
    Future<bool> Function(String code)? confirm,
  }) async {
    final now = current();
    if (now != null && now.code == code) {
      if (!playerOpen()) open(watchHref(now.slug, now.ep));
      return 'You’re in this room';
    }
    if (confirm != null && !await confirm(code)) return 'You didn’t join the room';
    final joined = await join(code);
    final room = joined.room;
    if (room == null) return joined.error ?? 'Watcher couldn’t join that room.';
    if (!playerOpen()) open(watchHref(room.slug, room.ep));
    return room.host == null ? 'You joined the room' : 'You joined ${room.host}’s room';
  }
}

// "Join room ABC234?", before a link joins it (RoomLinks.join's confirm): Join or Not now. True
// only for Join.
Future<bool> askJoinRoom(BuildContext context, String code) async {
  Widget body(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Join room $code?', style: textStyle(size: TypeSize.fs21, weight: 600)),
      const SizedBox(height: Space.s3),
      Text(
        'A link asked to join this Watch together room. Its members will see your name, and '
        'play, pause and skip for everyone in it.',
        style: textStyle(color: Tone.silver),
      ),
      const SizedBox(height: Space.s6),
      Wrap(
        spacing: Space.s2,
        runSpacing: Space.s2,
        children: [
          FilterButton(label: 'Join', onTap: () => Navigator.of(context).pop(true)),
          FilterButton(label: 'Not now', onTap: () => Navigator.of(context).pop(false)),
        ],
      ),
    ],
  );
  final joined = await showDialog<bool>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: 400,
        margin: const EdgeInsets.symmetric(horizontal: Space.s4),
        padding: const EdgeInsets.all(Space.s6),
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(type: MaterialType.transparency, child: body(dialog)),
      ),
    ),
  );
  return joined == true;
}
