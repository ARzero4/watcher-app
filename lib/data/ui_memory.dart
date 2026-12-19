// Choices about how the pages look, kept on this device only (ui.json): My list's sort, the
// section open last and how far down it was, and what the top of Home shows.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'save_later.dart';

// Kept by older copies and no longer used (a controller's vibration and maker, My list's kind and
// state chips): dropped as the file is next written.
const _retired = {
  'controllerVibration',
  'controllerVibrates',
  'controllerFamily',
  'myListShow',
  'myListState',
};

class UiMemory extends ChangeNotifier {
  UiMemory([this.file]) {
    _read();
  }

  void _read() {
    try {
      final saved = file == null ? null : jsonDecode(file!.readAsStringSync());
      if (saved is Map<String, dynamic>) _values.addAll(saved);
    } on Object {
      // Nothing kept yet.
    }
    _values.removeWhere((key, _) => _retired.contains(key));
  }

  // The file again, after another account's choices were put aside (account_files.dart).
  // [empty]: the file couldn't be put aside and is still theirs, so nothing is read from it.
  void reload({bool empty = false}) {
    // Anything waiting was the last account's, written before its files were put aside.
    _saver.drop();
    _values.clear();
    if (!empty) _read();
    notifyListeners();
  }

  final File? file;
  final _values = <String, Object?>{};
  // Kept in memory and written once the changes rest for a second, away from the screen's
  // thread, and as the app goes to the background (save_later.dart): the place and how far down
  // it is change with every page.
  late final _saver = SaveLater(file, () => Map<String, Object?>.of(_values));

  T? get<T>(String key) {
    final v = _values[key];
    return v is T ? v : null;
  }

  void set(String key, Object? value) {
    if (_values[key] == value) return;
    value == null ? _values.remove(key) : _values[key] = value;
    _saver.soon();
    notifyListeners();
  }

  // Anything waiting, written now: done once it's on the disk.
  Future<void> flush() => _saver.flush();
}

// What the top of Home shows (Settings): one film (Interstellar until the person chooses their
// own, store.dart's homeFilm), a new pick for them each day, or a random title each visit.
enum HeroChoice { film, pick, random }

const heroChoiceNames = {
  HeroChoice.film: 'One film',
  HeroChoice.pick: 'A new pick each day',
  HeroChoice.random: 'Random',
};

// The choice kept here; One film when there's none (or no memory, as in some tests). Kept from
// before: "favourites" is One film, "fresh" (something new) is Random.
HeroChoice heroChoiceIn(UiMemory? memory) => switch (memory?.get<String>('hero')) {
  'pick' => HeroChoice.pick,
  'random' || 'fresh' => HeroChoice.random,
  _ => HeroChoice.film,
};
