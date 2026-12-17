// The sound languages Watcher looks for, in order, and one way of writing each language.

// The sound language looked for first (prefs 'soundFirst', chosen in the app's Settings), then
// Hindi, then English; for anime, Japanese before them all.
List<String> soundOrder({bool anime = false}) =>
    {if (anime) 'jpn', soundFirst, 'hin', 'eng'}.toList();

// Set from the player's settings as they load and change (prefs.dart).
String soundFirst = 'hin';

// The sound languages offered to be looked for first, by name, Indian ones also in their own
// script.
const soundFirstChoices = {
  'hin': 'Hindi (हिन्दी)',
  'eng': 'English',
  'tam': 'Tamil (தமிழ்)',
  'tel': 'Telugu (తెలుగు)',
  'mal': 'Malayalam (മലയാളം)',
  'kan': 'Kannada (ಕನ್ನಡ)',
  'ben': 'Bengali (বাংলা)',
  'mar': 'Marathi (मराठी)',
  'guj': 'Gujarati (ગુજરાતી)',
  'pan': 'Punjabi (ਪੰਜਾਬੀ)',
  'urd': 'Urdu (اردو)',
};

// An Indian language in its own script, shown beside its English name where a sound track is
// named ("Tamil (தமிழ்), 5.1").
const nativeNames = {
  'hin': 'हिन्दी',
  'tam': 'தமிழ்',
  'tel': 'తెలుగు',
  'mal': 'മലയാളം',
  'kan': 'ಕನ್ನಡ',
  'ben': 'বাংলা',
  'mar': 'मराठी',
  'guj': 'ગુજરાતી',
  'pan': 'ਪੰਜਾਬੀ',
  'urd': 'اردو',
  'ori': 'ଓଡ଼ିଆ',
};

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
  'ml': 'mal',
  'malayalam': 'mal',
  'kn': 'kan',
  'kannada': 'kan',
  'bn': 'ben',
  'bengali': 'ben',
  'bangla': 'ben',
  'mr': 'mar',
  'marathi': 'mar',
  'gu': 'guj',
  'gujarati': 'guj',
  'pa': 'pan',
  'punjabi': 'pan',
  'ur': 'urd',
  'urdu': 'urd',
  'or': 'ori',
  'ory': 'ori',
  'odia': 'ori',
  'oriya': 'ori',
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
