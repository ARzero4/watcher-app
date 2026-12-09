// The year in review, from a card on Home and a row on Settings' Account page in December and
// January (yearReviewDue): the year's watching from the progress kept with the account, so both
// devices count (year_review.dart). In January it's the year just ended.
//
// A hero from the most-watched title's picture, "Your 2026" and four big numbers across its foot,
// on Home's shade so they read over any picture. Under it, from 1280 across, two columns: the
// most watched and the twelve months on the left (60%), the genres and the longest binge on the
// right (40%); one column on narrower windows and phones.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../browse/browse_page.dart';
import '../browse/coming_page.dart' show dayLabel;
import '../browse/results_view.dart' show PosterOrCard, WordFit;
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show genreLabel;
import '../data/year_review.dart';
import '../design/empty_state.dart';
import '../design/picture.dart';
import '../design/stars.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/home_page.dart' show heroFactsColor, heroShadeStrong, heroShadeUnderText;
import 'router.dart';

// Whether Home offers the year in review: through December and January.
bool yearReviewDue(DateTime now) => now.month == 12 || now.month == 1;

// The year the review is of: this one, or in January the one just ended.
int yearReviewed(DateTime now) => now.month == 1 ? now.year - 1 : now.year;

// Hours as people say them: "45 min", "2.5 h", "31 h".
String hoursLabel(double hours) {
  if (hours < 1) return '${max(1, (hours * 60).round())} min';
  if (hours < 10) return '${(hours * 10).round() / 10} h'.replaceFirst('.0 h', ' h');
  return '${hours.round()} h';
}

// Where the review's two columns start.
const yearTwoColumns = 1280.0;

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

class YearPage extends StatelessWidget {
  const YearPage({super.key, this.top = 0});

  // How far above the page the window starts: the header, which the hero's picture runs behind,
  // as Home's does.
  final double top;

  // The whole catalogue's rows have each title's genres; a title's own record until they're
  // read. The own record has the backdrop, for the hero and the binge.
  static data.Title? _titleOf(String slug) {
    final row = app.library.bySlug[slug];
    if (row != null && row.backdrop != null) return row;
    try {
      return app.catalogue.title(slug) ?? row;
    } on Object {
      return row;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.store, app.library]),
    builder: (context, _) {
      final now = DateTime.now();
      final year = yearReviewed(now);
      return YearReviewView(
        review: yearInReview(app.store, year, _titleOf),
        ended: year != now.year,
        titleOf: _titleOf,
        top: top,
      );
    },
  );
}

// The page itself, from a review and a way to look titles up (a test's own).
class YearReviewView extends StatelessWidget {
  const YearReviewView({
    super.key,
    required this.review,
    required this.ended,
    required this.titleOf,
    this.top = 0,
  });

  final YearReview review;
  // The header's height, which the hero's picture runs up behind.
  final double top;
  // The year is over (January): said as the past.
  final bool ended;
  final data.Title? Function(String slug) titleOf;

  @override
  Widget build(BuildContext context) {
    final r = review;
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final intro = r.empty
        ? ended
              ? 'Nothing was watched in ${r.year}.'
              : 'Nothing watched yet this year. What you watch on any of your devices counts here.'
        : ended
        ? 'What you watched in ${r.year}, on all your devices.'
        : 'What you watched this year, on all your devices.';
    if (r.empty) {
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageHeading(title: 'Your ${r.year}', phoneTitle: true),
            EmptyState(icon: Icons.insights_outlined, text: intro, seed: r.year),
          ],
        ),
      );
    }
    final titles = [
      for (final t in r.top)
        if (titleOf(t.slug) case final m?) (m, t.hours),
    ];
    final two = size.width >= yearTwoColumns && !phoneLayout(size);
    final left = <Widget>[
      if (titles.isNotEmpty) ...[
        const _Heading('Most watched'),
        const SizedBox(height: Space.s4),
        _MostWatched(titles: titles),
        const SizedBox(height: Space.s12),
      ],
      const _Heading('Month by month'),
      const SizedBox(height: Space.s4),
      MonthBars(hours: r.months),
    ];
    final binge = r.binge;
    final right = <Widget>[
      if (r.genreShares.isNotEmpty) ...[
        const _Heading('Genres'),
        const SizedBox(height: Space.s4),
        GenreBars(shares: r.genreShares),
        if (binge != null) const SizedBox(height: Space.s10),
      ],
      if (binge != null) ...[
        const _Heading('Longest binge'),
        const SizedBox(height: Space.s4),
        _Binge(binge: binge, movie: titleOf(binge.slug)),
      ],
    ];
    Widget column(List<Widget> parts) =>
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: parts);
    final pictured = [
      for (final (m, _) in titles)
        if (m.backdrop != null) m,
      for (final (m, _) in titles)
        if (m.poster != null) m,
    ].firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        YearHero(
          year: r.year,
          intro: intro,
          stats: [
            if (r.hours < 1)
              (hoursLabel(r.hours), 'Watched')
            else
              (hoursLabel(r.hours).replaceFirst(' h', ''), 'Hours watched'),
            ('${r.films}', r.films == 1 ? 'Film' : 'Films'),
            ('${r.series}', 'Series'),
            ('${r.episodes}', r.episodes == 1 ? 'Episode' : 'Episodes'),
          ],
          picture: pictured,
          top: top,
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(g, Space.s10, g, Space.s16),
          child: two
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 6, child: column(left)),
                    const SizedBox(width: Space.s16),
                    Expanded(flex: 4, child: column(right)),
                  ],
                )
              : column([
                  ...left,
                  if (right.isNotEmpty) const SizedBox(height: Space.s12),
                  ...right,
                ]),
        ),
        // Stars in the empty black below the page's content, on a computer or a TV.
        if (starsWanted(size)) SizedBox(height: 160, child: StarField(seed: r.year)),
      ],
    );
  }
}

// The top of the review: the most-watched title's backdrop across the window (its poster,
// blurred, when it has none), "Your 2026" and the year's four numbers over its foot. The words
// sit on a shade at least as dark as Home's under its words ([heroShadeUnderText]), so they read
// over any picture.
class YearHero extends StatelessWidget {
  const YearHero({
    super.key,
    required this.year,
    required this.intro,
    required this.stats,
    this.picture,
    this.top = 0,
  });

  final int year;
  // How far above the hero the window starts: the picture reaches up behind the header.
  final double top;
  final String intro;
  final List<(String, String)> stats;
  // The title whose picture it shows, if any has one.
  final data.Title? picture;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final phone = phoneLayout(size);
    final pixels = (size.width * MediaQuery.devicePixelRatioOf(context)).round();
    final m = picture;
    final Widget? art = m?.backdrop != null
        ? Picture(
            url: data.imageUrl(m!.backdrop!, pixels > 780 ? 1280 : 780),
            aspect: 16 / 9,
            decodeWidth: pixels,
            fill: true,
            alignment: const Alignment(0, -0.3),
          )
        : m?.poster != null
        ? ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24, tileMode: TileMode.decal),
            child: Picture(
              url: data.posterUrl(m!.poster!, 342),
              aspect: 2 / 3,
              decodeWidth: 342,
              fill: true,
            ),
          )
        : null;
    // How much of the picture shows above the words' shade.
    final open = phone ? size.width * 0.32 : (size.width * 0.18).clamp(160.0, 340.0);
    const fade = 140.0;
    final title = phone ? 40.0 : (size.width * 0.045).clamp(48.0, 80.0);
    final number = phone ? 36.0 : (size.width * 0.04).clamp(40.0, 72.0);
    // Two numbers across on a phone, four on anything bigger.
    final across = phone ? 2 : 4;
    final words = Padding(
      padding: EdgeInsets.fromLTRB(g, 0, g, Space.s10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Your $year',
              style: textStyle(
                size: title,
                weight: 700,
                height: 1.05,
              ).copyWith(letterSpacing: title * -0.015),
            ),
          ),
          const SizedBox(height: Space.s3),
          Text(intro, style: textStyle(color: heroFactsColor, height: 1.4)),
          const SizedBox(height: Space.s8),
          LayoutBuilder(
            builder: (_, box) {
              const gap = Space.s5;
              final w = (box.maxWidth - (across - 1) * gap) / across;
              return Wrap(
                spacing: gap,
                runSpacing: Space.s6,
                children: [
                  for (final (value, label) in stats)
                    SizedBox(
                      width: w,
                      child: MergeSemantics(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                value,
                                maxLines: 1,
                                style: textStyle(
                                  size: number,
                                  weight: 700,
                                  height: 1,
                                ).copyWith(letterSpacing: number * -0.02),
                              ),
                            ),
                            const SizedBox(height: Space.s2),
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textStyle(
                                size: TypeSize.fs15,
                                color: heroFactsColor,
                                height: 1.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (art != null)
          Positioned(
            top: -top,
            left: 0,
            right: 0,
            bottom: 0,
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  art,
                  // The header's words over its top, as on Home.
                  if (top > 0)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: const [Color.fromRGBO(0, 0, 0, 0.6), Color(0x00000000)],
                          stops: [0, (top * 2 / (top + open)).clamp(0.0, 1.0)],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: art == null ? Space.s8 : open),
            if (art != null)
              const SizedBox(
                height: fade,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00000000), Color.fromRGBO(0, 0, 0, heroShadeUnderText)],
                    ),
                  ),
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: art == null
                    ? null
                    : const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color.fromRGBO(0, 0, 0, heroShadeUnderText),
                          Color.fromRGBO(0, 0, 0, heroShadeStrong),
                          Tone.screen,
                        ],
                        stops: [0, 0.6, 1],
                      ),
              ),
              child: words,
            ),
          ],
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(text, style: headingStyle(MediaQuery.sizeOf(context).width)),
  );
}

// The titles watched longest, as posters with their hours under them, as many as fit across.
class _MostWatched extends StatelessWidget {
  const _MostWatched({required this.titles});

  final List<(data.Title, double)> titles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = Space.s4;
      final count = ((box.maxWidth + gap) / 150).floor().clamp(3, 6);
      final w = (box.maxWidth - (count - 1) * gap) / count;
      final router = RouterScope.of(context);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, (m, hours)) in titles.take(count).indexed) ...[
            if (i > 0) const SizedBox(width: gap),
            SizedBox(
              width: w,
              child: Tap(
                label: '${m.title}, ${hoursLabel(hours)}',
                onTap: router == null ? null : () => router.go(data.hrefOf(m)),
                ring: 0,
                builder: (_, hover) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: PosterOrCard(movie: m, width: w, hover: hover),
                    ),
                    const SizedBox(height: Space.s2),
                    WordFit(
                      m.title,
                      lines: 2,
                      style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.3).copyWith(
                        decoration: hover ? TextDecoration.underline : TextDecoration.none,
                        decorationColor: Tone.print,
                      ),
                    ),
                    Text(
                      hoursLabel(hours),
                      style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.5),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    },
  );
}

// Twelve bars, January to December, by hours watched: thin, rounded at the top, on one baseline.
// The busiest month says its hours; pointing at any month says its own instead.
class MonthBars extends StatefulWidget {
  const MonthBars({super.key, required this.hours, this.height = 160});

  final List<double> hours;
  final double height;

  @override
  State<MonthBars> createState() => _MonthBarsState();
}

class _MonthBarsState extends State<MonthBars> {
  int? pointed;

  @override
  Widget build(BuildContext context) {
    final hours = widget.hours.length == 12 ? widget.hours : List<double>.filled(12, 0);
    final most = hours.fold(0.0, max);
    final busiest = most > 0 ? hours.indexOf(most) : -1;
    final label = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4);
    final initials = MediaQuery.sizeOf(context).width < 480;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: widget.height + 24,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (i, h) in hours.indexed)
                Expanded(
                  child: Semantics(
                    label: '${_months[i]}, ${h <= 0 ? 'nothing' : hoursLabel(h)}',
                    child: MouseRegion(
                      onEnter: (_) => setState(() => pointed = i),
                      onExit: (_) => setState(() => pointed = null),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            ExcludeSemantics(
                              child: Text(
                                i == (pointed ?? busiest) && h > 0 ? hoursLabel(h) : '',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.visible,
                                style: label.copyWith(color: Tone.print),
                              ),
                            ),
                            const SizedBox(height: Space.s1),
                            Container(
                              height: most <= 0
                                  ? 0
                                  : max(h > 0 ? 3.0 : 0.0, h / most * widget.height),
                              constraints: const BoxConstraints(maxWidth: 28),
                              decoration: BoxDecoration(
                                color: i == pointed
                                    ? Tone.print
                                    : Tone.print.withValues(alpha: 0.78),
                                borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Container(height: 1, color: Tone.ruleStrong),
        const SizedBox(height: Space.s2),
        ExcludeSemantics(
          child: Row(
            children: [
              for (final m in _months)
                Expanded(
                  child: Text(
                    initials ? m.substring(0, 1) : m,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    softWrap: false,
                    style: label,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// The genres watched most, each a bar as long as its share of the time, its share at its end.
class GenreBars extends StatelessWidget {
  const GenreBars({super.key, required this.shares});

  final List<({String genre, double share})> shares;

  @override
  Widget build(BuildContext context) {
    final most = shares.fold(0.0, (a, s) => max(a, s.share));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final s in shares)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.s4),
            child: MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          genreLabel(s.genre),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle(height: 1.3),
                        ),
                      ),
                      const SizedBox(width: Space.s3),
                      Text(
                        '${(s.share * 100).round()}%',
                        style: textStyle(color: Tone.silver, height: 1.3),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.s2),
                  Container(
                    height: 6,
                    decoration: BoxDecoration(
                      color: Tone.surface2,
                      borderRadius: BorderRadius.circular(3),
                    ),
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: most <= 0 ? 0 : s.share / most,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Tone.print.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// The longest binge as a card: the series' backdrop with its words over a shade at its foot, or
// its poster beside them when there's no backdrop.
class _Binge extends StatelessWidget {
  const _Binge({required this.binge, required this.movie});

  final ({String slug, int episodes, DateTime day}) binge;
  final data.Title? movie;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final name = m?.title ?? binge.slug;
    final router = RouterScope.of(context);
    final what = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${binge.episodes} episodes of $name',
          style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.25),
        ),
        const SizedBox(height: Space.s1),
        Text(
          'In one day, ${dayLabel(binge.day)}',
          style: textStyle(size: TypeSize.fs15, color: heroFactsColor, height: 1.4),
        ),
      ],
    );
    final backdrop = m?.backdrop;
    return LayoutBuilder(
      builder: (context, box) {
        final pixels = (box.maxWidth * MediaQuery.devicePixelRatioOf(context)).round();
        return Tap(
          label: '${binge.episodes} episodes of $name in one day, ${dayLabel(binge.day)}',
          onTap: m == null || router == null ? null : () => router.go(data.hrefOf(m)),
          builder: (_, hover) => backdrop != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Picture(
                          url: data.imageUrl(backdrop, pixels > 780 ? 1280 : 780),
                          aspect: 16 / 9,
                          decodeWidth: pixels,
                          fill: true,
                        ),
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0x00000000),
                                Color.fromRGBO(0, 0, 0, heroShadeUnderText),
                                Color.fromRGBO(0, 0, 0, heroShadeStrong),
                              ],
                              stops: [0.3, 0.62, 1],
                            ),
                          ),
                        ),
                        Positioned(left: Space.s5, right: Space.s5, bottom: Space.s4, child: what),
                      ],
                    ),
                  ),
                )
              : Row(
                  children: [
                    if (m != null) ...[
                      SizedBox(
                        width: 72,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: PosterOrCard(movie: m, width: 72, hover: hover),
                        ),
                      ),
                      const SizedBox(width: Space.s4),
                    ],
                    Expanded(child: what),
                  ],
                ),
        );
      },
    );
  }
}
