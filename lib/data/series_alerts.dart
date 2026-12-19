// Which series' new episodes are told: by default the ones followed (in My list, or played in the
// last 60 days, coming.dart's followedTitles), plus any the viewer follows with the title page's
// Notify, less any whose Notify was turned off or that were marked Not for me. A switch in
// Settings turns the phone's notifications off altogether. Kept on this device only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'save_later.dart';

class SeriesAlerts extends ChangeNotifier {
  SeriesAlerts();

  // The one the app uses; opened as the app starts (app.dart).
  static final shared = SeriesAlerts();

  File? _file;
  // Written a moment after the last change, away from the screen's thread (save_later.dart).
  late final _saver = SaveLater(
    null,
    () => {'on': on, 'followed': followed.toList(), 'muted': muted.toList()},
  );
  // Off in Settings: nothing is told.
  bool on = true;
  // Followed with Notify, beyond what's followed by itself.
  Set<String> followed = {};
  // Notify turned off: not followed, whatever else says.
  Set<String> muted = {};

  void open(File file) {
    if (_file != null) return;
    _file = file;
    _saver.file = file;
    _read(file);
  }

  // The file again, after another account's follows were put aside (account_files.dart).
  // [empty]: the file couldn't be put aside and is still theirs, so nothing is read from it.
  void reload({bool empty = false}) {
    final file = _file;
    if (file == null) return;
    // Anything waiting was the last account's, written before its files were put aside.
    _saver.drop();
    on = true;
    followed = {};
    muted = {};
    if (!empty) _read(file);
    notifyListeners();
  }

  void _read(File file) {
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is! Map) return;
      on = saved['on'] != false;
      followed = {...(saved['followed'] as List? ?? const []).whereType<String>()};
      muted = {...(saved['muted'] as List? ?? const []).whereType<String>()};
    } on Object {
      // Nothing chosen yet.
    }
  }

  // Notify: following [slug] or not, whatever followed it before.
  void follow(String slug, bool yes) {
    if (yes) {
      followed.add(slug);
      muted.remove(slug);
    } else {
      followed.remove(slug);
      muted.add(slug);
    }
    _changed();
  }

  void setOn(bool yes) {
    if (yes == on) return;
    on = yes;
    _changed();
  }

  void _changed() {
    _saver.soon();
    notifyListeners();
  }

  // Anything waiting, written now: done once it's on the disk.
  Future<void> flush() => _saver.flush();
}
