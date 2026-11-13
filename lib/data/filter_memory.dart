// The last filters chosen on Movies, Series and Anime, kept on this device only, so Filter on one
// of them opens with them again. A phone's Movies, Series and Anime chips are the same kinds on
// the search page, so they share them with the computer's pages of those names.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'filters.dart';
import 'safe_write.dart';

class FilterMemory {
  FilterMemory([this.file]) {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is! Map) return;
      for (final e in saved.entries) {
        if (!kindTypes.containsKey(e.key) || e.value is! Map) continue;
        final kept = filterParams({
          for (final p in (e.value as Map).entries)
            if (p.key is String && p.value is String) p.key as String: p.value as String,
        });
        if (kept.isNotEmpty) _kept[e.key as String] = kept;
      }
    } on Object {
      // Nothing kept yet, or a damaged file: no filters to bring back.
    }
  }

  final File? file;
  final _kept = <String, Map<String, String>>{};

  // A kind's last filters and sort, as they were in the address.
  Map<String, String>? of(String kind) => _kept[kind];

  // `params` is the kind's list address as it is now; only its filters and sort are kept.
  void keep(String kind, Map<String, String> params) {
    if (!kindTypes.containsKey(kind)) return;
    final next = filterParams(params);
    if (mapEquals(next, _kept[kind] ?? const {})) return;
    if (next.isEmpty) {
      _kept.remove(kind);
    } else {
      _kept[kind] = next;
    }
    final f = file;
    if (f != null) writeSafely(f, jsonEncode(_kept));
  }
}
