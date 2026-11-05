// Skip times this device has for series, beyond those in the catalogue. When an episode's times
// aren't on the device, the service is asked for its series (POST /v1/segments): it answers with
// what it keeps, and the first ask for a series has it find the whole series, once. What comes
// back is kept here per series, so each series is asked about rarely, and its times are known
// with no connection after that.
import 'dart:convert';
import 'dart:io';

import '../access/access_client.dart';
import '../data/safe_write.dart';
import 'segments.dart';

const _day = Duration(days: 1);

class SkipStore {
  SkipStore(this.file) {
    try {
      _series = (jsonDecode(file.readAsStringSync()) as Map).cast<String, dynamic>();
    } on Object {
      // Nothing kept yet, or a damaged file: asked again.
    }
  }

  final File file;
  // By IMDb id: when it was asked, what the service said ('ready', 'none' or 'fetching'), and
  // the times by "season:episode".
  Map<String, dynamic> _series = {};

  SkipTimes? timesFor(String imdb, int season, int episode) {
    final times = (_series[imdb]?['episodes'] as Map?)?['$season:$episode'];
    if (times is! Map) return null;
    Span? part(Object? value, {bool open = false}) {
      if (value is! List || value.isEmpty || value[0] is! num) return null;
      final start = (value[0] as num).toDouble();
      final end = value.length > 1 && value[1] is num ? (value[1] as num).toDouble() : null;
      if (end == null) return open ? (start: start, end: double.infinity) : null;
      return end > start ? (start: start, end: end) : null;
    }

    final found = SkipTimes(
      intro: part(times['intro']),
      recap: part(times['recap']),
      credits: part(times['credits'], open: true),
    );
    return found.intro == null && found.recap == null && found.credits == null ? null : found;
  }

  // Whether the service should be asked about a series now: never asked, still being found by
  // the service a while ago, or old enough that new episodes may have times.
  bool due(String imdb, {DateTime? now}) {
    final kept = _series[imdb];
    if (kept is! Map) return true;
    final at = DateTime.fromMillisecondsSinceEpoch((kept['at'] as num?)?.toInt() ?? 0);
    final age = (now ?? DateTime.now()).difference(at);
    return switch (kept['state']) {
      'ready' => age > _day * 7,
      'none' => age > _day * 30,
      // Still being found: asked again soon, so the next episode gets what's come in.
      _ => age > const Duration(seconds: 20),
    };
  }

  // Asks the service for a series, with its episodes (which only the catalogue here lists),
  // and keeps the answer. Returns whether the service is still finding them.
  // [want] is the episode playing, which the service answers at once if it can.
  Future<bool> ask(Api api, String imdb, List<(int, int)> episodes, {(int, int)? want}) async {
    final answer = await api.send(
      'POST',
      '/v1/segments',
      body: {
        'imdb': imdb,
        'episodes': [
          for (final (s, e) in episodes) [s, e],
        ],
        if (want != null) 'want': [want.$1, want.$2],
      },
    );
    if (!answer.ok) return false;
    final state = answer.data['state'];
    _series[imdb] = {
      'at': DateTime.now().millisecondsSinceEpoch,
      'state': state,
      'episodes': answer.data['episodes'] ?? const {},
    };
    writeSafely(file, jsonEncode(_series));
    return state == 'fetching';
  }
}
