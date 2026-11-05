// What the add-ons offer for a title or episode, as src/lib/streams.js. Stream addresses expire,
// so an answer is never kept.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../access/access_client.dart';
import '../data/catalogue.dart' as data;
import '../data/names.dart';
import 'stream_info.dart';
import 'torrents.dart';

const _leftOut = {
  'torrent': ('torrent', 'torrents'),
  'download': ('needing a download', 'needing a download'),
  'headers': ('needing the Stremio app', 'needing the Stremio app'),
  'insecure': ('on an insecure link', 'on an insecure link'),
};

// "2 torrents and 1 on an insecure link", for what was offered and can't be used.
String leftOut(Map<String, dynamic> why) {
  final parts = [
    for (final e in why.entries)
      () {
        final n = e.value as int;
        final (one, many) = _leftOut[e.key] ?? ('in another format', 'in another format');
        return e.key == 'torrent' ? '$n ${n == 1 ? one : many}' : '$n $one';
      }(),
  ];
  if (parts.length < 2) return parts.firstOrNull ?? '';
  return '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
}

String episodeLabel(String ep) {
  final [season, episode] = ep.split(':');
  return 'Season $season, episode $episode';
}

// Names a stream in an address, without showing where it comes from.
String streamKey(String url) {
  var h = 5381;
  for (final c in url.codeUnits) {
    h = (h * 33 + c).toSigned(32);
  }
  return (h & 0xFFFFFFFF).toRadixString(36);
}

String watchHref(String slug, String? ep, [Map<String, String> extra = const {}]) {
  final query = {'ep': ?ep, ...extra};
  return Uri(path: '/watch/$slug', queryParameters: query.isEmpty ? null : query).toString();
}

class Stream {
  Stream(this.raw);

  final Map<String, dynamic> raw;

  String get url => raw['url'] as String? ?? '';
  String? get externalUrl => raw['externalUrl'] as String?;
  String get kind => raw['kind'] as String? ?? 'file';
  String get addon => raw['addon'] as String? ?? '';
  String get name => raw['name'] as String? ?? addon;
  String? get title => raw['title'] as String?;
  String? get description => raw['description'] as String?;
  bool get playsHere => kind != 'link';
  bool get cantSeek => raw['seeks'] == false;
  bool get uncertain => raw['uncertain'] == true;
  String? get bingeGroup => (raw['behaviorHints'] as Map?)?['bingeGroup'] as String?;
  String? get filename => (raw['behaviorHints'] as Map?)?['filename'] as String?;
  String? get audio => raw['audio'] as String?;
  // The file's size in bytes, when the add-on sent it as a number or the host told the check.
  int? get bytes {
    for (final n in [(raw['behaviorHints'] as Map?)?['videoSize'], raw['size']]) {
      if (n is num && n.isFinite && n > 0) return n.toInt();
    }
    return null;
  }

  // Which file in a torrent is the film, when the add-on says.
  // An add-on may send it as 3.0, or as nonsense, which counts as not said.
  int? get fileIdx {
    final n = raw['fileIdx'];
    if (n is! num || !n.isFinite || n < 0 || n > 100000) return null;
    return n.toInt();
  }

  // Why an approved torrent is legal, as the admin recorded it.
  String? get licence => raw['licence'] as String?;
  // The request headers a host needs, which the service passes on from the add-on.
  // Only text names and values; anything else an add-on sends is left out.
  Map<String, String> get headers => {
    for (final e in (raw['headers'] as Map? ?? const {}).entries)
      if (e.key is String && e.value is String) e.key as String: e.value as String,
  };
  List<Subtitle> get subtitles => Subtitle.list(raw['subtitles']);
}

class Subtitle {
  const Subtitle({
    required this.id,
    required this.url,
    required this.lang,
    this.label,
    this.release,
  });

  final String id, url, lang;
  final String? label, release;

  static List<Subtitle> list(Object? raw) => [
    for (final s in (raw as List? ?? const []).cast<Map<String, dynamic>>())
      Subtitle(
        id: '${s['id'] ?? s['url']}',
        url: s['url'] as String? ?? '',
        lang: s['lang'] as String? ?? 'und',
        label: s['label'] as String?,
        release: s['release'] as String?,
      ),
  ];
}

class StreamAnswer {
  const StreamAnswer({
    this.streams = const [],
    this.subtitles = const [],
    this.skipped = 0,
    this.skippedWhy = const {},
    this.failed = const [],
    this.error = false,
  });

  final List<Stream> streams;
  final List<Subtitle> subtitles;
  final int skipped;
  final Map<String, dynamic> skippedWhy;
  final List<String> failed;
  final bool error;
}

// A film that comes with Watcher plays from its own copy; everything else asks the add-ons.
// With no IMDb id the service searches them by name. `again` asks past the service's cache.
Future<StreamAnswer> findStreams(
  Api api,
  data.Title movie,
  String? ep, {
  bool again = false,
}) async {
  final own = curated[movie.slug];
  if (own != null) {
    final torrent = archiveTorrent(own.$1);
    return StreamAnswer(
      streams: [
        for (final (i, url) in [own.$1, ?own.$2].indexed)
          Stream({
            'url': url,
            'kind': 'file',
            'addon': 'Watcher',
            'name': i == 0 ? 'Watcher' : 'Watcher, lower quality',
          }),
        if (torrent != null)
          Stream({
            'url': torrent,
            'kind': 'torrent',
            'addon': 'Internet Archive',
            'name': 'Watcher, by torrent',
          }),
      ],
    );
  }
  final preview = Platform.environment['WATCHER_STREAMS'];
  if (preview != null) {
    return readAnswer(jsonDecode(await File(preview).readAsString()) as Map<String, dynamic>);
  }
  final type = ep != null ? 'series' : 'movie';
  final tconst = movie.tconst ?? '';
  final Uri address;
  if (RegExp(r'^tt\d').hasMatch(tconst)) {
    address = Uri(
      path: '/v1/streams',
      queryParameters: {
        'type': type,
        'id': ep != null ? '$tconst:$ep' : tconst,
        if (again) 'fresh': '1',
      },
    );
  } else {
    final names = (movie.record?['names'] as List? ?? const []).cast<String>();
    address = Uri(
      path: '/v1/streams',
      queryParameters: {
        'type': type,
        'name': [movie.title, ...names],
        'year': '${movie.year ?? ''}',
        'ep': ep ?? '',
        if (again) 'fresh': '1',
      },
    );
  }
  final answer = await api.send('GET', '$address');
  if (!answer.ok) return const StreamAnswer(error: true);
  return readAnswer(answer.data);
}

StreamAnswer readAnswer(Map<String, dynamic> d) => StreamAnswer(
  streams: [for (final s in (d['streams'] as List? ?? const [])) Stream(s as Map<String, dynamic>)],
  subtitles: Subtitle.list(d['subtitles']),
  skipped: d['skipped'] as int? ?? 0,
  skippedWhy: (d['skippedWhy'] as Map? ?? const {}).cast<String, dynamic>(),
  failed: (d['failed'] as List? ?? const []).map((f) => '$f').toList(),
);

// Streams in the order to try them: the chosen one, then those from the same group as the last
// episode (Stremio's `bingeGroup`), then the rest by what's best for this screen, connection and
// sound language (see stream_info.dart), with those that can't skip ahead last.
List<Stream> playOrder(
  List<Stream> streams,
  String? pick,
  String? binge, {
  Viewing viewing = const Viewing(),
}) {
  final list = streams.where((s) => s.playsHere).toList();
  int score(Stream s) =>
      (pick != null && streamKey(s.url) == pick ? 0 : 8) +
      (binge != null && s.bingeGroup == binge ? 0 : 4) +
      (s.cantSeek ? 2 : 0) +
      (s.uncertain ? 1 : 0);
  final best = {for (final s in list) s: bestScore(StreamInfo.of(s), viewing)};
  final ranked = list.indexed.toList()
    ..sort((a, b) {
      final by = score(a.$2) - score(b.$2);
      if (by != 0) return by;
      final match = best[a.$2]! - best[b.$2]!;
      return match != 0 ? match : a.$1 - b.$1;
    });
  return ranked.map((e) => e.$2).toList();
}

// The episode after `ep` ("season:episode"), running on into the next season.
String? nextEpisode(List<data.Season> seasons, String ep) {
  final list = [
    for (final s in seasons)
      if (s.number != 0)
        for (final e in s.episodes)
          if (e.number != null && e.number != 0) '${s.number}:${e.number}',
  ];
  final at = list.indexOf(ep);
  return at >= 0 && at + 1 < list.length ? list[at + 1] : null;
}

String languageName(String code) =>
    const {'own': 'Your files', 'file': 'In the file'}[code] ??
    languageNames[code] ??
    _threeLetter[code] ??
    code;

// Add-ons mostly use three-letter codes, which the catalogue's list doesn't.
const _threeLetter = {
  'eng': 'English',
  'hin': 'Hindi',
  'spa': 'Spanish',
  'fra': 'French',
  'fre': 'French',
  'ger': 'German',
  'deu': 'German',
  'ita': 'Italian',
  'por': 'Portuguese',
  'pob': 'Portuguese (Brazil)',
  'rus': 'Russian',
  'ara': 'Arabic',
  'jpn': 'Japanese',
  'kor': 'Korean',
  'chi': 'Chinese',
  'zho': 'Chinese',
  'tam': 'Tamil',
  'tel': 'Telugu',
  'ben': 'Bengali',
  'mal': 'Malayalam',
  'kan': 'Kannada',
  'mar': 'Marathi',
  'tur': 'Turkish',
  'pol': 'Polish',
  'dut': 'Dutch',
  'nld': 'Dutch',
  'swe': 'Swedish',
  'nor': 'Norwegian',
  'dan': 'Danish',
  'fin': 'Finnish',
  'gre': 'Greek',
  'ell': 'Greek',
  'heb': 'Hebrew',
  'ind': 'Indonesian',
  'tha': 'Thai',
  'vie': 'Vietnamese',
  'ukr': 'Ukrainian',
  'rum': 'Romanian',
  'ron': 'Romanian',
  'hun': 'Hungarian',
  'cze': 'Czech',
  'ces': 'Czech',
  'bul': 'Bulgarian',
  'hrv': 'Croatian',
  'srp': 'Serbian',
  'und': 'Other',
};

Set<String> _words(String text) => text
    .toLowerCase()
    .replaceFirst(RegExp(r'\.[a-z0-9]{2,4}$'), '')
    .split(RegExp('[^a-z0-9]+'))
    .where((w) => w.length > 1)
    .toSet();

class SubtitleGroup {
  const SubtitleGroup(this.lang, this.name, this.matched, this.items);

  final String lang, name;
  final bool matched;
  final List<Subtitle> items;
}

// Subtitles by language, each with its closest match to the stream first: subtitles made for
// the same release are the ones that stay in sync. Your own files first, the rest by name.
List<SubtitleGroup> subtitleGroups(List<Subtitle> list, Stream? stream) {
  final video = _words([stream?.name, stream?.title, stream?.filename].nonNulls.join(' '));
  int likeness(Subtitle s) => _words(s.release ?? '').where(video.contains).length;
  final groups = <String, List<Subtitle>>{};
  for (final s in list) {
    (groups[s.lang] ??= []).add(s);
  }
  final result = [
    for (final e in groups.entries)
      () {
        final scored = [...e.value]..sort((a, b) => likeness(b) - likeness(a));
        return SubtitleGroup(
          e.key,
          languageName(e.key),
          likeness(scored.first) > likeness(scored.last),
          scored,
        );
      }(),
  ];
  // Your own files first, the subtitles in the film's file last: choosing one of those mid-film
  // makes the player read the film again, which subtitles from the add-ons never do.
  int rank(SubtitleGroup g) => g.lang == 'own' ? 0 : (g.lang == 'file' ? 2 : 1);
  return result..sort((a, b) {
    final r = rank(a) - rank(b);
    return r != 0 ? r : a.name.compareTo(b.name);
  });
}

// A subtitle from the service, saved where the player can read it. Needs the session, which a
// player can't send. Null if it can't be had.
Future<String?> fetchSubtitle(Api api, Subtitle s) async {
  if (!s.url.startsWith('/')) return s.url;
  final path = s.url.replaceFirst('/api/subtitle', '/v1/subtitle');
  final text = await api.text(path);
  if (text == null) return null;
  final folder = await getTemporaryDirectory();
  final file = File('${folder.path}/watcher-sub-${streamKey(s.url)}.vtt');
  await file.writeAsString(text);
  return file.path;
}

// Whether a stream's host answers: true, false, or null when it can't be told, as with a slow
// host or one that refuses a plain request. Only a clear no rules a stream out.
Future<bool?> checkStream(Stream stream, {Duration limit = const Duration(seconds: 6)}) async {
  // A torrent's peers can't be checked ahead: the helper finds out when it opens.
  if (stream.kind == 'torrent') return null;
  final uri = Uri.tryParse(stream.url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
    try {
      return await File(stream.url).exists();
    } on Object {
      return false;
    }
  }
  final http = HttpClient()..connectionTimeout = limit;
  http.userAgent = 'libmpv';
  // Whatever goes wrong, the check answers: a header the request refuses, an address with no
  // host, or anything else must not leave the player waiting forever.
  try {
    Future<bool?> ask() async {
      final request = await http.getUrl(uri);
      stream.headers.forEach(request.headers.set);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final response = await request.close();
      final status = response.statusCode;
      final type = response.headers.contentType?.mimeType ?? '';
      if (status == 404 || status == 410 || status >= 500) return false;
      if (status >= 400) return null;
      if (stream.kind == 'file' && type == 'text/html') return false;
      // The host's answer says how big the whole file is, for a stream whose add-on didn't.
      final total = status == 206
          ? int.tryParse(
              response.headers.value(HttpHeaders.contentRangeHeader)?.split('/').last ?? '',
            )
          : status == 200
          ? response.contentLength
          : null;
      if (stream.bytes == null && stream.kind == 'file' && total != null && total > 0) {
        try {
          stream.raw['size'] = total;
        } on UnsupportedError {
          // A fixed list from the app itself; it goes without.
        }
      }
      return true;
    }

    return await ask().timeout(limit);
  } on TimeoutException {
    return null;
  } on IOException {
    return false;
  } on Object {
    return null;
  } finally {
    http.close(force: true);
  }
}

// Seconds from "1:02:03", "2:03" or "90"; null for anything else.
int? parseTime(String text) {
  final parts = text.trim().split(':');
  if (parts.length > 3 || parts.any((p) => !RegExp(r'^\d+$').hasMatch(p))) return null;
  return parts.fold<int>(0, (total, p) => total * 60 + int.parse(p));
}
