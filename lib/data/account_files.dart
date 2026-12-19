// What one person keeps on a device several accounts sign in to, beside watcher.json: recent
// searches, the series followed with Notify, the episodes already told, how the pages were left,
// rows or posters, and the player's settings for each title. watcher.json parks an account's
// unsent list and progress when another signs in (Store.belongTo); these are parked the same way,
// in accounts/<name>/, and come back when that account signs in here again. Files written before
// they were parked are the account signed in then, and go with it at the next switch.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../player/prefs.dart';
import 'safe_write.dart';
import 'save_later.dart';
import 'tidy.dart' show perTitlePrefs;

// One person's files, whole. player.json is the device's (volume, speakers, picture) and only
// its per-title settings are parked, as player.json in the account's folder.
const accountFiles = [
  'searches.json',
  'series-alerts.json',
  'episode-alerts.json',
  'ui.json',
  'views.json',
];

// The folder an account's files are parked in: its name, or for a name that isn't plain lower
// case letters and digits (Windows doesn't tell cases apart) the name's bytes in hex.
String accountFolder(String folder, String username) {
  final plain = RegExp(r'^[a-z0-9_-]{1,64}$').hasMatch(username);
  final name = plain
      ? username
      : 'x-${utf8.encode(username).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  return p.join(folder, 'accounts', name);
}

// [from]'s files (in [folder]) are put aside, and [to]'s brought back; [to] with none parked
// starts with none. [prefs]: the player's settings, whose per-title ones are swapped likewise.
// A file that can't be moved (held by another program) is copied aside instead, so [from] keeps
// it, and left in place; its name is returned, and [to] starts with none of it rather than read
// [from]'s (the readers' reload(empty: true)), until [to] writes its own over it.
Set<String> parkAccountFiles(
  String folder, {
  required String from,
  required String to,
  PlayerPrefs? prefs,
}) {
  if (from == to) return const {};
  // Changes still waiting to be written are the account signed in now: written first, so they
  // go aside with it (save_later.dart).
  SaveLater.flushAllNow();
  final stuck = <String>{};
  final away = Directory(accountFolder(folder, from));
  final back = Directory(accountFolder(folder, to));
  away.createSync(recursive: true);
  for (final name in accountFiles) {
    final here = File(p.join(folder, name));
    final parked = File(p.join(away.path, name));
    try {
      if (here.existsSync()) {
        if (parked.existsSync()) parked.deleteSync();
        here.renameSync(parked.path);
      } else if (parked.existsSync()) {
        // An older copy of [from]'s, from before it went: none now.
        parked.deleteSync();
      }
    } on FileSystemException {
      // Still [from]'s: a copy goes aside for them, and [to] isn't shown it as theirs, nor
      // given their own parked one over it.
      try {
        here.copySync(parked.path);
      } on FileSystemException {
        // Not even readable: [from]'s stays where it is.
      }
      stuck.add(name);
      continue;
    }
    final returning = File(p.join(back.path, name));
    try {
      if (returning.existsSync()) returning.renameSync(here.path);
    } on FileSystemException {
      // Left parked: [to] starts without it this time.
    }
  }
  if (prefs != null) _parkPrefs(prefs, away, back);
  for (final dir in [back, away]) {
    try {
      if (dir.existsSync() && dir.listSync().isEmpty) dir.deleteSync();
    } on FileSystemException {
      // Kept.
    }
  }
  return stuck;
}

void _parkPrefs(PlayerPrefs prefs, Directory away, Directory back) {
  final parked = File(p.join(away.path, 'player.json'));
  final mine = {
    for (final name in perTitlePrefs)
      if (prefs.values[name] case final Map all when all.isNotEmpty) name: all,
  };
  if (mine.isNotEmpty) {
    // Not put aside: kept here rather than lost.
    if (!writeSafely(parked, jsonEncode(mine))) return;
  } else if (parked.existsSync()) {
    parked.deleteSync();
  }
  final returning = File(p.join(back.path, 'player.json'));
  Map<dynamic, dynamic> theirs = const {};
  try {
    if (returning.existsSync()) {
      final read = jsonDecode(returning.readAsStringSync());
      if (read is Map) theirs = read;
    }
  } on Object {
    // Damaged: they start with none.
  }
  // Each one either theirs or empty, which is its default and so isn't saved.
  prefs.set({
    for (final name in perTitlePrefs)
      name: switch (theirs[name]) {
        final Map m => m,
        _ => <String, Object?>{},
      },
  });
  try {
    if (returning.existsSync()) returning.deleteSync();
  } on FileSystemException {
    // Taken back again at the next switch, over whatever they set meanwhile; harmless.
  }
}
