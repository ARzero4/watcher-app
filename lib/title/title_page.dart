// A title page, as src/pages/Title.jsx.
import 'dart:async';
import 'dart:isolate';
import 'dart:math' show max;

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../browse/browse_page.dart';
import '../browse/person_page.dart' show MoreFrom, creditFacts, hasCredits;
import '../data/catalogue.dart' as data;
import '../data/hidden.dart' show HiddenTitles;
import '../data/catalogue.dart' show episodeOut, imageUrl, outDayOf;
import '../data/coming.dart' show comesOut, dayLabel, releaseOf;
import '../data/series_alerts.dart';
import '../data/filters.dart' show genreLabel;
import '../data/library.dart' show regionName;
import '../data/names.dart';
import '../design/picture.dart';
import '../design/stars.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/for_you.dart' show alike;
import '../home/home_page.dart' show Spill, TitleArt, heroFacts, heroFactsColor;
import '../home/shelves.dart' show MovingShelves, UnderShelves;
import '../home/widgets.dart';
import '../downloads/save_best.dart';
import '../player/streams.dart' show watchHref;
import '../player/best_copies.dart' show playLabel;
import '../player/streams_ahead.dart';
import '../shell/header.dart' show phoneBarSpace;
import '../shell/requests.dart' show MissingSeasons;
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
  // A series' episodes, read away from the screen (a long series' list took a phone's frame as
  // the page opened): null until they're here, when the words over the picture and the episodes
  // are built. A film has none to wait for.
  late List<data.Season>? _seasons = movie?.series == true
      ? seasonsKept(app.catalogue, widget.slug)
      : const [];
  List<data.Season> get seasons => _seasons ?? const [];

  // A page open a fifth of a second asks for the streams Play would start, so Play needn't wait
  // for them (streams_ahead.dart); a page passed through on the way elsewhere doesn't.
  Timer? askAhead;

  // What the parts that change with the store hear: what's watched and listed, the whole
  // catalogue arriving (the Rating line, More like this) and the titles with no source. Only those
  // parts are built again, not the page.
  static Listenable get changes => Listenable.merge([app.store, app.library, HiddenTitles.shared]);

  @override
  void initState() {
    super.initState();
    if (_seasons == null) {
      unawaited(
        seasonsSoon(app.catalogue, widget.slug).then((found) {
          if (mounted) setState(() => _seasons = found);
        }),
      );
    }
    askAhead = Timer(pageAsksAfter, () {
      // A series asks only once its episodes are read: before, which episode is next (or not out
      // yet) can't be told, and the streams asked for would be the wrong one's.
      if (_seasons != null || movie?.series != true) return askStreamsAhead();
      unawaited(seasonsSoon(app.catalogue, widget.slug).then((_) => askStreamsAhead()));
    });
  }

  void askStreamsAhead() {
    final m = movie;
    if (!mounted || m == null || app.offline.value || waitingNext != null) return;
    StreamsAhead.ask(app.api, m, Uri.parse(watchAddress).queryParameters['ep']);
  }

  @override
  void dispose() {
    askAhead?.cancel();
    super.dispose();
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
      return SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.only(top: phone ? phoneBarSpace(context) : 0),
          child: NotFoundPage(router: widget.router),
        ),
      );
    }
    final g = gutter(size.width);
    final until = m.ended != '${m.year}' ? m.ended : null;
    final years = m.series
        ? [if (m.year != null) '${m.year}', ?until].join('–')
        : m.year == null
        ? null
        : '${m.year}';
    final wordsNow = ListenableBuilder(
      listenable: changes,
      builder: (_, _) => _Words(
        movie: m,
        years: years,
        progress: resume,
        watch: watchAddress,
        router: widget.router,
        phone: phone,
        seasons: seasons,
        waiting: waitingNext,
      ),
    );
    // Play's address and label come from the episodes, so the words wait the moment it takes
    // for them, and Play is built (and on a TV takes the focus) with the right episode.
    final words = _seasons == null ? const SizedBox.shrink() : wordsNow;
    final picture = titlePicture(context, m);
    final body = TitleBody(
      overview: m.overview,
      tagline: m.tagline,
      facts: titleFacts(m, linked: linked),
      phone: phone,
      // At the foot of the facts it adds to.
      more: MoreInfo(movie: m, top: phone ? Space.s4 : Space.s6),
    );
    final gap = phone ? Space.s8 : Space.s16;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (phone)
          PhoneTitleHero(picture: picture, words: words, barSpace: phoneBarSpace(context))
        else
          TitleHero(picture: picture, words: words, top: widget.top),
        Padding(
          padding: EdgeInsets.fromLTRB(g, phone ? Space.s6 : Space.s4, g, gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              body,
              if (m.series && seasons.isNotEmpty) ...[
                SizedBox(height: gap),
                ListenableBuilder(
                  listenable: app.store,
                  builder: (context, _) {
                    final progress = resume;
                    final waiting = waitingNext;
                    return Episodes(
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
                    );
                  },
                ),
              ],
              // Seasons this series lacks, to ask for (requests.dart).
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
      ],
    );
    // A computer's picture brings its own colour; a phone's page has the poster's glow under it,
    // as Home's has, under everything on the page. A Stack either way, so the page keeps its state
    // as a window is made narrower or wider across a phone's width.
    final top = Stack(
      clipBehavior: Clip.none,
      // The page as wide as the list on a computer, as it was before the glow went under it.
      fit: phone ? StackFit.loose : StackFit.passthrough,
      children: [
        if (phone)
          Positioned(
            top: -widget.top,
            left: 0,
            right: 0,
            child: UnderShelves(
              child: Spill(movie: m, height: (size.height * 1.1).clamp(0.0, 1100.0)),
            ),
          ),
        KeyedSubtree(key: const ValueKey('page'), child: column),
      ],
    );
    final after = phone ? Space.s8 : Space.s24;
    // The parts under the page's own, More from and More like this, built only as they come near
    // the window; the page above them isn't built again as the store changes.
    return ListenableBuilder(
      listenable: changes,
      child: top,
      builder: (_, top) {
        final like = moreLikeThis;
        return MovingShelves(
          key: ValueKey('title:${m.slug}'),
          head: top!,
          keepHead: true,
          // The end of the page: a few stars in its black.
          stars: true,
          router: widget.router,
          hide: (slug) => app.store.rating(slug) < 0,
          between: [
            MoreFrom(key: const ValueKey('more-from'), movie: m, router: widget.router, gap: after),
          ],
          // Titles like this one, as For you finds them, watched ones too: a moving shelf, as
          // Home's are.
          shelves: [
            if (like.isNotEmpty)
              data.Shelf(
                title: 'More like this',
                href: null,
                rows: like,
                id: 'more-like:${m.slug}',
              ),
          ],
          end: like.isNotEmpty ? after : (phone ? 0 : max(0.0, Space.s24 - gap)),
        );
      },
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

// The facts beside the overview: the people first (links to their pages, with the catalogue's
// people), then the rest. What the hero's line says already (heroFacts: the year or years, the
// running time or the seasons, the genres, the score) isn't said again.
List<(String, Widget)> titleFacts(data.Title m, {required bool linked}) {
  final tv = m.series;
  final language = m.language == null ? '' : languageNames[m.language] ?? '';
  Widget plain(String text) => Text(text, style: textStyle(size: TypeSize.fs15, height: 1.4));
  return [
    if (linked) ...creditFacts(m),
    for (final (term, value) in [
      ('Directed by', linked ? '' : m.director.join(', ')),
      ('Starring', linked ? '' : m.cast.join(', ')),
      // The hero shows three at most.
      ('Genre', m.genres.length > 3 ? m.genres.map(genreLabel).join(', ') : ''),
      ('Network', m.networks.join(', ')),
      ('Country', m.countries.map(regionName).join(', ')),
      ('Language', language),
      ('Episodes', m.episodes == null || m.episodes == 0 ? '' : '${m.episodes}'),
      // A film's is in the hero; a series' there is its seasons, so an episode's length is here.
      ('Running time', !tv || m.runtime == null || m.runtime == 0 ? '' : '${m.runtime} minutes'),
      ('Certificate', certificateOf(m) ?? ''),
      ('Fan score', m.fans == null ? '' : '${m.fans}'),
    ])
      if (value.isNotEmpty) (term, plain(value)),
  ];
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
    // Not out yet: the day it comes out stands where Play would (and a series' Notify is in the
    // row, where Watcher notifies).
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
                  autofocus: pageTakesFocus,
                  onTap: () => router.go(watch),
                );
              }
              return PlayButton(
                // A TV opens the page with Play focused, so OK plays at once (not when Back
                // brings the focus back to a card on it).
                autofocus: pageTakesFocus,
                label: what == null ? start : '$start, $what',
                // Straight into the film: the player starts the stream best for this device,
                // and its Quality page lists the others that answered.
                onTap: () => router.go(watch),
              );
            },
          );
    // Lit as things change: a title going in or out of Downloads (not each tick of one
    // downloading), Notify.
    final actions = ListenableBuilder(
      listenable: Listenable.merge([inDownloads(app.downloads), SeriesAlerts.shared]),
      builder: (context, _) {
        final all = titleActions(
          context,
          m,
          out: release.out,
          episodes: m.series ? episodesOf(seasons) : const [],
        );
        // A phone keeps the most used in its row, the rest behind "⋯".
        return TitleActionRow(
          heading: m.title,
          autofocus: pageTakesFocus && noPlay,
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
        // Where it was left goes with Resume, from 0 with the saved place left as it is until the
        // player saves a new one, so backing out at once loses nothing.
        if (p == null || upNext(p))
          play
        else
          PlayWithPlace(
            play: play,
            time: p['time'] as num,
            duration: p['duration'] as num,
            phone: phone,
            onStartOver: () => router.go(fromStart(watch)),
          ),
        // An episode waiting that isn't out yet is said where Play would be.
        if (waiting == null && p != null && upNext(p)) ...[
          SizedBox(height: phone ? Space.s3 : Space.s4),
          Text('Up next: ${episodeName(p['ep'] as String)}.', style: quiet),
        ],
        SizedBox(height: phone ? Space.s4 : Space.s5),
        actions,
      ],
    );
  }
}

// Resume with where it was left, "9:41 of 2:49:04 · Start over": beside it, or under it on a
// phone.
class PlayWithPlace extends StatelessWidget {
  const PlayWithPlace({
    super.key,
    required this.play,
    required this.time,
    required this.duration,
    required this.phone,
    required this.onStartOver,
  });

  final Widget play;
  final num time, duration;
  final bool phone;
  final VoidCallback onStartOver;

  @override
  Widget build(BuildContext context) {
    final quiet = textStyle(
      size: phone ? TypeSize.fs15 : TypeSize.fs17,
      color: heroFactsColor,
      height: 1.4,
    );
    final left = Wrap(
      key: const Key('resume-left'),
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('${formatClock(time)} of ${formatClock(duration)} · ', style: quiet),
        Tap(
          onTap: onStartOver,
          label: 'Start from the beginning',
          builder: (_, hover) => Text(
            'Start over',
            style: quiet.copyWith(
              color: Tone.print,
              fontWeight: FontWeight.w500,
              decoration: TextDecoration.underline,
              decorationColor: hover ? Tone.print : Tone.ruleStrong,
            ),
          ),
        ),
      ],
    );
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        // A finger's Start over is 48 high already, room enough under Resume.
        children: [
          play,
          if (!bigTargets) const SizedBox(height: Space.s2),
          left,
        ],
      );
    }
    return Wrap(
      spacing: Space.s5,
      runSpacing: Space.s2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [play, left],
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
    this.more,
  });

  final String? overview, tagline;
  final List<(String, Widget)> facts;
  final bool phone;
  // Under the facts: More info (more_info.dart), which opens more of them.
  final Widget? more;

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
    final table = Table(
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
    final list = more == null
        ? table
        : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [table, more!]);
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
        // A wide window's gap beside the overview has a few stars in it.
        Expanded(
          flex: 7,
          child: StarField(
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

// Series' episodes read lately, a few, so going back to a page shows them at once: by the
// catalogue they're from, which a newer one replaces.
final _seasonsRead = <String, List<data.Season>>{};
final _seasonsReading = <String, Future<List<data.Season>>>{};
Object? _seasonsFrom;

String _seasonsKey(data.Catalogue c, String slug) {
  if (!identical(c, _seasonsFrom)) {
    _seasonsRead.clear();
    _seasonsReading.clear();
    _seasonsFrom = c;
  }
  return slug;
}

// The episodes already read, or null.
List<data.Season>? seasonsKept(data.Catalogue c, String slug) => _seasonsRead[_seasonsKey(c, slug)];

// The episodes, read from the catalogue's file on another thread: the whole list's JSON is
// decoded there, not on the drawing thread.
Future<List<data.Season>> seasonsSoon(data.Catalogue c, String slug) {
  final key = _seasonsKey(c, slug);
  if (_seasonsRead[key] case final found?) return Future.value(found);
  return _seasonsReading[key] ??= () async {
    List<data.Season> found;
    try {
      final path = c.path;
      found = await _seasonsAway(path, slug);
    } on Object {
      // Read here after all, rather than show a series with no episodes.
      try {
        found = c.closed ? const [] : c.seasons(slug);
      } on Object {
        found = const [];
      }
    }
    if (identical(_seasonsFrom, c)) {
      _seasonsReading.remove(key);
      if (_seasonsRead.length >= 8) _seasonsRead.remove(_seasonsRead.keys.first);
      _seasonsRead[key] = found;
    }
    return found;
  }();
}

// Top level, so the closure sent to the other thread holds only the path and the slug: made
// inside seasonsSoon it carried the catalogue (its open database can't be sent), always failed,
// and the episodes were read here after all.
Future<List<data.Season>> _seasonsAway(String path, String slug) =>
    Isolate.run(() => _seasonsIn(path, slug));

// Its own function, so only the path and the slug go to the other thread.
List<data.Season> _seasonsIn(String path, String slug) {
  final c = data.Catalogue(path);
  try {
    return c.seasons(slug);
  } finally {
    c.close();
  }
}
