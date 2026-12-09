// A title page, as src/pages/Title.jsx.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../browse/browse_page.dart';
import '../browse/coming_page.dart' show comesOut, dayLabel;
import '../browse/person_page.dart' show MoreFrom, creditFacts, hasCredits;
import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show episodeOut, imageUrl, outDayOf;
import '../data/coming.dart' show releaseOf;
import '../data/series_alerts.dart';
import '../data/filters.dart' show genreLabel;
import '../data/library.dart' show regionName;
import '../data/names.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/for_you.dart' show alike;
import '../home/home_page.dart' show Spill, TitleArt, heroFacts, heroFactsColor;
import '../home/shelves.dart' show MovingShelves;
import '../home/widgets.dart';
import '../downloads/save_best.dart';
import '../player/streams.dart' show watchHref;
import '../player/best_copies.dart' show playLabel;
import '../player/streams_ahead.dart';
import '../player/together.dart' show Live;
import '../shell/header.dart' show phoneBarSpace;
import '../shell/requests_page.dart' show MissingSeasons;
import '../shell/router.dart';
import 'ask_ahead.dart';
import 'episodes.dart';
import 'more_info.dart';
import 'title_hero.dart';
import 'title_menu.dart';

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
  // Whether the catalogue lists this title's people, to show as links (person_page.dart).
  late final bool linked = hasCredits(widget.slug);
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
    // The Rating line comes from the whole catalogue, read soon after Watcher starts.
    app.library.addListener(refresh);
    askAhead = Timer(pageAsksAfter, () {
      final m = movie;
      if (!mounted || m == null || app.offline.value || waitingNext != null) return;
      StreamsAhead.ask(app.api, m, Uri.parse(watchAddress).queryParameters['ep']);
    });
  }

  @override
  void dispose() {
    askAhead?.cancel();
    app.store.removeListener(refresh);
    app.library.removeListener(refresh);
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

  // The episode waiting next ("2:5") when it isn't out yet: the one before was the newest, so
  // there's nothing to play until it comes out. Null otherwise.
  String? get waitingNext {
    final left = resume;
    if (left == null || !upNext(left)) return null;
    final ep = left['ep'] as String;
    return episodeIsOut(seasons, ep) ? null : ep;
  }

  // The facts beside the overview: the people first (links to their pages, with the catalogue's
  // people), then the rest.
  List<(String, Widget)> facts(data.Title m, String? years) {
    final tv = m.series;
    final language = m.language == null ? '' : languageNames[m.language] ?? '';
    Widget plain(String text) => Text(text, style: textStyle(size: TypeSize.fs15, height: 1.4));
    return [
      if (linked) ...creditFacts(m),
      for (final (term, value) in [
        ('Directed by', linked ? '' : m.director.join(', ')),
        ('Starring', linked ? '' : m.cast.join(', ')),
        ('Genre', m.genres.map(genreLabel).join(', ')),
        ('Network', m.networks.join(', ')),
        ('Country', m.countries.map(regionName).join(', ')),
        ('Language', language),
        (tv ? 'Years' : 'Year', years ?? ''),
        ('Seasons', m.seasons == null || m.seasons == 0 ? '' : '${m.seasons}'),
        ('Episodes', m.episodes == null || m.episodes == 0 ? '' : '${m.episodes}'),
        ('Running time', m.runtime == null ? '' : '${m.runtime} minutes'),
        ('Certificate', certificateOf(m) ?? ''),
        ('Fan score', m.fans == null ? '' : '${m.fans}'),
        // The score is the catalogue row's (the list is read soon after Watcher starts).
        ('Rating', ratingLine(app.library.bySlug[m.slug])),
      ])
        if (value.isNotEmpty) (term, plain(value)),
    ];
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
    final until = m.ended != '${m.year}' ? m.ended : null;
    final years = m.series
        ? [if (m.year != null) '${m.year}', ?until].join('–')
        : m.year == null
        ? null
        : '${m.year}';
    final waiting = waitingNext;
    final words = _Words(
      movie: m,
      years: years,
      progress: progress,
      watch: watchAddress,
      router: widget.router,
      phone: phone,
      seasons: seasons,
      waiting: waiting,
    );
    final picture = titlePicture(context, m);
    final like = moreLikeThis;
    final body = TitleBody(
      overview: m.overview,
      tagline: m.tagline,
      facts: facts(m, years),
      phone: phone,
    );
    final gap = phone ? Space.s8 : Space.s16;
    final page = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (phone)
          PhoneTitleHero(picture: picture, words: words, barSpace: phoneBarSpace(context))
        else
          TitleHero(picture: picture, words: words, top: widget.top),
        Padding(
          padding: EdgeInsets.fromLTRB(
            g,
            phone ? Space.s6 : Space.s4,
            g,
            like.isEmpty && !phone ? Space.s24 : gap,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              body,
              // Close under the facts on a phone: the episodes keep their own gap below it.
              MoreInfo(movie: m, top: phone ? Space.s4 : Space.s8),
              if (m.series && seasons.isNotEmpty) ...[
                SizedBox(height: gap),
                Episodes(
                  key: ValueKey(widget.slug),
                  remember: widget.slug,
                  saveSlug: m.slug,
                  onOpenDownloads: () => widget.router.go('/downloads'),
                  watching: watchingSeason,
                  upNext: progress != null && upNext(progress) && waiting == null
                      ? progress['ep'] as String
                      : null,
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
              // Seasons this series lacks, to ask for (requests_page.dart).
              if (m.series && MissingSeasons.of(m, seasons).isNotEmpty) ...[
                SizedBox(height: gap),
                MissingSeasons(movie: m, seasons: seasons),
              ],
              if (m.stills.isNotEmpty) ...[
                SizedBox(height: gap),
                _Stills(stills: m.stills, phone: phone),
              ],
            ],
          ),
        ),
        MoreFrom(movie: m, router: widget.router, gap: phone ? Space.s8 : Space.s24),
        // Titles like this one, as For you finds them, watched ones too.
        // A moving shelf, as Home's are.
        if (like.isNotEmpty) ...[
          MovingShelves(
            key: ValueKey('like:${m.slug}'),
            head: const SizedBox.shrink(),
            router: widget.router,
            hide: (slug) => app.store.rating(slug) < 0,
            shelves: [
              data.Shelf(
                title: 'More like this',
                href: null,
                rows: like,
                id: 'more-like:${m.slug}',
              ),
            ],
          ),
          SizedBox(height: phone ? Space.s8 : Space.s24),
        ],
      ],
    );
    // A computer's picture brings its own colour; a phone's page has the poster's glow under it,
    // as Home's has.
    if (!phone) return page;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: -widget.top,
          left: 0,
          right: 0,
          child: Spill(movie: m, height: (size.height * 1.1).clamp(0.0, 1100.0)),
        ),
        page,
      ],
    );
  }

  // Worked out again only when the list of every title or the store changes.
  List<data.Title> get moreLikeThis {
    final m = movie, rows = app.library.rows;
    if (m == null || rows == null || m.genres.isEmpty) return const [];
    final key = (app.library.version, app.store.shape);
    if (key == _likeFor) return _like;
    _likeFor = key;
    return _like = alike(m, rows, app.store, unseenOnly: false, most: 24);
  }

  List<data.Title> _like = const [];
  (int, int)? _likeFor;
}

// Every episode a series can save, as "season:episode", in order: those out ([now] by default;
// catalogue.dart's episodeOut). Episodes with no season or number can't be looked up by add-ons,
// so they're left out.
List<String> episodesOf(Iterable<data.Season> seasons, {DateTime? now}) => [
  for (final s in seasons)
    if (s.number != 0)
      for (final e in s.episodes)
        if (e.number != null && e.number != 0 && episodeOut(e, now: now)) '${s.number}:${e.number}',
];

// Whether the episode "season:episode" is out; one the catalogue doesn't list counts as out.
bool episodeIsOut(List<data.Season> seasons, String ep, {DateTime? now}) {
  final parts = ep.split(':');
  if (parts.length != 2) return true;
  final season = int.tryParse(parts[0]), number = int.tryParse(parts[1]);
  for (final s in seasons) {
    if (s.number != season) continue;
    for (final e in s.episodes) {
      if (e.number == number) return episodeOut(e, now: now);
    }
  }
  return true;
}

// "S2 E5 comes out 14 Dec", for an episode waiting next that isn't out yet.
String waitingLine(List<data.Season> seasons, String ep, {DateTime? now}) {
  final parts = ep.split(':');
  final season = int.tryParse(parts.first), number = int.tryParse(parts.last);
  for (final s in seasons) {
    if (s.number != season) continue;
    for (final e in s.episodes) {
      if (e.number != number) continue;
      final aired = e.aired;
      if (aired != null) {
        return '${episodeName(ep)} comes out ${dayLabel(outDayOf(aired), now: now)}.';
      }
    }
  }
  return '${episodeName(ep)} isn’t out yet.';
}

// The same address, played from its very start.
String fromStart(String href) {
  final uri = Uri.parse(href);
  return uri.replace(queryParameters: {...uri.queryParameters, 't': '0'}).toString();
}

// Where a place was saved: a film's under its slug, an episode's under `slug/season:episode`.
String placeKey(String slug, Map<String, dynamic> place) =>
    place['ep'] == null ? slug : '$slug/${place['ep']}';

// The next episode, waiting at its very start once the one before was finished (store.dart
// saves it with a duration of 1): nothing to resume, it's up next.
bool upNext(Map<String, dynamic> place) =>
    place['ep'] != null && ((place['duration'] as num?) ?? 0) <= 1;

// "S1 E2" from "1:2".
String episodeName(String ep) {
  final parts = ep.split(':');
  return parts.length == 2 ? 'S${parts[0]} E${parts[1]}' : ep;
}

// The hero's facts on one line, as Home's: a series' years in place of its first.
String titleFactsLine(data.Title m, String? years, data.Title? row) {
  final line = heroFacts(m, row);
  if (years == null || m.year == null || years == '${m.year}') return line;
  return line.replaceFirst('${m.year}', years);
}

// The words over the hero: the title (its lettering where the catalogue has it), its facts, Play
// (or the day it comes out), the row of actions, and where it was left.
class _Words extends StatelessWidget {
  const _Words({
    required this.movie,
    required this.years,
    required this.progress,
    required this.watch,
    required this.router,
    required this.phone,
    required this.seasons,
    this.waiting,
  });

  final data.Title movie;
  final String? years;
  final Map<String, dynamic>? progress;
  final bool phone;
  final String watch;
  final AppRouter router;
  final List<data.Season> seasons;
  // The episode waiting next when it isn't out yet (_TitlePageState.waitingNext).
  final String? waiting;

  // An episode says which: "Resume S2 E4 at 12:30", or "Play S2 E5" for the one up next.
  String resumeLabel(Map<String, dynamic> p) {
    final at = formatClock(p['time'] as num);
    final ep = (p['ep'] as String?)?.split(':');
    if (ep == null || ep.length != 2) return 'Resume at $at';
    if (upNext(p)) return 'Play ${episodeName(p['ep'] as String)}';
    return 'Resume ${episodeName(p['ep'] as String)} at $at';
  }

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final width = MediaQuery.sizeOf(context).width;
    final p = progress;
    final factsLine = titleFactsLine(m, years, app.library.bySlug[m.slug]);
    // Not out yet: the day it comes out stands where Play would, and Notify is in the row.
    final release = releaseOf(m, seasons);
    final big = textStyle(size: phone ? TypeSize.fs17 : TypeSize.fs21, weight: 600, height: 1.3);
    final noPlay = !release.out || waiting != null;
    final Widget play = !release.out
        ? Text(comesOut(release), style: big)
        : waiting != null
        ? Text(waitingLine(seasons, waiting!), style: big)
        // Once the copies found while reading are tested, it says what it will play ("Play,
        // 1080p, Hindi"); until then just Play. A title the daily source check found nothing
        // for says so, quietly, and still looks again when pressed.
        : ValueListenableBuilder<int>(
            valueListenable: StreamsAhead.changes,
            builder: (_, _, _) {
              final what = playLabel(m.slug, Uri.parse(watch).queryParameters['ep']);
              final start = p == null ? 'Play' : resumeLabel(p);
              if (m.noSource && what == null) {
                return QuietPlay(
                  label: 'No source right now',
                  autofocus: onTv,
                  onTap: () => router.go(watch),
                );
              }
              return PlayButton(
                // A TV opens the page with Play focused, so OK plays at once.
                autofocus: onTv,
                label: what == null ? start : '$start, $what',
                // Straight into the film: the player starts the stream best for this device,
                // and its Quality page lists the others that answered.
                onTap: () => router.go(watch),
              );
            },
          );
    // Lit as things change: a download, the bell, another device coming on.
    final actions = ListenableBuilder(
      listenable: Listenable.merge([app.downloads, SeriesAlerts.shared, Live.shared.devices]),
      builder: (context, _) {
        final all = titleActions(
          context,
          m,
          out: release.out,
          episodes: m.series ? episodesOf(seasons) : const [],
          watch: watch,
        );
        // A phone keeps the most used in its row, the rest behind "⋯".
        return TitleActionRow(
          heading: m.title,
          autofocus: onTv && noPlay,
          actions: phone
              ? [
                  for (final a in all)
                    if (phoneRow.contains(a.what)) a,
                ]
              : all,
          more: phone
              ? [
                  for (final a in all)
                    if (!phoneRow.contains(a.what)) a,
                ]
              : const [],
        );
      },
    );
    final quiet = textStyle(
      size: phone ? TypeSize.fs15 : TypeSize.fs17,
      color: heroFactsColor,
      height: 1.4,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TitleArt(
          movie: m,
          height: phone ? 56 : (onTv ? 96 : 120),
          maxWidth: phone ? width * 0.7 : 480,
          most: heroTitleMost(m.title.length),
        ),
        // Its Hindi dub's names (more_info.dart).
        AlsoKnownAs(slug: m.slug),
        if (factsLine.isNotEmpty) ...[
          SizedBox(height: phone ? Space.s2 : Space.s3),
          Text(
            factsLine,
            style: textStyle(
              size: phone ? TypeSize.fs15 : TypeSize.fs17,
              color: heroFactsColor,
              height: 1.35,
            ),
          ),
        ],
        SizedBox(height: phone ? Space.s4 : Space.s5),
        play,
        SizedBox(height: phone ? Space.s4 : Space.s5),
        actions,
        // An episode waiting that isn't out yet is said where Play would be.
        if (waiting == null && p != null && upNext(p)) ...[
          const SizedBox(height: Space.s3),
          Text('Up next: ${episodeName(p['ep'] as String)}.', style: quiet),
        ] else if (p != null && !upNext(p)) ...[
          const SizedBox(height: Space.s3),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'You stopped at ${formatClock(p['time'] as num)} of '
                '${formatClock(p['duration'] as num)}. ',
                style: quiet,
              ),
              // From 0, with the saved place left as it is until the player saves a new one, so
              // backing out at once loses nothing.
              Tap(
                onTap: () => router.go(fromStart(watch)),
                builder: (_, hover) => Text(
                  'Start from the beginning',
                  style: quiet.copyWith(
                    color: Tone.print,
                    fontWeight: FontWeight.w500,
                    decoration: TextDecoration.underline,
                    decorationColor: hover ? Tone.print : Tone.ruleStrong,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

// Play when there's nothing found to play: the same pill, quiet (an edge, no fill), so it doesn't
// promise a film; pressed, it still looks again.
class QuietPlay extends StatelessWidget {
  const QuietPlay({super.key, required this.label, required this.onTap, this.autofocus = false});

  final String label;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    autofocus: autofocus,
    label: '$label. Look again',
    builder: (_, hover) => Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: 6),
      decoration: BoxDecoration(
        color: hover ? Tone.controlHover : null,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.search_off, size: 18, color: heroFactsColor),
          const SizedBox(width: Space.s2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle(weight: 500, color: heroFactsColor, height: 1.2),
            ),
          ),
        ],
      ),
    ),
  );
}

// Under the hero: the tagline and overview on the left, no wider than reads well, and the facts,
// people first, on the right; one above the other on a phone.
class TitleBody extends StatelessWidget {
  const TitleBody({
    super.key,
    required this.overview,
    required this.tagline,
    required this.facts,
    required this.phone,
  });

  final String? overview, tagline;
  final List<(String, Widget)> facts;
  final bool phone;

  static const overviewMost = 720.0;

  @override
  Widget build(BuildContext context) {
    final hasTagline = tagline != null && tagline!.isNotEmpty;
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasTagline) ...[
          Text(
            tagline!,
            style: textStyle(
              size: phone ? TypeSize.fs15 : TypeSize.fs17,
              color: Tone.silver,
              height: 1.4,
            ),
          ),
          const SizedBox(height: Space.s3),
        ],
        // A phone shows the first few lines, and the rest on "More".
        if (overview != null)
          phone
              ? MoreText(overview!, style: textStyle(size: TypeSize.fs17, height: 1.55))
              : Text(overview!, style: textStyle(size: TypeSize.fs21, height: 1.55)),
      ],
    );
    final list = Table(
      key: const Key('title-facts'),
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
                  style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: i == facts.length - 1 ? 0 : Space.s3),
                child: value,
              ),
            ],
          ),
      ],
    );
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          about,
          const SizedBox(height: Space.s6),
          list,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 7,
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              key: const Key('title-overview'),
              constraints: const BoxConstraints(maxWidth: overviewMost),
              child: about,
            ),
          ),
        ),
        const SizedBox(width: Space.s12),
        Expanded(flex: 5, child: list),
      ],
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
