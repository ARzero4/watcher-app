// The words searched for lately, newest first, kept on this device only, for the search box to
// offer again. A search counts once the typing has rested on it for a moment.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'save_later.dart';

class RecentSearches extends ChangeNotifier {
  RecentSearches([this.file]) {
    _read();
  }

  void _read() {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is List) _words.addAll(saved.whereType<String>().take(most));
    } on Object {
      // None yet.
    }
  }

  // The file again, after another account's searches were put aside (account_files.dart).
  // [empty]: the file couldn't be put aside and is still theirs, so none are read from it.
  void reload({bool empty = false}) {
    // Anything waiting was the last account's, written before its files were put aside.
    _saver.drop();
    _words.clear();
    if (!empty) _read();
    notifyListeners();
  }

  final File? file;
  final _words = <String>[];
  // Written a moment after the last change, away from the screen's thread (save_later.dart).
  late final _saver = SaveLater(file, () => [..._words]);
  static const most = 8;

  List<String> get words => List.unmodifiable(_words);

  // Kept in the case it was typed; the same words in another case replace it.
  void add(String words) {
    final w = words.trim();
    if (w.length < 2) return;
    _words.removeWhere((x) => x.toLowerCase() == w.toLowerCase());
    // A longer search that grew from the last one replaces it ("dar" then "dark").
    if (_words.isNotEmpty && w.toLowerCase().startsWith(_words.first.toLowerCase())) {
      _words.removeAt(0);
    }
    _words.insert(0, w);
    if (_words.length > most) _words.removeRange(most, _words.length);
    _changed();
  }

  void remove(String words) {
    if (_words.remove(words)) _changed();
  }

  void clear() {
    if (_words.isEmpty) return;
    _words.clear();
    _changed();
  }

  void _changed() {
    notifyListeners();
    _saver.soon();
  }

  // Anything waiting, written now: done once it's on the disk.
  Future<void> flush() => _saver.flush();
}
