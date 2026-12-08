// The year in review, from a card on Home and a row on Settings' Account page in December and
// January (yearReviewDue): the year's watching from the progress kept with the account, so both
// devices count (year_review.dart).
// In January it's the year just ended.
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../browse/browse_page.dart';
import '../browse/coming_page.dart' show dayLabel;
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show genreLabel;
import '../data/year_review.dart';
import '../design/tokens.dart';

// Whether Home offers the year in review: through December and January.
bool yearReviewDue(DateTime now) => now.month == 12 || now.month == 1;

// The year the review is of: this one, or in January the one just ended.
int yearReviewed(DateTime now) => now.month == 1 ? now.year - 1 : now.year;

class YearPage extends StatelessWidget {
  const YearPage({super.key});

  // The whole catalogue's rows have each title's genres; a title's own record until they're
  // read.
  static data.Title? _titleOf(String slug) {
    final row = app.library.bySlug[slug];
    if (row != null) return row;
    try {
      return app.catalogue.title(slug);
    } on Object {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.store, app.library]),
    builder: (context, _) {
      final now = DateTime.now();
      final year = yearReviewed(now);
      final ended = year != now.year;
      final r = yearInReview(app.store, year, _titleOf);
      final hours = r.hours >= 10 ? '${r.hours.round()}' : r.hours.toStringAsFixed(1);
      final binge = r.binge;
      final stats = [
        ('Hours watched', hours),
        ('Films', '${r.films}'),
        ('Series', '${r.series}'),
        ('Episodes', '${r.episodes}'),
      ];
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageHeading(
              title: 'Your $year',
              intro: Intro(
                r.empty
                    ? ended
                          ? 'Nothing was watched in $year.'
                          : 'Nothing watched yet this year. What you watch on any of your '
                                'devices counts here.'
                    : ended
                    ? 'What you watched in $year, on all your devices.'
                    : 'What you watched this year, on all your devices.',
              ),
            ),
            if (!r.empty)
              PageColumn(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: Space.s4,
                      runSpacing: Space.s4,
                      children: [for (final (label, value) in stats) _Stat(label, value)],
                    ),
                    if (r.genres.isNotEmpty) ...[
                      const SizedBox(height: Space.s10),
                      const _Heading('Top genres'),
                      const SizedBox(height: Space.s3),
                      for (final (i, g) in r.genres.indexed)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: Space.s1),
                          child: Text('${i + 1}. ${genreLabel(g)}', style: textStyle()),
                        ),
                    ],
                    if (binge != null) ...[
                      const SizedBox(height: Space.s10),
                      const _Heading('Longest binge'),
                      const SizedBox(height: Space.s3),
                      Text(
                        '${binge.episodes} episodes of '
                        '${_titleOf(binge.slug)?.title ?? binge.slug} on ${dayLabel(binge.day)}.',
                        style: textStyle(),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(text, style: textStyle(size: 22, weight: 600, height: 1.2)),
  );
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value);

  final String label, value;

  @override
  Widget build(BuildContext context) => Container(
    width: 160,
    padding: const EdgeInsets.all(Space.s4),
    decoration: BoxDecoration(
      color: Tone.surface1,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: Tone.rule),
    ),
    child: MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: textStyle(size: TypeSize.fs28, weight: 700, height: 1.1)),
          const SizedBox(height: Space.s1),
          Text(
            label,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver),
          ),
        ],
      ),
    ),
  );
}
