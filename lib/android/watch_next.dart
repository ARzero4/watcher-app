// Android TV's Continue watching row on the TV's home screen: what Watcher's own Continue
// watching holds, as the TV's list takes it (WatchNext.kt), and the places a tap on one may open.
import '../access/invite_link.dart' show inviteCodeFrom;
import '../data/catalogue.dart' as data;
import '../player/room_link.dart' show roomCodeFrom;
import '../player/streams.dart' show watchHref;

// The most titles Watcher puts in the TV's row, the latest watched first.
const watchNextMost = 10;

// Watcher's own row on the TV's home screen (TvChannel.kt): My list in its order (the latest
// added first, or as arranged), each
// title the catalogue knows, with its poster. A tap opens its page.
List<Map<String, Object?>> myListEntries(
  List<String> list,
  data.Title? Function(String slug) titleOf, {
  int most = 30,
}) {
  final entries = <Map<String, Object?>>[];
  for (final slug in list) {
    if (entries.length >= most) break;
    if (slug.startsWith(data.folderPrefix)) continue;
    final m = titleOf(slug);
    if (m == null) continue;
    final poster = m.poster;
    entries.add({
      'key': slug,
      'title': m.title,
      'series': m.series,
      'year': ?m.year,
      'overview': ?m.overview,
      if (poster != null && poster.isNotEmpty && !poster.startsWith('/'))
        'picture': data.posterUrl(poster, 342),
      'place': '/title/$slug',
    });
  }
  return entries;
}

// The row's entries from Continue watching (Store.continueWatching), the latest first: each title
// the catalogue knows, with where it was left. An episode waiting at its very start (the next
// one, once the last was finished) is the TV's "next" kind, with no place in it yet. A picture
// only from the web's picture host, which the TV can fetch by itself.
List<Map<String, Object?>> watchNextEntries(
  List<Map<String, dynamic>> watching,
  data.Title? Function(String slug) titleOf, {
  int most = watchNextMost,
}) {
  final entries = <Map<String, Object?>>[];
  for (final p in watching) {
    if (entries.length >= most) break;
    final slug = p['slug'], ep = p['ep'];
    if (slug is! String || (ep != null && ep is! String)) continue;
    final m = titleOf(slug);
    if (m == null) continue;
    final time = (p['time'] as num?)?.toDouble() ?? 0;
    final duration = (p['duration'] as num?)?.toDouble() ?? 0;
    final next = duration <= 1;
    final parts = (ep as String?)?.split(':');
    final backdrop = m.backdrop, poster = m.poster;
    final picture = backdrop != null && backdrop.isNotEmpty
        ? data.imageUrl(backdrop, 780)
        : poster != null && poster.isNotEmpty && !poster.startsWith('/')
        ? data.posterUrl(poster, 342)
        : null;
    entries.add({
      'key': ep == null ? slug : '$slug/$ep',
      'title': m.title,
      if (parts != null && parts.length == 2) ...{'season': parts[0], 'episode': parts[1]},
      'year': ?m.year,
      'overview': ?m.overview,
      'picture': ?picture,
      'wide': backdrop != null && backdrop.isNotEmpty,
      'next': next,
      if (!next) ...{'position': (time * 1000).round(), 'duration': (duration * 1000).round()},
      'updated': (p['updated'] as num?)?.toInt() ?? 0,
      'place': watchHref(slug, ep),
    });
  }
  return entries;
}

// A place in Watcher a tap on the TV's row asked to open: a film's or an episode's player, or a
// title's page; or a search, from the system's search ("/all?q=..."); or Coming soon, from a
// notification about new episodes of several series; or a person's page, from "New from <person>";
// or a room to join, from a room's link (watcher://join/<CODE>, room_link.dart), as
// "/join/<CODE>"; or an invite (watcher://invite/<CODE>, invite_link.dart), as "/invite/<CODE>".
// Anything else is refused, as any app on the TV could ask. (MainActivity turns a player asked
// for by another app into the title's page: a film never starts streaming by itself.)
String? placeFrom(Object? said) {
  if (said is! String || said.length > 300) return null;
  if (roomCodeFrom(said) case final code?) return '/join/$code';
  if (inviteCodeFrom(said) case final code?) return '/invite/$code';
  final uri = Uri.tryParse(said);
  if (uri == null || uri.hasScheme || uri.hasAuthority || uri.hasFragment) return null;
  if (uri.path == '/coming') return uri.hasQuery ? null : '/coming';
  if (uri.path.startsWith('/person/')) return uri.hasQuery ? null : _personPlace(uri.path);
  if (uri.path == '/all') {
    final q = uri.queryParameters['q']?.trim() ?? '';
    if (uri.queryParameters.length != 1 || q.isEmpty || q.length > 100) return null;
    return Uri(path: '/all', queryParameters: {'q': q}).toString();
  }
  final match = RegExp(r'^/(watch|title)/([a-z0-9][a-z0-9-]*)$').firstMatch(uri.path);
  if (match == null) return null;
  final query = uri.queryParameters;
  final ep = query['ep'];
  if (query.keys.any((k) => k != 'ep') || ep != null && !RegExp(r'^\d+:\d+$').hasMatch(ep)) {
    return null;
  }
  if (match[1] == 'title') return ep == null ? '/title/${match[2]}' : null;
  return watchHref(match[2]!, ep);
}

// A person's page by their folded name (people.dart), checked once decoded: a name, not a path.
String? _personPlace(String path) {
  final String name;
  try {
    name = Uri.decodeComponent(path.substring('/person/'.length));
  } on Object {
    return null;
  }
  if (name.trim().isEmpty || name.length > 200 || RegExp(r'[/?#\\\x00-\x1f]').hasMatch(name)) {
    return null;
  }
  return '/person/${Uri.encodeComponent(name)}';
}
