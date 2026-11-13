// The sound languages Watcher looks for, in order, and one way of writing each language.

// Hindi, then English; for anime, Japanese, then Hindi, then English.
List<String> soundOrder({bool anime = false}) =>
    anime ? const ['jpn', 'hin', 'eng'] : const ['hin', 'eng'];

const _codes = {
  'hi': 'hin',
  'hindi': 'hin',
  'en': 'eng',
  'english': 'eng',
  'ja': 'jpn',
  'jp': 'jpn',
  'japanese': 'jpn',
  'ta': 'tam',
  'tamil': 'tam',
  'te': 'tel',
  'telugu': 'tel',
  'es': 'spa',
  'spanish': 'spa',
  'fr': 'fra',
  'fre': 'fra',
  'french': 'fra',
  'de': 'deu',
  'ger': 'deu',
  'german': 'deu',
  'ko': 'kor',
  'korean': 'kor',
};

// "hi", "hin", "Hindi" and "hi-IN" are one language: "hin".
String soundCode(String language) {
  final l = language.trim().toLowerCase().split(RegExp('[-_ ]')).first;
  return _codes[l] ?? l;
}

bool sameSound(String a, String b) =>
    a.trim().isNotEmpty && b.trim().isNotEmpty && soundCode(a) == soundCode(b);

// Where the first language of [order] that [heard] has comes in the order; null for none.
int? placeIn(List<String> order, Iterable<String> heard) {
  for (final (i, wanted) in order.indexed) {
    if (heard.any((h) => sameSound(h, wanted))) return i;
  }
  return null;
}
