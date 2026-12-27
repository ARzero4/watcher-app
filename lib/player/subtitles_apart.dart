// Subtitles from the add-ons, asked for on their own (/v1/subtitles) beside the streams, so the
// list of streams doesn't wait for subtitle add-ons. A service from before this has no such route
// and sends the subtitles with the streams instead: then this finds none, and those are used.
import 'dart:io';

import '../access/access_client.dart';
import '../data/catalogue.dart' as data;
import '../data/names.dart';
import 'streams.dart';

// A title's or an episode's subtitles, asked the way findStreams asks for streams. Nothing for a
// film that comes with Watcher, as findStreams asks the add-ons nothing for one.
Future<List<Subtitle>> findSubtitles(Api api, data.Title movie, String? ep) async {
  if (curated[movie.slug] != null || Platform.environment['WATCHER_STREAMS'] != null) {
    return const [];
  }
  final type = ep != null ? 'series' : 'movie';
  final tconst = movie.tconst ?? '';
  final names = (movie.record?['names'] as List? ?? const []).cast<String>();
  final address = Uri(
    path: '/v1/subtitles',
    queryParameters: RegExp(r'^tt\d').hasMatch(tconst)
        ? {'type': type, 'id': ep != null ? '$tconst:$ep' : tconst}
        : {
            'type': type,
            'name': [movie.title, ...names],
            'year': '${movie.year ?? ''}',
            'ep': ep ?? '',
          },
  );
  try {
    final answer = await api.send('GET', '$address');
    return answer.ok ? Subtitle.list(answer.data['subtitles']) : const [];
  } on Object {
    return const [];
  }
}

// [found] with [more] subtitles added, each address once.
StreamAnswer withSubtitles(StreamAnswer found, List<Subtitle> more) {
  final known = {for (final s in found.subtitles) s.url};
  return StreamAnswer(
    streams: found.streams,
    subtitles: [...found.subtitles, ...more.where((s) => known.add(s.url))],
    skipped: found.skipped,
    skippedWhy: found.skippedWhy,
    failed: found.failed,
    pending: found.pending,
    error: found.error,
  );
}
