// Watch progress, My list and the chosen country, as src/lib/store.js and region.js. Saved here
// so the app opens at once, with a copy on the account for its other device.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

class Store extends ChangeNotifier {
  Store(this.file) {
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      progress = (data['progress'] as Map<String, dynamic>? ?? {}).cast();
      list = (data['list'] as List? ?? const []).cast<String>();
      region = data['region'] as String? ?? region;
      unsent = data['unsent'] as bool? ?? false;
    } on FileSystemException {
      // Nothing saved yet.
    } on FormatException {
      // A damaged file: start again rather than refuse to open.
    }
  }

  final File file;
  Map<String, dynamic> progress = {};
  List<String> list = [];
  String region = 'IN';
  // Goes up with each change, so anything worked out from these knows to work it out again.
  int version = 0;

  // Changes the account's copy hasn't got yet.
  bool unsent = false;

  void _write() => file.writeAsStringSync(
    jsonEncode({'progress': progress, 'list': list, 'region': region, 'unsent': unsent}),
  );

  void _save({bool sent = false}) {
    unsent = !sent;
    _write();
    version++;
    notifyListeners();
  }

  Map<String, dynamic> toSync() => {'progress': progress, 'list': list, 'region': region};

  void markSent() {
    unsent = false;
    _write();
  }

  // Takes in the account's copy. Each title's newest progress wins. The account's list and
  // country win too, unless this device has changes it never sent, which are kept alongside.
  void merge(Map<String, dynamic> saved) {
    final theirs = (saved['progress'] as Map? ?? const {}).cast<String, dynamic>();
    final next = {...progress};
    for (final e in theirs.entries) {
      final mine = next[e.key] as Map<String, dynamic>?;
      final theirTime = (e.value as Map<String, dynamic>)['updated'] as int? ?? 0;
      if (mine == null || (mine['updated'] as int? ?? 0) < theirTime) next[e.key] = e.value;
    }
    final theirList = (saved['list'] as List? ?? const []).cast<String>();
    final fresh = unsent;
    progress = next;
    list = fresh ? {...list, ...theirList}.toList() : theirList;
    if (!fresh) region = saved['region'] as String? ?? region;
    _save(sent: !fresh);
  }

  void clearProgress(String key) {
    progress = {...progress}..remove(key);
    _save();
  }

  void toggleList(String slug) {
    list = list.contains(slug) ? list.where((s) => s != slug).toList() : [slug, ...list];
    _save();
  }

  void setRegion(String code) {
    if (code == region) return;
    region = code;
    _save();
  }

  void saveProgress(String key, double time, double duration) {
    if (duration <= 0 || !duration.isFinite) return;
    // Treat the last few minutes (credits) as finished.
    if (duration - time < 180) {
      progress = {...progress}..remove(key);
    } else if (time > 10) {
      progress = {
        ...progress,
        key: {'time': time, 'duration': duration, 'updated': DateTime.now().millisecondsSinceEpoch},
      };
    } else {
      return;
    }
    _save();
  }

  // An episode is saved as `slug/season:episode`; a series shows once, at the latest.
  List<Map<String, dynamic>> get continueWatching {
    final seen = <String>{};
    final sorted = progress.entries.toList()
      ..sort((a, b) => (b.value['updated'] as int).compareTo(a.value['updated'] as int));
    return [
      for (final e in sorted)
        if (seen.add(e.key.split('/').first))
          {
            'slug': e.key.split('/').first,
            'ep': e.key.contains('/') ? e.key.split('/').last : null,
            ...(e.value as Map<String, dynamic>),
          },
    ];
  }
}
