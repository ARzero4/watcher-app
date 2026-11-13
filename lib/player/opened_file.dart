// A video file another app handed to Watcher on Android ("Open with Watcher" in a file manager).
// MainActivity opens it and keeps it open, and the player reads it as fd://N: a file descriptor
// the engine reads directly, with no address on the internet. It plays as a copy on this device
// does: no stream search, no fast lane, no tests, nothing kept about hosts. Its place is kept on
// this device by its name and size, so opening it again carries on where it was left; nothing
// about it goes to the account.
import 'package:flutter/foundation.dart';

import 'prefs.dart';

class OpenedFile {
  const OpenedFile({required this.id, required this.url, required this.name, this.size});

  // MainActivity's number for it, to close it when the player is done.
  final int id;
  // fd://N.
  final String url;
  // As the other app named it ("Holiday.mkv").
  final String name;
  final int? size;

  // The film's title, from the file's name without its ending.
  String get title {
    final dot = name.lastIndexOf('.');
    final bare = dot > 0 && name.length - dot <= 6 ? name.substring(0, dot) : name;
    return bare.trim().isEmpty ? 'Video' : bare.trim();
  }

  // What its place is kept under.
  String get key => '$name|${size ?? ''}';

  // Played as a copy on this device. Its name goes in as the file's name, so the quality it
  // says ("1080p x265") is read from it as from any copy's.
  Map<String, dynamic> get stream => {
    'url': url,
    'kind': 'file',
    'addon': 'This device',
    'name': 'On this device',
    'title': name,
    'behaviorHints': {'filename': name},
  };

  static OpenedFile? fromMap(Object? m) {
    if (m is! Map || m['id'] is! int || m['url'] is! String) return null;
    final size = m['size'];
    return OpenedFile(
      id: m['id'] as int,
      url: m['url'] as String,
      name: m['name'] is String && (m['name'] as String).isNotEmpty ? m['name'] as String : 'Video',
      size: size is int && size > 0 ? size : null,
    );
  }
}

abstract final class OpenedFiles {
  // The player's address for an opened file is /watch/~file?f=<id>.
  static const slug = '~file';

  static String href(OpenedFile f) => '/watch/$slug?f=${f.id}';

  // The newest file opened that the app hasn't gone to yet; the shell plays it and clears this.
  // One that arrives before the app is past the sign-in page waits here until it is.
  static final waiting = ValueNotifier<OpenedFile?>(null);
  // Said when a file couldn't be opened (Android refused to hand it over): its name.
  static final refused = ValueNotifier<String?>(null);

  static final _open = <int, OpenedFile>{};

  // Closes a file in MainActivity; set by lib/android/host.dart.
  static void Function(int id)? closer;

  static OpenedFile? byId(int? id) => id == null ? null : _open[id];

  // What MainActivity said: a file opened, or one it couldn't open.
  static void heard(Object? said) {
    if (said is Map && said['failed'] == true) {
      refused.value = said['name'] is String ? said['name'] as String : 'Video';
      return;
    }
    final f = OpenedFile.fromMap(said);
    if (f == null) return;
    _open[f.id] = f;
    // One still waiting to be played is replaced, and let go.
    final before = waiting.value;
    if (before != null) close(before);
    waiting.value = f;
  }

  // The player is done with it.
  static void close(OpenedFile f) {
    if (_open.remove(f.id) == null) return;
    closer?.call(f.id);
  }

  // --- Its place ---

  static const _kept = 50;

  // Where it was left, in seconds; null to start from the beginning.
  static double? placeOf(PlayerPrefs prefs, OpenedFile f) {
    final all = prefs.values['openedPlaces'];
    if (all is! Map) return null;
    final p = all[f.key];
    if (p is! Map || p['t'] is! num) return null;
    final t = (p['t'] as num).toDouble();
    final d = (p['d'] as num?)?.toDouble() ?? 0;
    // Played nearly to the end: next time it starts again.
    if (t < 30 || (d > 0 && t > d - 60)) return null;
    return t;
  }

  static void savePlace(PlayerPrefs prefs, OpenedFile f, double t, double d) {
    final before = prefs.values['openedPlaces'];
    final all = <String, Object?>{if (before is Map) ...before.cast<String, Object?>()};
    final last = all[f.key];
    if (last is Map && last['t'] == t) return;
    all.remove(f.key);
    all[f.key] = {'t': t, 'd': d};
    while (all.length > _kept) {
      all.remove(all.keys.first);
    }
    prefs.set({'openedPlaces': all});
  }

  @visibleForTesting
  static void reset() {
    _open.clear();
    waiting.value = null;
    refused.value = null;
    closer = null;
  }
}

// Whether an address is a file on this device rather than one on the internet: a path, file:,
// or a handle Android gave (fd://, fdclose://, content://). These play directly: never through
// the fast lane, never tested or checked with a host, and never kept in the hosts' memory.
bool onDevice(String url) {
  if (!url.contains('://')) return !url.startsWith('magnet:');
  final scheme = url.substring(0, url.indexOf('://')).toLowerCase();
  return const {'file', 'fd', 'fdclose', 'content'}.contains(scheme);
}
