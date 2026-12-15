// How films started on this device lately, kept so a slow or failed start can be looked into
// afterwards rather than guessed at: for each Play, how long the list, the race and the first
// picture took, the copy that played (its add-on, picture size and host), how many copies there
// were, and every copy passed over and why. Hosts only, never addresses: a debrid or add-on link
// carries the account's token. The last [StartLog.most] plays, in starts.json beside the store.
import 'dart:convert';
import 'dart:io';

import '../data/safe_write.dart';

class StartLog {
  StartLog(this.file);

  final File file;
  static const most = 100;

  List<Map<String, Object?>> read() {
    try {
      final list = jsonDecode(file.readAsStringSync());
      if (list is List) {
        return [
          for (final e in list)
            if (e is Map) e.cast<String, Object?>(),
        ];
      }
    } on Object {
      // None yet, or unreadable: start again.
    }
    return [];
  }

  // One play's start, added at the end; the oldest go past [most].
  Future<void> add(Map<String, Object?> entry) async {
    final all = [...read(), entry];
    final kept = all.length > most ? all.sublist(all.length - most) : all;
    await writeSafelyAsync(file, jsonEncode(kept));
  }
}

// A link's host alone, for the log: never its path or query, where tokens live.
String hostOnly(String? url) => Uri.tryParse(url ?? '')?.host ?? '';
