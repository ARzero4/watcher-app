// Whether a list of titles shows as rows or as posters, chosen with the switch above it and kept
// on this device: once for search results and the full lists, once for My list, once for folders.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

enum ResultsView { list, posters }

class ViewChoice extends ChangeNotifier {
  ViewChoice([this.file]) {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is Map) {
        for (final e in saved.entries) {
          for (final v in ResultsView.values) {
            if (e.value == v.name) _chosen['${e.key}'] = v;
          }
        }
      }
    } on Object {
      // Nothing chosen yet: each place starts as it shows by default.
    }
  }

  final File? file;
  final _chosen = <String, ResultsView>{};

  // `place` is "results", "mylist" or "folders". Search results start as posters, the others as
  // rows.
  ResultsView of(String place) =>
      _chosen[place] ?? (place == 'results' ? ResultsView.posters : ResultsView.list);

  void choose(String place, ResultsView view) {
    if (of(place) == view) return;
    _chosen[place] = view;
    notifyListeners();
    final f = file;
    if (f == null) return;
    writeSafely(f, jsonEncode({for (final e in _chosen.entries) e.key: e.value.name}));
  }
}
