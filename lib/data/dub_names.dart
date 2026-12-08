// The names South Indian films go by in their Hindi dubs ("Arya Ek Deewana" for Arya 2), from
// the catalogue's "search:dub" page ({slug: [names]}, Latin and Devanagari). A search finds a
// film by them, saying "Hindi: Arya Ek Deewana" under it, and its page lists them as Also known
// as. Devanagari typed works, and a Hindi name typed in Latin letters finds its Devanagari form,
// as both are brought to the same rough spelling (skeleton). A catalogue without the page has no
// dub names, and nothing changes.
import 'dart:convert';

import 'catalogue.dart';
import 'library.dart' show fold;
import 'people.dart' show creditedWhy;

class DubNames {
  DubNames._(Catalogue c) {
    try {
      final found = c.db.select("SELECT page FROM pages WHERE key = 'search:dub'");
      if (found.isEmpty) return;
      final page = jsonDecode(found.first['page'] as String);
      if (page is! Map) return;
      for (final e in page.entries) {
        final list = e.value;
        if (e.key is! String || list is! List) continue;
        final names = [
          for (final n in list)
            if (n is String && n.trim().isNotEmpty) n.trim(),
        ];
        if (names.isNotEmpty) byTitle[e.key as String] = names;
      }
    } on Object {
      // No page, or one that can't be read: no dub names.
    }
  }

  static final _of = Expando<DubNames>();
  static DubNames of(Catalogue c) => _of[c] ??= DubNames._(c);

  final byTitle = <String, List<String>>{};
  // Each name's skeleton, worked out once, with a space before each word for matching starts.
  late final Map<String, List<(String, String)>> _skeletons = {
    for (final MapEntry(key: slug, value: names) in byTitle.entries)
      slug: [for (final n in names) (n, ' ${skeleton(n)}')],
  };

  // The dub name every word of [words] (skeletons) starts a word of, or null.
  String? match(String slug, List<String> words) {
    for (final (name, skel) in _skeletons[slug] ?? const <(String, String)>[]) {
      if (words.every((w) => skel.contains(' $w'))) return name;
    }
    return null;
  }

  Iterable<String> get slugs => byTitle.keys;
}

// The catalogue in use (main.dart sets it; tests set their own).
Catalogue? Function()? catalogueSource;

// The dub names of the catalogue in use.
DubNames? get dubNames {
  final c = catalogueSource?.call();
  if (c == null || c.closed) return null;
  final d = DubNames.of(c);
  return d.byTitle.isEmpty ? null : d;
}

const _vowels = {
  'अ': 'a', 'आ': 'aa', 'इ': 'i', 'ई': 'ii', 'उ': 'u', 'ऊ': 'uu', 'ऋ': 'ri', 'ए': 'e', //
  'ऐ': 'ai', 'ओ': 'o', 'औ': 'au', 'ऑ': 'o',
};
const _signs = {
  'ा': 'aa', 'ि': 'i', 'ी': 'ii', 'ु': 'u', 'ू': 'uu', 'ृ': 'ri', 'े': 'e', 'ै': 'ai', //
  'ो': 'o', 'ौ': 'au', 'ॉ': 'o',
};
const _consonants = {
  'क': 'k', 'ख': 'kh', 'ग': 'g', 'घ': 'gh', 'ङ': 'n', 'च': 'ch', 'छ': 'chh', 'ज': 'j', //
  'झ': 'jh', 'ञ': 'n', 'ट': 't', 'ठ': 'th', 'ड': 'd', 'ढ': 'dh', 'ण': 'n', 'त': 't', //
  'थ': 'th', 'द': 'd', 'ध': 'dh', 'न': 'n', 'प': 'p', 'फ': 'ph', 'ब': 'b', 'भ': 'bh', //
  'म': 'm', 'य': 'y', 'र': 'r', 'ल': 'l', 'व': 'v', 'श': 'sh', 'ष': 'sh', 'स': 's', //
  'ह': 'h', 'क़': 'q', 'ख़': 'kh', 'ग़': 'g', 'ज़': 'z', 'ड़': 'r', 'ढ़': 'rh', 'फ़': 'f',
};
const _virama = '्', _nukta = '़';
const _nasal = {'ं': 'n', 'ँ': 'n', 'ः': 'h'};

// Devanagari in Latin letters, as Hindi is usually written in them: a consonant carries an "a"
// unless a vowel sign or a virama follows, and not at a word's end ("एक" is "ek").
String transliterate(String text) {
  final out = StringBuffer();
  final chars = text.runes.map(String.fromCharCode).toList();
  var pendingA = false;
  for (var i = 0; i < chars.length; i++) {
    var c = chars[i];
    // A consonant with a nukta written as two characters.
    if (i + 1 < chars.length && chars[i + 1] == _nukta && _consonants.containsKey('$c$_nukta')) {
      c = '$c$_nukta';
      i++;
    }
    final next = i + 1 < chars.length ? chars[i + 1] : '';
    if (_consonants[c] case final latin?) {
      if (pendingA) out.write('a');
      out.write(latin);
      pendingA = true;
      // The inherent vowel goes at a word's end.
      final ends = next.isEmpty || !(_isDevanagari(next));
      if (ends) pendingA = false;
      continue;
    }
    if (_signs[c] case final latin?) {
      pendingA = false;
      out.write(latin);
      continue;
    }
    if (c == _virama || c == _nukta) {
      pendingA = false;
      continue;
    }
    if (_nasal[c] case final latin?) {
      if (pendingA) out.write('a');
      pendingA = false;
      out.write(latin);
      continue;
    }
    if (pendingA) out.write('a');
    pendingA = false;
    out.write(_vowels[c] ?? c);
  }
  if (pendingA) out.write('a');
  return out.toString();
}

bool _isDevanagari(String c) {
  final r = c.runes.first;
  return r >= 0x0900 && r <= 0x097F;
}

// A rough spelling both a Hindi name's Latin and Devanagari forms come to: lower case, no
// accents or marks, long vowels short ("ee" is "i"), aspirates and doubled letters single, and
// a few letters Hindi writes either way (w and v, z and j, ph and f, sh and s, q and k).
String skeleton(String text) {
  var s = fold(transliterate(text));
  s = s.replaceAll(RegExp(r'[^a-z0-9\s]'), '');
  for (final (from, to) in const [
    ('chh', 'ch'),
    ('ph', 'f'),
    ('sh', 's'),
    ('w', 'v'),
    ('z', 'j'),
    ('q', 'k'),
    ('ee', 'i'),
    ('ii', 'i'),
    ('oo', 'u'),
    ('uu', 'u'),
    ('aa', 'a'),
  ]) {
    s = s.replaceAll(from, to);
  }
  s = s
      .replaceAllMapped(RegExp(r'([kgcjtdpb])h'), (m) => m[1]!)
      .replaceAllMapped(RegExp(r'([a-z])\1+'), (m) => m[1]!)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return s;
}

// The titles of [pool] a search finds by a Hindi dub name and not otherwise, and why each
// result came up when it was through one ("Hindi: Arya Ek Deewana"), added to the reasons
// search shows under results (people.dart's creditedWhy). [found] are those found already.
List<Title> dubbedTitles(String query, List<Title> pool, List<Title> found) {
  final d = dubNames;
  final words = [
    for (final w in skeleton(query).split(' '))
      if (w.isNotEmpty) w,
  ];
  if (d == null || words.isEmpty || words.join().length < 3) return const [];
  final plain = fold(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  // Found by its own title, its credits or its year: no reason to give.
  bool byTitle(Title m) =>
      plain.every((w) => m.fold.contains(w) || m.credits.contains(w) || '${m.year}' == w);
  final why = <String, String>{};
  for (final m in found) {
    if (!d.byTitle.containsKey(m.slug) || byTitle(m)) continue;
    if (d.match(m.slug, words) case final name?) why[m.slug] = 'Hindi: $name';
  }
  final already = {for (final m in found) m.slug};
  final hits = <String, String>{};
  for (final slug in d.slugs) {
    if (already.contains(slug)) continue;
    final name = d.match(slug, words);
    if (name != null) hits[slug] = name;
  }
  final out = <Title>[];
  if (hits.isNotEmpty) {
    for (final m in pool) {
      if (hits[m.slug] case final name?) {
        out.add(m);
        why[m.slug] = 'Hindi: $name';
      }
    }
  }
  if (why.isNotEmpty) creditedWhy = {...creditedWhy, ...why};
  return out;
}
