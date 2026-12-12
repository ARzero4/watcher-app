// Whether lists of titles show as rows or as posters, chosen with the switch above them and kept
// on this device: one choice for the whole app (search results and the full lists, My list,
// folders and a person's titles alike).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

enum ResultsView { list, posters }

class ViewChoice extends ChangeNotifier {
  ViewChoice([this.file]) {
    _read();
  }

  void _read() {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is Map) _chosen = _from(saved);
    } on Object {
      // Nothing chosen yet: lists start as posters.
    }
  }

  // The file again, after another account's choice was put aside (account_files.dart).
  // [empty]: the file couldn't be put aside and is still theirs, so nothing is read from it.
  void reload({bool empty = false}) {
    _chosen = null;
    if (!empty) _read();
    notifyListeners();
  }

  // The file's choice. One from before kept a choice for each place ("results", "mylist",
  // "folders", "person"): the search results' is taken, as it was the one seen most, or else the
  // one most of them had.
  static ResultsView? _from(Map<dynamic, dynamic> saved) {
    ResultsView? named(Object? v) => ResultsView.values.where((r) => r.name == v).firstOrNull;
    if (named(saved[_key]) case final v?) return v;
    if (named(saved['results']) case final v?) return v;
    final all = [for (final v in saved.values) ?named(v)];
    if (all.isEmpty) return null;
    final posters = all.where((v) => v == ResultsView.posters).length;
    return posters * 2 >= all.length ? ResultsView.posters : ResultsView.list;
  }

  static const _key = 'all';

  final File? file;
  ResultsView? _chosen;

  // The same everywhere; `place` is kept for the lists that still name theirs.
  ResultsView of([String? place]) => _chosen ?? ResultsView.posters;

  void choose(String? place, ResultsView view) {
    if (of() == view) return;
    _chosen = view;
    notifyListeners();
    final f = file;
    if (f == null) return;
    writeSafely(f, jsonEncode({_key: view.name}));
  }
}
