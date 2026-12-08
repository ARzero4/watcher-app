// Skip times this device has for series, beyond those in the catalogue. When an episode's times
// aren't on the device, the service is asked for its series (POST /v1/segments): it answers with
// what it keeps, and the first ask for a series has it find the whole series, once. What comes
// back is kept here per series, so each series is asked about rarely, and its times are known
// with no connection after that. Times found here (by matching episodes' sound) or marked by
// hand are kept beside them and sent to the service (report).
import 'dart:convert';
import 'dart:io';

import '../access/access_client.dart';
import '../data/safe_write.dart';
import 'segments.dart';

const _day = Duration(days: 1);

// Whether a series is still airing, from the status the catalogue keeps in its record (TMDB's
// words); null when it doesn't say.
bool? airingOf(Object? status) => switch (status) {
  'Returning Series' || 'In Production' || 'Planned' || 'Pilot' => true,
  'Ended' || 'Canceled' => false,
  _ => null,
};

class SkipStore {
  SkipStore(this.file) {
    try {
      _series = (jsonDecode(file.readAsStringSync()) as Map).cast<String, dynamic>();
    } on Object {
      // Nothing kept yet, or a damaged file: asked again.
    }
  }

  final File file;
  // By IMDb id: when it was asked, what the service said ('ready', 'none' or 'fetching'), the
  // times by "season:episode", whether the series was airing then, and this device's own times
  // ('mine': by how they were found, 'hand' or 'matched', then by "season:episode").
  Map<String, dynamic> _series = {};

  // Each part from this device's hand marks first, then [catalogue] (the catalogue's own times,
  // when it has any for the episode), then the service's, then what this device matched itself.
  // Null when none of them has any.
  SkipTimes? timesFor(String imdb, int season, int episode, {SkipTimes? catalogue}) {
    final kept = _series[imdb];
    if (kept is! Map) return catalogue;
    final key = '$season:$episode';
    Map? of(Object? by) {
      final times = by is Map ? by[key] : null;
      return times is Map ? times : null;
    }

    final mine = kept['mine'] is Map ? kept['mine'] as Map : const {};
    Span? part(List<Map?> sources, String name, {bool open = false}) {
      for (final times in sources) {
        final value = times?[name];
        if (value is! List || value.isEmpty || value[0] is! num) continue;
        final start = (value[0] as num).toDouble();
        final end = value.length > 1 && value[1] is num ? (value[1] as num).toDouble() : null;
        if (end == null && open) return (start: start, end: double.infinity);
        if (end != null && end > start) return (start: start, end: end);
      }
      return null;
    }

    SkipTimes from(List<Map?> sources) => SkipTimes(
      intro: part(sources, 'intro'),
      recap: part(sources, 'recap'),
      credits: part(sources, 'credits', open: true),
    );
    final found = from([of(mine['hand'])])
        .or(catalogue)
        .or(from([of(kept['episodes']), of(mine['matched'])]));
    return found.intro == null && found.recap == null && found.credits == null ? null : found;
  }

  // Series asked about over [age] ago that hold no times of this device's own: what the service
  // said then, which the next play would ask for again anyway (data/tidy.dart lets them go).
  List<String> stale({required Duration age, DateTime? now}) {
    final before = (now ?? DateTime.now()).subtract(age).millisecondsSinceEpoch;
    return [
      for (final MapEntry(:key, :value) in _series.entries)
        if (value is Map &&
            !(value['mine'] is Map && (value['mine'] as Map).isNotEmpty) &&
            ((value['at'] as num?) ?? 0) < before)
          key,
    ];
  }

  // Lets [imdbs] go; how many did.
  int forget(Iterable<String> imdbs) {
    var gone = 0;
    for (final id in imdbs) {
      if (_series.remove(id) != null) gone++;
    }
    if (gone > 0) writeSafely(file, jsonEncode(_series));
    return gone;
  }

  // Whether the service should be asked about a series now: never asked, still being found by
  // the service a while ago, or old enough that new episodes may have times. One with none is
  // asked again after two weeks while it's airing, as the service looks again then too.
  bool due(String imdb, {DateTime? now}) {
    final kept = _series[imdb];
    if (kept is! Map) return true;
    final at = DateTime.fromMillisecondsSinceEpoch((kept['at'] as num?)?.toInt() ?? 0);
    final age = (now ?? DateTime.now()).difference(at);
    return switch (kept['state']) {
      'ready' => age > _day * 7,
      'none' => age > _day * (kept['airing'] == true ? 14 : 30),
      // Still being found: asked again soon, so the next episode gets what's come in.
      _ => age > const Duration(seconds: 20),
    };
  }

  // Asks the service for a series, with its episodes (which only the catalogue here lists),
  // and keeps the answer. Returns whether the service is still finding them.
  // [want] is the episode playing, which the service answers at once if it can. [airing] is
  // whether the series is still airing (airingOf the catalogue's status), so one with no times
  // is looked at again sooner. An ask for the same series and episode while one is under way
  // (another copy of it starting, the ask again 20 s on) shares that one rather than sending
  // another, which the service would answer the same.
  Future<bool> ask(
    Api api,
    String imdb,
    List<(int, int)> episodes, {
    (int, int)? want,
    bool? airing,
  }) {
    final key = '$imdb ${want?.$1}:${want?.$2}';
    return _asking[key] ??= _ask(api, imdb, episodes, want: want, airing: airing).whenComplete(() {
      // Not `=> remove`: that hands back this same future, which whenComplete would wait on.
      _asking.remove(key);
    });
  }

  final _asking = <String, Future<bool>>{};

  Future<bool> _ask(
    Api api,
    String imdb,
    List<(int, int)> episodes, {
    (int, int)? want,
    bool? airing,
  }) async {
    final answer = await api.send(
      'POST',
      '/v1/segments',
      body: {
        'imdb': imdb,
        'episodes': [
          for (final (s, e) in episodes) [s, e],
        ],
        if (want != null) 'want': [want.$1, want.$2],
        'airing': ?airing,
      },
    );
    if (!answer.ok) return false;
    final state = answer.data['state'];
    final mine = _series[imdb] is Map ? (_series[imdb] as Map)['mine'] : null;
    _series[imdb] = {
      'at': DateTime.now().millisecondsSinceEpoch,
      'state': state,
      'episodes': answer.data['episodes'] ?? const {},
      'airing': ?airing,
      'mine': ?mine,
    };
    writeSafely(file, jsonEncode(_series));
    return state == 'fetching';
  }

  // Times found on this device for an episode, [method] 'matched' (by its sound, [confidence]
  // 0 to 1) or 'hand' (marked in the player). Kept here at once, so this device uses them
  // straight away, and sent to the service, which serves them to every device once another
  // agrees or the match is sure; a failure to send is let go. Credits ending at infinity run to
  // the end. [length] is the episode's, in seconds, which the service needs for credits with no
  // end.
  Future<void> report(
    Api api, {
    required String imdb,
    required int season,
    required int episode,
    Span? intro,
    Span? recap,
    Span? credits,
    required String method,
    double? confidence,
    double? length,
  }) async {
    assert(method == 'matched' || method == 'hand');
    final parts = <String, List<double?>>{
      for (final (name, span) in [('intro', intro), ('recap', recap), ('credits', credits)])
        if (span != null && span.start >= 0 && span.end > span.start)
          name: [span.start, span.end.isFinite ? span.end : null],
    };
    if (parts.isEmpty) return;
    final kept = (_series[imdb] as Map?)?.cast<String, dynamic>() ?? {'at': 0};
    final mine = (kept['mine'] as Map?)?.cast<String, dynamic>() ?? {};
    final found = (mine[method] as Map?)?.cast<String, dynamic>() ?? {};
    final key = '$season:$episode';
    found[key] = {...?(found[key] as Map?)?.cast<String, dynamic>(), ...parts};
    _series[imdb] = {
      ...kept,
      'mine': {...mine, method: found},
    };
    writeSafely(file, jsonEncode(_series));
    try {
      await api.send(
        'POST',
        '/v1/segments/report',
        body: {
          'imdb': imdb,
          'season': season,
          'episode': episode,
          'method': method,
          if (method == 'matched') 'confidence': (confidence ?? 0).clamp(0, 1),
          'length': ?length,
          for (final MapEntry(:key, :value) in parts.entries)
            key: {'start': value[0], 'end': value[1]},
        },
      );
    } on Object {
      // Kept here all the same; the service hears of it from the next device that finds it.
    }
  }
}
