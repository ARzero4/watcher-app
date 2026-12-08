// A title page's More info: what a title's details carry beyond the page's facts, where the
// catalogue has it (original title and language, spoken languages, companies, release
// date and age certificate, India's first, budget and box office, keywords) and the crew and
// full cast from the people table (composer, cinematographer, editor, producers, the top 20
// billed with their parts). Closed until asked for; anything missing is left out, and a title
// with none of it shows nothing, as in catalogues from before.
import 'package:material_ui/material_ui.dart';

import '../browse/person_page.dart' show PersonButton, PersonLink;
import '../data/catalogue.dart' as data;
import '../data/dub_names.dart' show dubNames;
import '../data/names.dart' show languageNames;
import '../data/people.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';

// The details' fields, by the names the build may give them (Watcher's build-data.mjs).
Object? _field(Map<String, dynamic> d, List<String> keys) {
  for (final k in keys) {
    final v = d[k];
    if (v != null && v != '' && !(v is List && v.isEmpty) && !(v is Map && v.isEmpty)) return v;
  }
  return null;
}

// Names from a list of names or of {name: ...}.
List<String> _names(Object? v) => [
  for (final x in v is List ? v : const [])
    if (x is String && x.trim().isNotEmpty)
      x.trim()
    else if (x is Map && x['name'] is String)
      x['name'] as String,
];

// A value by country ({IN: ..., US: ...} or [{country, ...}]), India's first, then the US's,
// then the first given.
(String, String)? _byCountry(Object? v, String key) {
  final found = <String, String>{};
  if (v is Map) {
    for (final e in v.entries) {
      final x = e.value is Map ? (e.value as Map)[key] : e.value;
      if (e.key is String && x is String && x.isNotEmpty) found[e.key as String] = x;
    }
  } else if (v is List) {
    for (final e in v) {
      if (e is Map && e['country'] is String && e[key] is String && (e[key] as String).isNotEmpty) {
        found[e['country'] as String] = e[key] as String;
      }
    }
  }
  if (found.isEmpty) return null;
  for (final c in ['IN', 'US']) {
    if (found[c] case final x?) return (c, x);
  }
  return (found.keys.first, found.values.first);
}

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _day(String text) {
  final d = DateTime.tryParse(text);
  return d == null ? text : '${d.day} ${_months[d.month - 1]} ${d.year}';
}

// "$160 million", "$1.2 billion".
String money(num n) {
  String short(num x) => x == x.roundToDouble() ? '${x.round()}' : x.toStringAsFixed(1);
  if (n >= 1e9) return '\$${short(n / 1e9)} billion';
  if (n >= 1e6) return '\$${short(n / 1e6)} million';
  return '\$${n.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',')}';
}

const _countries = {'IN': 'India', 'US': 'the US', 'GB': 'the UK'};

// The plain lines, as (label, text); empty when the details have none of them.
List<(String, String)> moreFacts(data.Title m) {
  final d = m.record;
  if (d == null) return const [];
  final lines = <(String, String)>[];
  final original = _field(d, ['original', 'original_title', 'originalTitle']);
  if (original is String && original != m.title) lines.add(('Original title', original));
  final language = m.language;
  if (language != null && languageNames[language] != null) {
    lines.add(('Original language', languageNames[language]!));
  }
  final spoken = [
    for (final s in _names(_field(d, ['spoken', 'spokenLanguages', 'spoken_languages'])))
      languageNames[s] ?? s,
  ];
  if (spoken.isNotEmpty) lines.add(('Spoken languages', spoken.join(', ')));
  final companies = _names(_field(d, ['companies', 'production_companies', 'productionCompanies']));
  if (companies.isNotEmpty) lines.add(('Made by', companies.take(6).join(', ')));
  final released =
      _byCountry(_field(d, ['releases', 'release_dates', 'releaseDates']), 'date') ??
      switch (_field(d, ['released', 'release_date'])) {
        final String day when day.length >= 10 => ('', day),
        _ => null,
      };
  if (released != null) {
    final where = _countries[released.$1] ?? released.$1;
    lines.add(('Released', '${_day(released.$2)}${where.isEmpty ? '' : ' in $where'}'));
  }
  final rated = _byCountry(
    _field(d, ['certificates', 'certifications', 'certification', 'certificate']),
    'certificate',
  );
  final ratedPlain = _field(d, ['certification', 'certificate']);
  if (rated != null) {
    final where = _countries[rated.$1] ?? rated.$1;
    lines.add(('Certificate', '${rated.$2} in $where'));
  } else if (ratedPlain is String) {
    lines.add(('Certificate', ratedPlain));
  }
  final budget = _field(d, ['budget']);
  if (budget is num && budget > 0) lines.add(('Budget', money(budget)));
  final takings = _field(d, ['revenue', 'boxOffice', 'box_office']);
  if (takings is num && takings > 0) lines.add(('Box office', money(takings)));
  return lines;
}

List<String> keywordsOf(data.Title m) =>
    m.record == null ? const [] : _names(_field(m.record!, ['keywords'])).take(20).toList();

const _crew = {
  'composer': 'Music',
  'cinematographer': 'Cinematography',
  'editor': 'Editing',
  'producer': 'Producers',
};

class MoreInfo extends StatefulWidget {
  const MoreInfo({super.key, required this.movie, this.top = 0});

  final data.Title movie;
  // The space above it, left out with it.
  final double top;

  @override
  State<MoreInfo> createState() => _MoreInfoState();
}

class _MoreInfoState extends State<MoreInfo> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.movie;
    final facts = moreFacts(m);
    final keywords = keywordsOf(m);
    List<Credit> credits;
    try {
      credits = people?.creditsOf(m.slug) ?? const [];
    } on Object {
      credits = const [];
    }
    final crew = {
      for (final role in _crew.keys)
        if (credits.where((c) => c.role == role).toList() case final mine when mine.isNotEmpty)
          role: mine.take(role == 'producer' ? 6 : 3).toList(),
    };
    final cast = credits.where((c) => c.role == 'cast').take(20).toList();
    if (facts.isEmpty && keywords.isEmpty && crew.isEmpty && cast.length <= 10) {
      return const SizedBox.shrink();
    }
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    final quiet = textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4);
    Widget line(String label, Widget value) => Padding(
      padding: const EdgeInsets.only(bottom: Space.s3),
      child: Flex(
        direction: phone ? Axis.vertical : Axis.horizontal,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: phone ? null : 160,
            child: Text(label, style: quiet),
          ),
          Flexible(fit: FlexFit.loose, child: value),
        ],
      ),
    );
    Widget linksOf(List<Credit> list) => Wrap(
      spacing: Space.s1,
      runSpacing: Space.s1,
      children: [
        for (final (i, c) in list.indexed)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PersonLink(name: c.name, fold: c.fold, part: c.part),
              if (i < list.length - 1) Text(', ', style: textStyle(size: TypeSize.fs15)),
            ],
          ),
      ],
    );

    return Padding(
      padding: EdgeInsets.only(top: widget.top),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tap(
            onTap: () => setState(() => open = !open),
            label: open ? 'Less info' : 'More info',
            builder: (_, hover) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'More info',
                  style: textStyle(size: TypeSize.fs17, weight: 600).copyWith(
                    decoration: hover ? TextDecoration.underline : TextDecoration.none,
                    decorationColor: Tone.print,
                  ),
                ),
                Icon(open ? Icons.expand_less : Icons.expand_more, color: Tone.print),
              ],
            ),
          ),
          if (open) ...[
            const SizedBox(height: Space.s4),
            for (final (label, text) in facts)
              line(label, Text(text, style: textStyle(size: TypeSize.fs15, height: 1.4))),
            for (final MapEntry(key: role, value: list) in crew.entries)
              line(_crew[role]!, linksOf(list)),
            if (cast.length > 10) line('Full cast', linksOf(cast)),
            if (keywords.isNotEmpty)
              line(
                'Keywords',
                Wrap(
                  spacing: Space.s2,
                  runSpacing: Space.s2,
                  children: [
                    for (final k in keywords)
                      PersonButton(
                        label: k,
                        onTap: () =>
                            RouterScope.of(context)
                                ?.go(Uri(path: '/all', queryParameters: {'q': k}).toString()),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// "Also known as", under a film's title: the names of its Hindi dub (dub_names.dart), Latin and
// Devanagari. Nothing for a title without one.
class AlsoKnownAs extends StatelessWidget {
  const AlsoKnownAs({super.key, required this.slug});

  final String slug;

  @override
  Widget build(BuildContext context) {
    final List<String> names;
    try {
      names = dubNames?.byTitle[slug] ?? const [];
    } on Object {
      return const SizedBox.shrink();
    }
    if (names.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: Space.s2),
      child: Text(
        'Also known as ${names.take(4).join(' · ')} (Hindi)',
        style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
      ),
    );
  }
}
