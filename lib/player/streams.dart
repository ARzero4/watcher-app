// What the add-ons offer for a title or episode, as src/lib/streams.js. Stream addresses expire,
// so an answer is never kept.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../access/access_client.dart';
import '../data/catalogue.dart' as data;
import '../data/names.dart';
import 'probe.dart';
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

// What a stream is, from the one source field a Stremio stream object carries, and so how it
// plays: a web file (through the fast lane, or directly), an HLS or DASH list, a torrent (the
// helper), a stored RAR or ZIP (mpv's archive://), a live stream (directly, nothing fetched
// ahead), a file on this device (directly), or a link that opens in the browser (YouTube, a web
// page). Usenet and anything else can't be streamed here.
enum Input { web, hls, dash, torrent, archive, live, local, youtube, link, usenet, none }

// Addresses mpv reads itself, as a live stream: no host to check or fetch ahead from.
final _liveSchemes = RegExp(r'^(rtmps?|rtsps?|rtp|srt|udp|mms[ht]?)://', caseSensitive: false);
const _archiveLists = ['rarUrls', 'zipUrls', '7zipUrls', 'tgzUrls', 'tarUrls'];

Input inputOf(Map<String, dynamic> raw) {
  final kind = raw['kind'];
  final url = raw['url'] is String ? raw['url'] as String : '';
  String? ytId() => raw['ytId'] is String ? raw['ytId'] as String : null;
  if (kind == 'link') {
    final to = raw['externalUrl'];
    final youtube = ytId() != null || (to is String && RegExp(r'youtu\.?be').hasMatch(to));
    return youtube ? Input.youtube : Input.link;
  }
  if (kind == 'torrent' || (url.isEmpty && raw['infoHash'] is String)) return Input.torrent;
  if (kind == 'archive') return Input.archive;
  if (url.isNotEmpty) {
    if (_liveSchemes.hasMatch(url)) return Input.live;
    if (url.startsWith('magnet:')) return Input.torrent;
    final web = url.startsWith('http://') || url.startsWith('https://');
    if (!web) return Input.local;
    if (raw['live'] == true) return Input.live;
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    if (kind == 'hls' || (kind == null && path.endsWith('.m3u8'))) return Input.hls;
    if (kind == 'dash' || (kind == null && path.endsWith('.mpd'))) return Input.dash;
    return Input.web;
  }
  if (ytId() != null) return Input.youtube;
  if (_archiveLists.any((k) => raw[k] is List && (raw[k] as List).isNotEmpty)) return Input.archive;
  if (raw['nzbUrl'] is String) return Input.usenet;
  if (raw['externalUrl'] is String) return Input.link;
  return Input.none;
}

class Stream {
  Stream(this.raw);

  final Map<String, dynamic> raw;

  // The address: the stream's own, a torrent's magnet from its hash, or a stored archive's.
  String get url {
    final own = raw['url'];
    if (own is String && own.isNotEmpty) return own;
    final hash = raw['infoHash'];
    if (hash is String && RegExp(r'^[0-9a-fA-F]{40}$').hasMatch(hash)) {
      return 'magnet:?xt=urn:btih:${hash.toLowerCase()}';
    }
    return archive?.first ?? '';
  }

  String? get externalUrl {
    final to = raw['externalUrl'];
    if (to is String) return to;
    final yt = raw['ytId'];
    return yt is String ? 'https://www.youtube.com/watch?v=${Uri.encodeComponent(yt)}' : null;
  }

  Input get input => inputOf(raw);
  String get kind {
    final said = raw['kind'];
    if (said is String) return said;
    return switch (input) {
      Input.hls => 'hls',
      Input.dash => 'dash',
      Input.torrent => 'torrent',
      Input.archive => 'archive',
      Input.youtube || Input.link => 'link',
      Input.usenet || Input.none => 'none',
      Input.web || Input.live || Input.local => 'file',
    };
  }

  String get addon => raw['addon'] as String? ?? '';
  String get name => raw['name'] as String? ?? addon;
  String? get title => raw['title'] as String?;
  String? get description => raw['description'] as String?;
  // Plays in the player. Links open in the browser instead; what can't be streamed here (a
  // protected stream, Usenet, an archive that needs downloading first) isn't offered at all.
  bool get playsHere => kind != 'link' && kind != 'none' && notOffered == null;
  // Why a stream can't be played here, or null when it can.
  String? get notOffered {
    if (drm) return 'protected';
    return switch (input) {
      Input.usenet || Input.none => 'other',
      Input.archive when (archive?.length ?? 0) != 1 || raw['compressed'] == true => 'download',
      _ => null,
    };
  }

  // A live stream: played directly, nothing fetched or kept ahead of the live edge, no place
  // saved. Found by its address, or by the tester reading its list (tester.dart).
  bool get live => input == Input.live;
  // A protected stream (Widevine, PlayReady, FairPlay), found by the tester in its list: the
  // player can't decode it, so it isn't offered.
  bool get drm => raw['drm'] == true;
  // A stored archive's volumes, in order. Only a single one can be streamed.
  List<String>? get archive {
    for (final k in _archiveLists) {
      final list = raw[k];
      if (list is! List || list.isEmpty) continue;
      return [
        for (final v in list)
          if (v is String) v else if (v is Map && v['url'] is String) v['url'] as String,
      ];
    }
    return null;
  }

  bool get cantSeek => raw['seeks'] == false;
  // The service's check found the file missing from its host. Only a hint: it's tried, later.
  bool get hostLacks => raw['answers'] == false;
  // Whether a browser may fail on it. Never used to order copies: the player plays MKV, HEVC and
  // any sound, so it says nothing here (and never means converting the stream).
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
  // The request headers a host needs: what the service passes on, and an add-on's own
  // proxyHeaders when a stream object comes straight from one. Sent on every request, by the
  // player, the fast lane and the tests alike. Only plain names and single-line values; anything
  // else is left out.
  Map<String, String> get headers {
    final hints = raw['behaviorHints'];
    final proxy = hints is Map ? hints['proxyHeaders'] : null;
    final asked = proxy is Map ? proxy['request'] : null;
    return {
      for (final from in [if (asked is Map) asked, raw['headers'] as Map? ?? const {}])
        for (final e in from.entries)
          if (e.key case final String k when RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$").hasMatch(k))
            if (e.value case final String v when !v.contains('\n') && !v.contains('\r')) k: v,
    };
  }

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
    this.pending,
    this.error = false,
  });

  final List<Stream> streams;
  final List<Subtitle> subtitles;
  final int skipped;
  final Map<String, dynamic> skippedWhy;
  final List<String> failed;
  // Null means an older service did not report discovery progress.
  final int? pending;
  final bool error;
}

// A film that comes with Watcher plays from its own copy; everything else asks the add-ons.
// With no IMDb id the service searches them by name. `again` asks past the service's cache. The
// add-ons' subtitles aren't waited for: the player asks findSubtitles beside this.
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
      pending: 0,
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
        // The add-ons' subtitles come on their own (subtitles_apart.dart).
        'subtitles': 'apart',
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
        // The add-ons' subtitles come on their own (subtitles_apart.dart).
        'subtitles': 'apart',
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
  pending: d['pending'] is int ? d['pending'] as int : null,
);

// Streams in the order to try them: the chosen one, then those from the same group as the last
// episode (Stremio's `bingeGroup`), then the rest by what's best for this screen, connection and
// sound language (see stream_info.dart), with those that can't skip ahead, or whose host didn't
// have them when the service asked, last. Whether a browser could play a copy doesn't count: an
// MP4 doesn't go above a sharper MKV. [weigh], when given, is the copy's whole score
// (best_copies.dart), in place of what its name alone says.
List<Stream> playOrder(
  List<Stream> streams,
  String? pick,
  String? binge, {
  Viewing viewing = const Viewing(),
  int Function(Stream)? weigh,
}) {
  final list = streams.where((s) => s.playsHere).toList();
  int score(Stream s) =>
      (pick != null && streamKey(s.url) == pick ? 0 : 8) +
      (binge != null && s.bingeGroup == binge ? 0 : 4) +
      (s.cantSeek || s.hostLacks ? 2 : 0);
  final best = {for (final s in list) s: weigh?.call(s) ?? bestScore(StreamInfo.of(s), viewing)};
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
// Only an episode that's out (data.episodeOut): one not aired yet is never Up next, the next
// episode's button or played by itself. [now] for tests.
String? nextEpisode(List<data.Season> seasons, String ep, {DateTime? now}) {
  final list = [
    for (final s in seasons)
      if (s.number != 0)
        for (final e in s.episodes)
          if (e.number != null && e.number != 0) ('${s.number}:${e.number}', e),
  ];
  final at = list.indexWhere((x) => x.$1 == ep);
  if (at < 0) return null;
  for (final (key, e) in list.skip(at + 1)) {
    if (data.episodeOut(e, now: now)) return key;
  }
  return null;
}

// The episode before `ep`, back into the season before.
String? previousEpisode(List<data.Season> seasons, String ep) {
  final list = [
    for (final s in seasons)
      if (s.number != 0)
        for (final e in s.episodes)
          if (e.number != null && e.number != 0) '${s.number}:${e.number}',
  ];
  final at = list.indexOf(ep);
  return at > 0 ? list[at - 1] : null;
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
  // English always first, then your own files, then the rest by name; the subtitles in the
  // film's file last: choosing one of those mid-film makes the player read the film again, which
  // subtitles from the add-ons never do.
  int rank(SubtitleGroup g) => g.lang == 'eng' || g.name == 'English'
      ? 0
      : g.lang == 'own'
      ? 1
      : g.lang == 'file'
      ? 3
      : 2;
  return result..sort((a, b) {
    final r = rank(a) - rank(b);
    return r != 0 ? r : a.name.compareTo(b.name);
  });
}

// The subtitle a key turns on: the best match in [language] (the one last chosen), then in
// English, then one in the film's own file named as English, then the first on offer.
Subtitle? subtitlesToTurnOn(List<SubtitleGroup> groups, String language) {
  Subtitle? inLanguage(String code) {
    if (code.isEmpty) return null;
    final name = languageName(code);
    return groups.where((g) => g.lang == code || g.name == name).firstOrNull?.items.firstOrNull;
  }

  final inFile = groups.where((g) => g.lang == 'file').expand((g) => g.items);
  return inLanguage(language) ??
      inLanguage('eng') ??
      inFile
          .where(
            (s) => RegExp(
              r'\b(english|eng|en)\b',
              caseSensitive: false,
            ).hasMatch(s.label ?? s.release ?? ''),
          )
          .firstOrNull ??
      groups.firstOrNull?.items.firstOrNull;
}

// A subtitle from the service, saved where the player can read it. Needs the session, which a
// player can't send. Null if it can't be had. Each fetch has a file of its own, so two players
// (the mini player and a full one) never read one another's half-written file; the player deletes
// its own as it closes (watch_page.dart), and tidy.dart any left after a day.
Future<String?> fetchSubtitle(Api api, Subtitle s) async {
  if (!s.url.startsWith('/')) return s.url;
  final path = s.url.replaceFirst('/api/subtitle', '/v1/subtitle');
  final text = await api.text(path);
  if (text == null) return null;
  return writeSubtitleFile((await getTemporaryDirectory()).path, streamKey(s.url), text);
}

// Writes [text] to a file of its own in [folder], named for [key]: in full under another name
// first, then renamed, so a reader never sees it half written. Its path.
Future<String> writeSubtitleFile(String folder, String key, String text) async {
  final name = '$folder/watcher-sub-$key-${DateTime.now().microsecondsSinceEpoch}-${_written++}';
  final part = File('$name.part');
  try {
    await part.writeAsString(text, flush: true);
    return (await part.rename('$name.vtt')).path;
  } on Object {
    await part.delete().then((_) {}, onError: (Object _) {});
    rethrow;
  }
}

var _written = 0;

// Whether [path] is one [fetchSubtitle] wrote, which its player deletes as it closes.
bool fetchedSubtitle(String path) =>
    !path.contains('://') && RegExp(r'[\\/]watcher-sub-[^\\/]+\.vtt$').hasMatch(path);

// Whether a stream's host answers: true, false, or null when it can't be told, as with a slow
// host or one that refuses a plain request. Only a clear no rules a stream out. [heard] is told
// what the host said, for the host's record and for the fast lane, which then needn't ask again.
// [ask] asks the host in place of askHost (the player's checks go through the fast lane, which
// keeps a debrid account's connections within its budget).
Future<bool?> checkStream(
  Stream stream, {
  Duration limit = const Duration(seconds: 6),
  void Function(HostAnswer)? heard,
  Future<HostAnswer> Function(Uri uri, Map<String, String> headers, Duration limit)? ask,
}) async {
  // A torrent's peers can't be checked ahead: the helper finds out when it opens. Nor can a live
  // stream's, nor a file Android hands over by its content:// address or as fd://N (opened by
  // MainActivity, and read only by the player).
  if (stream.kind == 'torrent' || stream.live) return null;
  final uri = Uri.tryParse(stream.url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
    if (uri != null && ['content', 'fd', 'fdclose'].any(uri.isScheme)) return null;
    try {
      return await (uri != null && uri.isScheme('file') ? File.fromUri(uri) : File(stream.url))
          .exists();
    } on Object {
      return false;
    }
  }
  // Whatever goes wrong, the check answers: askHost never throws, and gives up after [limit].
  final a =
      await (ask?.call(uri, stream.headers, limit) ?? askHost(uri, stream.headers, limit: limit));
  heard?.call(a);
  if (a.gone) return false;
  if (!a.answered || a.status! >= 400) return null;
  if (stream.kind == 'file' && a.html) return false;
  // The host's answer says how big the whole file is, for a stream whose add-on didn't.
  final total = a.total;
  if (stream.bytes == null && stream.kind == 'file' && total != null) {
    try {
      stream.raw['size'] = total;
    } on UnsupportedError {
      // A fixed list from the app itself; it goes without.
    }
  }
  return true;
}

// A link that expired mid-film (403 or 410): the same file in a fresh answer from the add-ons,
// from the same add-on when it still offers it, matched by name or by quality and size
// (sameStream), never just by being the first. Null when the fresh answer doesn't have it.
Stream? sameFileIn(List<Stream> fresh, Stream old) {
  final want = sameStream(old, StreamInfo.of(old));
  final named = !want.startsWith('url:');
  // With nothing that names the file, only the same add-on's copy of the same name will do.
  bool same(Stream s) => named
      ? sameStream(s, StreamInfo.of(s)) == want
      : s.addon == old.addon && s.name == old.name && s.title == old.title;
  final found = [
    for (final s in fresh)
      if (s.playsHere && s.kind == old.kind && same(s)) s,
  ];
  return found.where((s) => s.addon == old.addon).firstOrNull ?? found.firstOrNull;
}

// Whether the start of an archive ([head], its first few kilobytes) shows its first file kept
// as it is (stored), which can be read from any point and so streamed, or compressed, which
// can't. RAR (4 and 5), ZIP and tar; null for anything else, or when the start doesn't say.
bool? storedArchive(List<int> head) {
  bool starts(List<int> sig, [int at = 0]) =>
      head.length >= at + sig.length &&
      [for (var i = 0; i < sig.length; i++) head[at + i] == sig[i]].every((b) => b);
  if (starts(const [0x50, 0x4B, 0x03, 0x04])) {
    if (head.length < 10) return null;
    final encrypted = head[6] & 1 == 1;
    return !encrypted && head[8] | head[9] << 8 == 0;
  }
  if (starts('ustar'.codeUnits, 257)) return true;
  const rar = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07];
  if (starts([...rar, 0x00])) {
    // RAR 4: blocks after the 7-byte mark; the first file block (0x74) says its method at 25,
    // 0x30 for stored.
    var at = 7;
    while (at + 7 <= head.length) {
      final type = head[at + 2], flags = head[at + 3] | head[at + 4] << 8;
      final size = head[at + 5] | head[at + 6] << 8;
      if (type == 0x74) {
        if (at + 26 > head.length) return null;
        return flags & 0x04 == 0 && head[at + 25] == 0x30;
      }
      if (size < 7) return null;
      at += size;
    }
    return null;
  }
  if (starts([...rar, 0x01, 0x00])) {
    // RAR 5: headers of numbers 7 bits a byte; a file header (type 2) gives its compression,
    // whose method (bits 7 to 9) is 0 for stored.
    var at = 8;
    int? next() {
      var n = 0, shift = 0;
      while (at < head.length) {
        final b = head[at++];
        n |= (b & 0x7F) << shift;
        if (b & 0x80 == 0) return n;
        shift += 7;
        if (shift > 56) return null;
      }
      return null;
    }

    while (at + 4 < head.length) {
      at += 4; // its check sum
      final size = next(), start = at;
      final type = next(), flags = next();
      if (size == null || type == null || flags == null) return null;
      if (type == 2) {
        if (flags & 1 != 0 && next() == null) return null; // extra area size
        if (flags & 2 != 0 && next() == null) return null; // data size
        final fileFlags = next();
        if (fileFlags == null || next() == null || next() == null) return null;
        if (fileFlags & 2 != 0) at += 4;
        if (fileFlags & 4 != 0) at += 4;
        final compression = next();
        return compression == null ? null : (compression >> 7) & 7 == 0;
      }
      if (type == 4) return false; // encrypted throughout
      // The data that follows a header, when it says. Sizes past what any file could be (up
      // to 63 bits are written) would wrap below zero: the archive is then not understood.
      var data = 0;
      if (flags & 1 != 0) next();
      if (flags & 2 != 0) data = next() ?? 0;
      const most = 1 << 48;
      if (size < 0 || size > most || data < 0 || data > most) return null;
      at = start + size + data;
    }
    return null;
  }
  return null;
}

// mpv's address for a file inside an archive: the archive's own address, escaped, then the
// file's path inside it. With no path known, the archive itself, which mpv opens as a list of
// what's inside.
String archiveAddress(String archive, String? inside) => inside == null || inside.isEmpty
    ? archive
    : 'archive://${Uri.encodeComponent(archive)}|/${inside.replaceFirst(RegExp('^/+'), '')}';

// The first [bytes] of a web file, or null when the host doesn't send them. Never throws.
Future<List<int>?> readHead(
  String url,
  Map<String, String> headers, {
  int bytes = 64 * 1024,
  Duration limit = const Duration(seconds: 6),
}) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) return null;
  final http = HttpClient()
    ..connectionTimeout = limit
    ..userAgent = 'libmpv';
  try {
    final request = await http.getUrl(uri).timeout(limit);
    headers.forEach(request.headers.set);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${bytes - 1}');
    final response = await request.close().timeout(limit);
    if (response.statusCode >= 300) return null;
    final got = <int>[];
    await for (final chunk in response.timeout(limit)) {
      got.addAll(chunk);
      if (got.length >= bytes) break;
    }
    return got.length > bytes ? got.sublist(0, bytes) : got;
  } on Object {
    return null;
  } finally {
    http.close(force: true);
  }
}

// What the fast lane needs to know of a copy, from a check already made: its size and type, if
// its host gives parts. Null when it doesn't, or the check didn't say.
({int total, String? type})? laneKnows(HostAnswer? a) {
  final total = a?.total;
  if (a == null || !a.parts || a.html || total == null) return null;
  return (total: total, type: a.type);
}
