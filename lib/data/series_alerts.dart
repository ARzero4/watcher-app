// Which series' new episodes are told: by default the ones followed (in My list, or played in the
// last 60 days, coming.dart's followedTitles), plus any the viewer follows with the title page's
// bell, less any whose bell was turned off or that got a thumbs down. A switch in Settings turns
// the telling off altogether (the phone's notifications and the dot by My list), not Coming soon
// itself. Kept on this device only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

class SeriesAlerts extends ChangeNotifier {
  SeriesAlerts();

  // The one the app uses; opened beside Coming soon's own file (coming.dart's Following).
  static final shared = SeriesAlerts();

  File? _file;
  // Off in Settings: nothing is told.
  bool on = true;
  // Followed with the bell, beyond what's followed by itself.
  Set<String> followed = {};
  // The bell turned off: not followed, whatever else says.
  Set<String> muted = {};

  void open(File file) {
    if (_file != null) return;
    _file = file;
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

  // The bell: following [slug] or not, whatever followed it before.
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
    final file = _file;
    if (file != null) {
      writeSafely(
        file,
        jsonEncode({'on': on, 'followed': followed.toList(), 'muted': muted.toList()}),
      );
    }
    notifyListeners();
  }
}
