// Choices about how the pages look, kept on this device only (ui.json): My list's sort and
// chip, the section open last and how far down it was, and what the top of Home shows.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

class UiMemory extends ChangeNotifier {
  UiMemory([this.file]) {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is Map<String, dynamic>) _values.addAll(saved);
    } on Object {
      // Nothing kept yet.
    }
  }

  final File? file;
  final _values = <String, Object?>{};

  T? get<T>(String key) {
    final v = _values[key];
    return v is T ? v : null;
  }

  void set(String key, Object? value) {
    if (_values[key] == value) return;
    value == null ? _values.remove(key) : _values[key] = value;
    final f = file;
    if (f != null) writeSafely(f, jsonEncode(_values));
    notifyListeners();
  }
}

// What the top of Home shows (Settings): the person's favourites, a pick for them each day, or
// something new.
enum HeroChoice { favourites, pick, fresh }

const heroChoiceNames = {
  HeroChoice.favourites: 'On Home, from My list',
  HeroChoice.pick: 'A pick for me each day',
  HeroChoice.fresh: 'Something new',
};
