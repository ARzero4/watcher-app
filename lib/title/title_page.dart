// A title page, as src/pages/Title.jsx.
import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../browse/browse_page.dart';
import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show imageUrl, posterUrl;
import '../data/filters.dart' show genreLabel;
import '../data/library.dart' show regionName;
import '../data/names.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/home_page.dart' show Spill;
import '../home/widgets.dart';
import '../downloads/save_best.dart';
import '../player/streams.dart' show watchHref;
import '../player/best_copies.dart' show playLabel;
import '../player/streams_ahead.dart';
import '../shell/header.dart' show phoneBarSpace;
import '../shell/router.dart';
import 'ask_ahead.dart';
import 'episodes.dart';

String formatClock(num seconds) {
  final s = seconds.floor();
  final h = s ~/ 3600;
  final mm = '${(s % 3600) ~/ 60}'.padLeft(h > 0 ? 2 : 1, '0');
  final ss = '${s % 60}'.padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

class NotFoundPage extends StatelessWidget {
  const NotFoundPage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => PageHeading(
    title: 'Page not found',
    phoneTitle: true,
    intro: Intro(
      'This address doesn’t match a title or page.',
      action: 'See everything',
      onAction: () => router.go('/all'),
    ),
  );
}

class TitlePage extends StatefulWidget {
  const TitlePage({super.key, required this.slug, required this.router, required this.top});

  final String slug;
  final AppRouter router;
  // Where the page starts below the window's top: 0 on a phone, where the picture runs up under
  // the bar.
  final double top;

  @override
  State<TitlePage> createState() => _TitlePageState();
}

class _TitlePageState extends State<TitlePage> {
  late final data.Title? movie = app.catalogue.title(widget.slug);
  late final List<data.Season> seasons = movie?.series == true
      ? app.catalogue.seasons(widget.slug)
      : const [];

  // A page open a fifth of a second asks for the streams Play would start, so Play needn't wait
  // for them (streams_ahead.dart); a page passed through on the way elsewhere doesn't.
  Timer? askAhead;

  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
    askAhead = Timer(pageAsksAfter, () {
      final m = movie;
      if (!mounted || m == null || app.offline.value) return;
      StreamsAhead.ask(app.api, m, Uri.parse(watchAddress).queryParameters['ep']);
    });
  }

  @override
  void dispose() {
    askAhead?.cancel();
    app.store.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // Where this was left: a film's own place, or a series' latest episode left part way (saved
  // as `slug/season:episode`, with 'ep' saying which).
  Map<String, dynamic>? get resume {
    for (final p in app.store.continueWatching) {
      if (p['slug'] == widget.slug) return p;
    }
    return null;
  }

  // A series plays where it was left, or its first numbered episode.
  String get watchAddress {
    final slug = widget.slug;
    final left = resume;
    if (left != null && left['ep'] != null) return '/watch/$slug?ep=${left['ep']}';
    for (final s in seasons) {
      if (s.number == 0) continue;
      for (final e in s.episodes) {
        if (e.number != null) return '/watch/$slug?ep=${s.number}:${e.number}';
      }
    }
    return '/watch/$slug';
  }

  List<(String, String)> facts(data.Title m, String? years) {
    final tv = m.series;
    final language = m.language == null ? '' : languageNames[m.language] ?? '';
    return [
      ('Director', m.director.join(', ')),
      ('Starring', m.cast.join(', ')),
      ('Genre', m.genres.map(genreLabel).join(', ')),
      ('Network', m.networks.join(', ')),
      ('Country', m.countries.map(regionName).join(', ')),
      ('Language', language == 'English' ? '' : language),
      (tv ? 'Years' : 'Year', years ?? ''),
      ('Seasons', m.seasons == null || m.seasons == 0 ? '' : '${m.seasons}'),
      ('Episodes', m.episodes == null || m.episodes == 0 ? '' : '${m.episodes}'),
      ('Running time', m.runtime == null ? '' : '${m.runtime} minutes'),
      ('Fan score', m.fans == null ? '' : '${m.fans}'),
      // The score is the catalogue row's (the list is read soon after Watcher starts).
      ('Rating', ratingLine(app.library.bySlug[m.slug])),
    ].where((f) => f.$2.isNotEmpty).toList();
  }

  // "7.8 out of 10, from 12,345 votes on TMDB"; an anime's own score has no count, and has its
  // Fan score line already.
  static String ratingLine(data.Title? row) {
    if (row == null || !row.rated || row.votes == -1) return '';
    final votes = '${row.votes}'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
    return '${row.scoreLabel} out of 10, from $votes votes on TMDB';
  }

  // The season of the episode being watched, for the list to open on.
  int? get watchingSeason {
    final ep = (resume?['ep'] as String?)?.split(':');
    return ep == null || ep.length != 2 ? null : int.tryParse(ep[0]);
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    if (m == null) {
      return Padding(
        padding: EdgeInsets.only(top: phone ? phoneBarSpace(context) : 0),
        child: NotFoundPage(router: widget.router),
      );
    }
    final g = gutter(size.width);
    final progress = resume;
    final inList = app.store.list.contains(widget.slug);
    final until = m.ended != '${m.year}' ? m.ended : null;
    final years = m.series
        ? [if (m.year != null) '${m.year}', ?until].join('–')
        : m.year == null
        ? null
        : '${m.year}';
    final top = _Top(
      movie: m,
      years: years,
      progress: progress,
      inList: inList,
      watch: watchAddress,
      router: widget.router,
      phone: phone,
      gutter: g,
      seasons: seasons,
    );
    final list = facts(m, years);
    final body = _Body(overview: m.overview, facts: list, phone: phone);
    final gap = phone ? Space.s8 : Space.s16;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: -widget.top,
          left: 0,
          right: 0,
          child: Spill(movie: m, height: (size.height * 1.1).clamp(0.0, 1100.0)),
        ),
        Padding(
          // A phone's picture starts at the very top, and the tabs follow close under the end.
          padding: phone
              ? EdgeInsets.fromLTRB(g, 0, g, Space.s8)
              : EdgeInsets.fromLTRB(g, Space.s6, g, Space.s24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              top,
              SizedBox(height: gap),
              body,
              if (m.series && seasons.isNotEmpty) ...[
                SizedBox(height: gap),
                Episodes(
                  key: ValueKey(widget.slug),
                  remember: widget.slug,
                  saveSlug: m.slug,
                  onOpenDownloads: () => widget.router.go('/downloads'),
                  watching: watchingSeason,
                  seasons: seasons,
                  onPlay: (season, number) =>
                      widget.router.go(watchHref(m.slug, '$season:$number')),
                  onSave: (season, number) => saveChosen(context, m, '$season:$number'),
                  onSaveSeason: (season) => saveEpisodes(
                    context,
                    m,
                    episodesOf(seasons.where((s) => s.number == season)),
                    'Season $season',
                  ),
                ),
              ],
              if (m.stills.isNotEmpty) ...[
                SizedBox(height: gap),
                _Stills(stills: m.stills, phone: phone),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// Every episode a series can save, as "season:episode", in order. Episodes with no season or
// number can't be looked up by add-ons, so they're left out.
List<String> episodesOf(Iterable<data.Season> seasons) => [
  for (final s in seasons)
    if (s.number != 0)
      for (final e in s.episodes)
        if (e.number != null && e.number != 0) '${s.number}:${e.number}',
];

class _Top extends StatelessWidget {
  const _Top({
    required this.movie,
    required this.years,
    required this.progress,
    required this.inList,
    required this.watch,
    required this.router,
    required this.phone,
    required this.gutter,
    required this.seasons,
  });

  final data.Title movie;
  final String? years;
  final Map<String, dynamic>? progress;
  final bool inList, phone;
  final String watch;
  final AppRouter router;
  final double gutter;
  final List<data.Season> seasons;

  // An episode says which: "Resume S2 E4 at 12:30".
  String resumeLabel(Map<String, dynamic> p) {
    final at = formatClock(p['time'] as num);
    final ep = (p['ep'] as String?)?.split(':');
    if (ep == null || ep.length != 2) return 'Resume at $at';
    return 'Resume S${ep[0]} E${ep[1]} at $at';
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final width = MediaQuery.sizeOf(context).width;
    // A phone's picture runs the screen's width.
    final pixels = (width * (phone ? 1 : 0.58) * MediaQuery.devicePixelRatioOf(context)).round();
    final p = progress;
    final credit = m.series ? ['Series', ?years].join(', ') : m.directedBy;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FilmTitle(m.title),
        const SizedBox(height: Space.s5),
        if (credit.isNotEmpty)
          Text(
            credit,
            style: textStyle(
              size: phone ? TypeSize.fs17 : TypeSize.fs21,
              weight: 500,
              height: 1.35,
            ),
          ),
        if (m.tagline != null && m.tagline!.isNotEmpty)
          Text(m.tagline!, style: textStyle(color: Tone.silver, height: 1.35)),
        const SizedBox(height: Space.s5),
        Wrap(
          spacing: Space.s6,
          runSpacing: Space.s3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // Once the copies found while reading are tested, it says what it will play
            // ("Play, 1080p, Hindi"); until then just Play.
            ValueListenableBuilder<int>(
              valueListenable: StreamsAhead.changes,
              builder: (_, _, _) {
                final what = playLabel(m.slug, Uri.parse(watch).queryParameters['ep']);
                final start = p == null ? 'Play' : resumeLabel(p);
                return PlayButton(
                  label: what == null ? start : '$start, $what',
                  // Straight into the film: the player starts the stream best for this device,
                  // and its Quality page lists the others that answered.
                  onTap: () => router.go(watch),
                );
              },
            ),
            // A series saves a season from its list below, or every season from here, each in one
            // quality chosen once.
            if (!m.series)
              SaveButton(
                onSave: () => saveChosen(context, m, null),
                saves: [m.slug],
                onOpen: () => router.go('/downloads'),
              )
            else if (episodesOf(seasons).isNotEmpty)
              SaveButton(
                label: 'Download series',
                onSave: () => saveEpisodes(context, m, episodesOf(seasons), 'the series'),
                saves: [for (final ep in episodesOf(seasons)) '${m.slug}/$ep'],
                onOpen: () => router.go('/downloads'),
              ),
            LinkButton(
              label: inList ? 'Remove from my list' : 'Add to my list',
              onTap: () => app.store.toggleList(m.slug),
            ),
            if (m.trailer != null)
              LinkButton(
                label: 'Watch trailer',
                onTap: () =>
                    openLink('https://www.youtube.com/watch?v=${Uri.encodeComponent(m.trailer!)}'),
              ),
          ],
        ),
        if (p != null) ...[
          const SizedBox(height: Space.s5),
          Intro(
            'You stopped at ${formatClock(p['time'] as num)} of ${formatClock(p['duration'] as num)}.',
            action: 'Start from the beginning',
            onAction: () {
              app.store.clearProgress(m.slug);
              router.go(watch);
            },
          ),
        ],
      ],
    );
    if (!m.hasArt) {
      return Padding(
        padding: EdgeInsets.only(top: phone ? phoneBarSpace(context) + Space.s4 : Space.s10),
        child: text,
      );
    }
    final Widget frame = m.backdrop != null
        ? Picture(
            url: imageUrl(m.backdrop!, pixels > 780 ? 1280 : 780),
            aspect: 16 / 9,
            decodeWidth: pixels,
            eager: true,
          )
        : ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Picture(url: posterUrl(m.poster!, 780), aspect: 2 / 3, eager: true),
          );
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A wide frame runs to the screen's edges and up under the bar; a poster starts below
          // the bar.
          if (m.backdrop != null)
            SizedBox(
              height: width * 9 / 16,
              child: OverflowBox(minWidth: width, maxWidth: width, child: frame),
            )
          else
            Padding(
              padding: EdgeInsets.only(top: phoneBarSpace(context)),
              child: frame,
            ),
          const SizedBox(height: Space.s4),
          text,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(flex: 7, child: frame),
        const SizedBox(width: Space.s10),
        Expanded(flex: 5, child: text),
      ],
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.overview, required this.facts, required this.phone});

  final String? overview;
  final List<(String, String)> facts;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    // A phone shows the first few lines, and the rest on "More".
    final about = overview == null
        ? const SizedBox.shrink()
        : phone
        ? MoreText(overview!, style: textStyle(size: TypeSize.fs17, height: 1.55))
        : ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 62 * 11.2),
            child: Text(overview!, style: textStyle(size: TypeSize.fs21, height: 1.55)),
          );
    final list = Table(
      columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
      children: [
        for (final (i, (term, value)) in facts.indexed)
          TableRow(
            children: [
              Padding(
                padding: EdgeInsets.only(
                  right: Space.s6,
                  bottom: i == facts.length - 1 ? 0 : Space.s3,
                ),
                child: Text(
                  term,
                  style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: i == facts.length - 1 ? 0 : Space.s3),
                child: Text(value, style: textStyle(size: TypeSize.fs15)),
              ),
            ],
          ),
      ],
    );
    return Container(
      padding: EdgeInsets.only(top: phone ? Space.s6 : Space.s8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Tone.rule)),
      ),
      child: phone
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                about,
                const SizedBox(height: Space.s6),
                list,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: about),
                const SizedBox(width: Space.s10),
                Expanded(flex: 5, child: list),
              ],
            ),
    );
  }
}

class _Stills extends StatelessWidget {
  const _Stills({required this.stills, required this.phone});

  final List<String> stills;
  final bool phone;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final across = phone ? 2 : 4;
      final w = (box.maxWidth - Space.s4 * (across - 1)) / across;
      final pixels = (w * MediaQuery.devicePixelRatioOf(context)).round();
      return Wrap(
        spacing: Space.s4,
        runSpacing: Space.s4,
        children: [
          for (final s in stills)
            SizedBox(
              width: w,
              child: Picture(
                url: imageUrl(s, pixels > 300 ? 780 : 300),
                aspect: 16 / 9,
                decodeWidth: pixels,
              ),
            ),
        ],
      );
    },
  );
}
