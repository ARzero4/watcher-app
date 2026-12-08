// The people someone follows (the bell on a person's page), and the titles of theirs that came
// into Watcher since: shown in Coming soon until it's opened, and told once in a notification on
// an Android phone (android/new_people.dart). Kept on this device only, as Coming soon's own
// marks are (coming.dart).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'people.dart';
import 'safe_write.dart';

class FollowedPerson {
  FollowedPerson(this.name, this.known, this.told);

  final String name;
  // Their titles when last looked at (followed, or Coming soon opened).
  Set<String> known;
  // Titles already told in a notification.
  Set<String> told;
}

// Titles new from one person followed.
typedef NewFromPerson = ({String fold, String name, List<String> slugs});

class FollowedPeople extends ChangeNotifier {
  FollowedPeople(this.file) {
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map && saved['people'] is Map) {
        for (final e in (saved['people'] as Map).entries) {
          final v = e.value;
          if (e.key is! String || v is! Map || v['name'] is! String) continue;
          Set<String> slugs(Object? list) => {
            for (final s in list is List ? list : const []) ?(s is String ? s : null),
          };
          followed[e.key as String] = FollowedPerson(
            v['name'] as String,
            slugs(v['known']),
            slugs(v['told']),
          );
        }
      }
    } on Object {
      // Nobody followed yet.
    }
  }

  final File file;
  final followed = <String, FollowedPerson>{};

  // One for each folder the store keeps its files in.
  static final _kept = <String, FollowedPeople>{};
  static FollowedPeople at(Directory folder) =>
      _kept[folder.path] ??= FollowedPeople(File('${folder.path}/people-followed.json'));

  bool get any => followed.isNotEmpty;
  bool follows(String fold) => followed.containsKey(fold);

  // What they have now counts as known: only titles coming later are new.
  void follow(String fold, String name, Set<String> theirs) {
    followed[fold] = FollowedPerson(name, {...theirs}, {...theirs});
    _save();
  }

  void unfollow(String fold) {
    if (followed.remove(fold) != null) _save();
  }

  // Titles of theirs that came since they were last looked at, by person.
  List<NewFromPerson> fresh(People p) => [
    for (final MapEntry(key: fold, value: f) in followed.entries)
      if (p.slugsOf(fold).difference(f.known) case final added when added.isNotEmpty)
        (fold: fold, name: f.name, slugs: added.toList()..sort()),
  ];

  // Coming soon was opened: everything there now has been seen.
  void looked(People p) {
    var changed = false;
    for (final MapEntry(key: fold, value: f) in followed.entries) {
      final now = p.slugsOf(fold);
      if (now.difference(f.known).isEmpty) continue;
      f.known = now;
      f.told = f.told.union(now);
      changed = true;
    }
    if (changed) _save();
  }

  // The new titles not told yet, which count as told from now.
  List<NewFromPerson> untold(People p) {
    final out = <NewFromPerson>[];
    for (final MapEntry(key: fold, value: f) in followed.entries) {
      final added = p.slugsOf(fold).difference(f.known).difference(f.told);
      if (added.isEmpty) continue;
      f.told = f.told.union(added);
      out.add((fold: fold, name: f.name, slugs: added.toList()..sort()));
    }
    if (out.isNotEmpty) _save();
    return out;
  }

  void _save() {
    writeSafely(
      file,
      jsonEncode({
        'people': {
          for (final MapEntry(key: fold, value: f) in followed.entries)
            fold: {'name': f.name, 'known': f.known.toList(), 'told': f.told.toList()},
        },
      }),
    );
    notifyListeners();
  }
}
