// Invites as links: watcher://invite/<CODE> opens Watcher's Join page with the code filled in.
// Each system hands the link to Watcher as it does a room's (room_link.dart): Android as an
// intent (MainActivity, through placeFrom in watch_next.dart, which gives "/invite/<CODE>"),
// Windows and Linux as an argument at start and, when Watcher is already open, through
// "watcher/link". The code waits here until the sign-in page takes it; a device already signed
// in only says so.
import 'package:flutter/foundation.dart';

import 'code_field.dart';

// The code's own characters, in either case, with dashes between its groups as people write it.
final _codeText = RegExp(r'^[A-HJKMNP-Za-hjkmnp-z2-9-]{16,19}$');

// The invite code a link names: watcher://invite/<CODE>, or the place /invite/<CODE>; a slash
// after the code is allowed (some browsers add one). Anything else is null: an argument or an
// intent any program could send.
String? inviteCodeFrom(Object? said) {
  if (said is! String || said.length > 100) return null;
  final link = said.trim();
  if (link.contains('%')) return null;
  final uri = Uri.tryParse(link);
  if (uri == null || uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty || uri.hasPort) {
    return null;
  }
  var parts = uri.pathSegments;
  if (parts.isNotEmpty && parts.last.isEmpty) parts = parts.sublist(0, parts.length - 1);
  final String? raw = switch (uri.scheme) {
    'watcher' => uri.host == 'invite' && parts.length == 1 ? parts[0] : null,
    '' =>
      !uri.hasAuthority && uri.path.startsWith('/') && parts.length == 2 && parts[0] == 'invite'
          ? parts[1]
          : null,
    _ => null,
  };
  if (raw == null || !_codeText.hasMatch(raw)) return null;
  final code = cleanCode(raw);
  return code.length == codeLength && code.length == raw.replaceAll('-', '').length ? code : null;
}

class InviteLinks {
  InviteLinks._();

  // The code an invite link brought, until the sign-in page (or the shell) takes it.
  static final waiting = ValueNotifier<String?>(null);

  static void heard(Object? said) {
    if (inviteCodeFrom(said) case final code?) waiting.value = code;
  }

  // A link Watcher was started with (Windows and Linux pass it as an argument).
  static void start(List<String> args) {
    for (final a in args) {
      heard(a);
    }
  }
}
