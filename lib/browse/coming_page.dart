// Coming soon: the series in My list or started, with their episodes out lately and those still
// to come, by the day the catalogue gives them. Series still running with no days known yet are
// listed apart, and so are titles in My list or followed that aren't out yet, each with the day
// it comes out, the bell (a series) and My list, never Play. Opening it counts as having seen
// what's new (the badge by My list goes).
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart';
import '../design/empty_state.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../title/follow_bell.dart';
import '../home/widgets.dart' show ThumbTitle;
import '../player/streams.dart' show watchHref;
import '../shell/router.dart';
import 'browse_page.dart';
import 'person_page.dart' show FromPeopleYouFollow;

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

// "14 Dec", or "14 Dec 2027" in another year.
String dayLabel(DateTime day, {DateTime? now}) {
  final year = (now ?? DateTime.now()).year;
  final short = '${day.day} ${_months[day.month - 1]}';
  return day.year == year ? short : '$short ${day.year}';
}

// What a title not out yet shows where Play would be: "Comes out 14 Dec", or "Coming soon" with
// no day known.
String comesOut(Release r, {DateTime? now}) =>
    r.day == null ? 'Coming soon' : 'Comes out ${dayLabel(r.day!, now: now)}';

class ComingPage extends StatefulWidget {
  const ComingPage({super.key, required this.router});

  final AppRouter router;

  @override
  State<ComingPage> createState() => _ComingPageState();
}

class _ComingPageState extends State<ComingPage> {
  // Worked out once as the page opens: what's new is still shown after the badge goes.
  late final List<FollowedEpisode> lately;
  late final List<FollowedEpisode> coming;
  // Series with more episodes than last time, but no days to say which.
  late final List<String> grown;
  // Running series with nothing dated to come.
  late final List<String> running;
  // Titles in My list or followed that aren't out yet, soonest first (no day known last).
  late final List<(String, Release)> notOut;
  final titles = <String, data.Title?>{};

  data.Title? titleOf(String slug) => titles.putIfAbsent(slug, () {
    try {
      return app.catalogue.title(slug);
    } on Object {
      return null;
    }
  });

  @override
  void initState() {
    super.initState();
    final store = app.store, catalogue = app.catalogue;
    final now = DateTime.now();
    // Every followed series' episodes, read once for everything below.
    final seasons = followedSeasons(store, catalogue);
    // New since the last look, however long ago that was, and at least the last 14 days.
    final fortnight = now.subtract(const Duration(days: 14));
    final seen = app.following.seen;
    final since = seen != null && seen.isBefore(fortnight) ? seen : fortnight;
    lately = newEpisodesFor(store, catalogue, since, now: now, seasons: seasons);
    coming = upcomingFor(store, catalogue, now: now, seasons: seasons);
    final dated = {
      for (final e in [...lately, ...coming]) e.slug,
    };
    grown = [
      for (final slug in app.following.fresh)
        if (!dated.contains(slug)) slug,
    ];
    running = [
      for (final slug in episodeCounts(store, catalogue, seasons: seasons).keys)
        if (!dated.contains(slug) &&
            !grown.contains(slug) &&
            const {'Returning Series', 'In Production'}.contains(titleOf(slug)?.record?['status']))
          slug,
    ];
    final thisYear = now.year;
    final mine = {
      for (final s in store.list)
        if (!s.startsWith(data.folderPrefix)) s,
      ...seasons.keys,
    };
    // Anything from before this year is out: only newer ones are read in full. Their years come
    // from the whole catalogue's rows, or with those not read yet, in one look at the index.
    final rows = app.library.bySlug;
    final years = rows.isNotEmpty
        ? {for (final slug in mine) slug: rows[slug]?.year}
        : catalogue.yearsOf(mine);
    notOut = [
      for (final slug in mine)
        if (years.containsKey(slug))
          if (years[slug] case final y when y == null || y >= thisYear)
            if (titleOf(slug) case final m?)
              if (releaseOf(m, m.series ? seasons[slug] ?? seasonsOf(slug) : const [], now: now)
                  case final r when !r.out)
                (slug, r),
    ]..sort((a, b) => (a.$2.day ?? DateTime(9999)).compareTo(b.$2.day ?? DateTime(9999)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) app.following.looked(store, catalogue, seasons: seasons);
    });
  }

  List<data.Season> seasonsOf(String slug) {
    try {
      return app.catalogue.seasons(slug);
    } on Object {
      return const [];
    }
  }

  // A title not out yet: the bell (a series) and My list beside the day, in place of Play.
  Widget notOutControls(String slug) => ListenableBuilder(
    listenable: app.store,
    builder: (_, _) {
      final listed = app.store.list.contains(slug);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (titleOf(slug)?.series ?? false) FollowBell(slug: slug),
          Tap(
            label: listed ? 'Remove from my list' : 'Add to my list',
            onTap: () => app.store.toggleList(slug),
            builder: (_, hover) => Padding(
              padding: const EdgeInsets.all(Space.s2),
              child: Icon(
                listed ? Icons.bookmark : Icons.bookmark_add_outlined,
                size: 22,
                color: hover || listed ? Tone.print : Tone.silver,
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget section(String heading, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Semantics(
        header: true,
        child: Text(heading, style: textStyle(size: 22, weight: 600, height: 1.2)),
      ),
      const SizedBox(height: Space.s4),
      Container(height: 1, color: Tone.rule),
      ...rows,
      const SizedBox(height: Space.s10),
    ],
  );

  // An episode out opens it in the player; the rest open the series' page.
  Widget row(String slug, String what, String when, {String? play, Widget? trailing}) {
    final m = titleOf(slug);
    return _Row(
      movie: m,
      name: m?.title ?? slug,
      what: what,
      when: when,
      trailing: trailing,
      onTap: m == null
          ? null
          : () => widget.router.go(play == null ? data.hrefOf(m) : watchHref(slug, play)),
    );
  }

  String episodeLine(FollowedEpisode e) {
    final name = e.name == null || e.name!.isEmpty ? '' : ', ${e.name}';
    return 'S${e.season} E${e.number}$name';
  }

  @override
  Widget build(BuildContext context) {
    final nothing =
        lately.isEmpty && coming.isEmpty && grown.isEmpty && running.isEmpty && notOut.isEmpty;
    final waiting = {for (final (slug, _) in notOut) slug};
    // One column, centred at 960 on a wide window, stars in the margins either side.
    return CentredPage(
      seed: 41,
      child: Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageHeading(
              title: 'Coming soon',
              intro: nothing
                  ? null
                  : const Intro(
                      'New and coming episodes of the series in My list or that you’ve started.',
                    ),
            ),
            PageColumn(
              width: centredPageWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Titles new from the people followed (person_page.dart).
                  FromPeopleYouFollow(router: widget.router),
                  if (nothing)
                    const EmptyState(
                      icon: Icons.event_outlined,
                      seed: 41,
                      text:
                          'Nothing new or coming up yet. Series you add to My list or start '
                          'watching show here.',
                    ),
                  if (lately.isNotEmpty || grown.isNotEmpty)
                    section('New episodes', [
                      for (final e in lately.reversed)
                        row(e.slug, episodeLine(e), 'Out ${dayLabel(e.out)}', play: e.ep),
                      for (final slug in grown) row(slug, 'New episodes in Watcher', ''),
                    ]),
                  if (coming.isNotEmpty)
                    section('Coming up', [
                      // The bell and My list once for each series not out yet, on its first row.
                      for (final (i, e) in coming.indexed)
                        row(
                          e.slug,
                          episodeLine(e),
                          dayLabel(e.out),
                          trailing:
                              waiting.contains(e.slug) &&
                                  !coming.take(i).any((before) => before.slug == e.slug)
                              ? notOutControls(e.slug)
                              : null,
                        ),
                    ]),
                  if (notOut.any((t) => !coming.any((e) => e.slug == t.$1)))
                    section('Not out yet', [
                      for (final (slug, r) in notOut)
                        if (!coming.any((e) => e.slug == slug))
                          row(
                            slug,
                            titleOf(slug)?.series ?? false ? 'Series' : 'Film',
                            comesOut(r),
                            trailing: notOutControls(slug),
                          ),
                    ]),
                  if (running.isNotEmpty)
                    section('Still running', [
                      for (final slug in running) row(slug, 'More episodes expected', ''),
                    ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.movie,
    required this.name,
    required this.what,
    required this.when,
    required this.onTap,
    this.trailing,
  });

  final data.Title? movie;
  final String name, what, when;
  final VoidCallback? onTap;
  // Controls after the day (the bell and My list, for a title not out yet).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    return Tap(
      onTap: onTap,
      ring: 0,
      builder: (_, hover) => Container(
        padding: const EdgeInsets.symmetric(vertical: Space.s3),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Tone.rule)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: m == null
                  ? null
                  : m.poster != null
                  ? Picture(url: data.posterUrl(m.poster!, 92), aspect: 2 / 3)
                  : ThumbTitle(movie: m),
            ),
            const SizedBox(width: Space.s4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: textStyle(weight: 600).copyWith(
                      decoration: hover ? TextDecoration.underline : TextDecoration.none,
                      decorationColor: Tone.print,
                    ),
                  ),
                  Text(
                    what,
                    style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                  ),
                ],
              ),
            ),
            if (when.isNotEmpty) ...[
              const SizedBox(width: Space.s4),
              Text(when, style: textStyle(size: TypeSize.fs15)),
            ],
            if (trailing != null) ...[const SizedBox(width: Space.s3), trailing!],
          ],
        ),
      ),
    );
  }
}
