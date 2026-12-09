// A person's page (/person/<folded name>): everything of theirs in Watcher, as director, creator,
// writer or cast, with their roles and Movies or Series to narrow it, the usual sorts, how many
// have been watched, Play for the next one not seen, and a bell to follow them. Also the small
// pieces that lead here: the names on a title page, "More from", the People row in search, the
// People box in the filter panel, Coming soon's new titles from people followed, and Home's
// "From directors you like". All of it hides when the catalogue has no people table.
import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../android/notify_ask.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show releaseOf;
import '../data/filters.dart' show Option;
import '../data/hidden.dart' show HiddenTitles;
import '../data/people.dart';
import '../data/people_follow.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show CardShelf, PosterCard, ShelfHeading, shelfHeadGap;
import '../player/streams.dart' show watchHref;
import '../shell/note.dart';
import '../shell/router.dart';
import 'browse_page.dart';
import 'dropdown.dart';

String personHref(String fold) => '/person/${Uri.encodeComponent(fold)}';

FollowedPeople get followedPeople => FollowedPeople.at(app.store.file.parent);

// Seen: finished, or marked as watched.
bool _seen(String slug) => app.store.watched(slug) || app.store.finished(slug);

const _sorts = {
  'newest': 'Newest first',
  'oldest': 'Oldest first',
  'rated': 'Highest rated',
  'popular': 'Most popular',
};

class PersonPage extends StatefulWidget {
  const PersonPage({super.key, required this.fold, required this.router});

  final String fold;
  final AppRouter router;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  String role = '';
  String type = '';
  String sort = 'newest';

  @override
  void initState() {
    super.initState();
    app.library.addListener(redraw);
    // A title watched or marked changes "N watched" and what Play offers.
    app.store.addListener(redraw);
    followedPeople.addListener(redraw);
    if (app.library.rows == null) unawaited(app.library.load(app.store.region));
  }

  @override
  void dispose() {
    app.library.removeListener(redraw);
    app.store.removeListener(redraw);
    followedPeople.removeListener(redraw);
    super.dispose();
  }

  // Whether a title is out yet (coming.dart's releaseOf). Only one from this year or with no year
  // is read in full to tell, once each.
  final _out = <String, bool>{};
  bool outNow(data.Title m) {
    final year = DateTime.now().year;
    if (m.year != null && m.year! < year) return true;
    if (m.year != null && m.year! > year) return false;
    return _out.putIfAbsent(m.slug, () {
      try {
        final full = app.catalogue.title(m.slug);
        if (full == null) return true;
        return releaseOf(full, full.series ? app.catalogue.seasons(m.slug) : const []).out;
      } on Object {
        return m.year == null || m.year! <= year;
      }
    });
  }

  void redraw() {
    if (mounted) setState(() {});
  }

  Widget box(Widget child) => SliverToBoxAdapter(child: child);

  @override
  Widget build(BuildContext context) {
    final p = people;
    final works = p?.worksOf(widget.fold) ?? const <Credit>[];
    if (p == null || works.isEmpty) {
      return box(
        PageHeading(
          title: 'Not found',
          phoneTitle: true,
          intro: Intro(
            p == null
                ? 'This catalogue doesn’t list people yet. Try again after it updates.'
                : 'Nobody by that name is in Watcher.',
          ),
        ),
      );
    }
    final name = p.nameOf(widget.fold) ?? works.first.name;
    final rolesOf = <String, Set<String>>{};
    for (final c in works) {
      (rolesOf[c.slug] ??= {}).add(c.role);
    }
    final rows = app.library.bySlug;
    // Only titles with a source (Title.noSource): a person's page offers what can be played. How
    // many is known before the whole catalogue is read, so the count doesn't change as it comes.
    final all = [for (final slug in rolesOf.keys) ?app.library.shownBySlug(slug)];
    final offered = rows.isNotEmpty
        ? all.length
        : rolesOf.keys.where((slug) => !app.catalogue.noSource(slug)).length;
    // The roles of the titles offered: a chip never leads to an empty list.
    final present = [
      for (final r in roles)
        if (all.any((m) => rolesOf[m.slug]!.contains(r))) r,
    ];
    final list =
        all
            .where(
              (m) =>
                  (role.isEmpty || rolesOf[m.slug]!.contains(role)) &&
                  (type.isEmpty || (type == 'series') == m.series),
            )
            .toList()
          ..sort(switch (sort) {
            'oldest' => (a, b) => (a.year ?? 9999).compareTo(b.year ?? 9999),
            // As the lists' Highest rated: a score from a handful of votes counts for nothing.
            'rated' => (a, b) {
              if (a.rated != b.rated) return a.rated ? -1 : 1;
              if (!a.rated) return a.rank.compareTo(b.rank);
              return b.score!.compareTo(a.score!);
            },
            'popular' => (a, b) => a.rank.compareTo(b.rank),
            _ => (a, b) => (b.year ?? 0).compareTo(a.year ?? 0),
          });
    final seen = all.where((m) => _seen(m.slug)).length;
    // Play: the first not seen that's out (one announced for next year can't be played).
    final next = list.where((m) => !_seen(m.slug) && outNow(m)).firstOrNull;
    final follows = followedPeople.follows(widget.fold);
    final kinds = {for (final m in all) m.series};
    return SliverMainAxisGroup(
      slivers: [
        box(
          PageHeading(
            title: name,
            phoneTitle: true,
            bottom: Space.s6,
            intro: Intro(
              rows.isEmpty
                  ? '$offered title${offered == 1 ? '' : 's'} in Watcher.'
                  : '$offered title${offered == 1 ? '' : 's'} in Watcher, $seen watched.',
            ),
            action: PersonButton(
              icon: follows ? Icons.notifications_active : Icons.notifications_none,
              label: follows ? 'Following' : 'Follow',
              onTap: () {
                if (follows) {
                  followedPeople.unfollow(widget.fold);
                } else {
                  followedPeople.follow(widget.fold, name, rolesOf.keys.toSet());
                  showNote(context, 'You’ll see new titles of $name in Coming soon.');
                  unawaited(NotifyAsk.shared.after(context, NotifyWhy.person));
                }
              },
            ),
          ),
        ),
        // One line for each: Play, the roles (a row that scrolls), Movies or Series, the sort.
        box(
          PageColumn(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (next != null)
                  _Line(
                    child: PersonButton(
                      icon: Icons.play_arrow,
                      label: 'Play ${next.title}',
                      primary: true,
                      onTap: () => widget.router.go(
                        next.series ? data.hrefOf(next) : watchHref(next.slug, null),
                      ),
                    ),
                  ),
                if (present.length > 1)
                  _Line(
                    child: ScrollingChips(
                      children: [
                        for (final r in ['', ...present])
                          PersonButton(
                            label: r.isEmpty ? 'All roles' : roleLabels[r]!,
                            chosen: role == r,
                            onTap: () => setState(() => role = r),
                          ),
                      ],
                    ),
                  ),
                if (kinds.length > 1)
                  _Line(
                    child: SegmentedChoice(
                      chosen: type,
                      options: const [('', 'Both'), ('movie', 'Movies'), ('series', 'Series')],
                      onChoose: (t) => setState(() => type = t),
                    ),
                  ),
                SizedBox(
                  width: dropdownWidth(context, 200),
                  child: Dropdown(
                    label: 'Sort by',
                    single: true,
                    // Over the page, so the lines above don't move as it opens.
                    floating: true,
                    options: [for (final e in _sorts.entries) Option(e.key, e.value, -1)],
                    chosen: [sort],
                    onToggle: (v) => setState(() => sort = v),
                  ),
                ),
              ],
            ),
          ),
        ),
        box(const SizedBox(height: Space.s6)),
        if (rows.isEmpty)
          const PlaceholderRows()
        else
          IndexSliver(
            movies: list,
            empty: 'Nothing of theirs with these choices.',
            router: widget.router,
            place: 'person',
          ),
        box(const SizedBox(height: Space.s24)),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s3),
    child: child,
  );
}

// Chips in one line that scrolls sideways when they don't fit, fading out at the end, with room
// after the last so it can be seen whole. A chip reached with the keyboard or a remote slides
// into view.
class ScrollingChips extends StatelessWidget {
  const ScrollingChips({super.key, required this.children});

  final List<Widget> children;

  static const _fade = Space.s8;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        colors: const [Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
        stops: [0, 1 - _fade / r.width.clamp(_fade, double.infinity), 1],
      ).createShader(r),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context)
            .copyWith(dragDevices: PointerDeviceKind.values.toSet()),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          // The focus ring and the fade's width after the last chip.
          padding: const EdgeInsets.fromLTRB(2, 2, _fade, 2),
          child: Row(
            children: [
              for (final (i, c) in children.indexed) ...[
                if (i > 0) const SizedBox(width: Space.s2),
                c,
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

// One of a few, as one pill: List | Posters' look (results_view.dart's ViewSwitch). Each side says
// its name and whether it's chosen to a screen reader.
class SegmentedChoice extends StatelessWidget {
  const SegmentedChoice({
    super.key,
    required this.options,
    required this.chosen,
    required this.onChoose,
  });

  final List<(String value, String label)> options;
  final String chosen;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      border: Border.all(color: Tone.controlEdge),
      borderRadius: BorderRadius.circular(controlHeight / 2),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (value, label) in options)
          Tap(
            onTap: () => onChoose(value),
            label: label,
            toggled: value == chosen,
            builder: (_, hover) {
              final on = value == chosen;
              return Container(
                height: controlHeight - 6,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: Space.s4),
                decoration: BoxDecoration(
                  color: on ? Tone.print : (hover ? Tone.controlHover : null),
                  borderRadius: BorderRadius.circular((controlHeight - 6) / 2),
                ),
                child: Text(
                  label,
                  style: textStyle(
                    size: TypeSize.fs15,
                    weight: 600,
                    height: 1.2,
                    color: on ? Tone.screen : Tone.print,
                  ),
                ),
              );
            },
          ),
      ],
    ),
  );
}

// A small round-ended button: a choice (lit when [chosen]), or an action ([primary] filled).
class PersonButton extends StatelessWidget {
  const PersonButton({
    super.key,
    required this.label,
    this.onTap,
    this.icon,
    this.primary = false,
    this.chosen = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary, chosen;

  @override
  Widget build(BuildContext context) {
    final lit = primary || chosen;
    return Tap(
      onTap: onTap,
      label: label,
      builder: (_, hover) => Container(
        height: controlHeight,
        padding: const EdgeInsets.symmetric(horizontal: Space.s4),
        decoration: BoxDecoration(
          color: lit ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(controlHeight / 2),
          border: lit ? null : Border.all(color: hover ? Tone.print : Tone.controlEdge),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: lit ? Tone.onSelected : Tone.print),
              const SizedBox(width: Space.s2),
            ],
            Text(
              label,
              style: textStyle(
                size: TypeSize.fs15,
                weight: 600,
                height: 1.2,
                color: lit ? Tone.onSelected : Tone.print,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// A name that opens its person's page: only when that page offers something besides the title it
// was found on (personHasTitles), else the name as plain text.
class PersonLink extends StatelessWidget {
  const PersonLink({
    super.key,
    required this.name,
    required this.fold,
    this.part,
    this.except,
    this.style,
  });

  final String name, fold;
  final String? part;
  // The title the name is shown on, which doesn't count as something of theirs to offer.
  final String? except;
  // The name's style; a small one by default.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final base = style ?? textStyle(size: TypeSize.fs15, weight: 500, height: 1.4);
    TextSpan? partOf() => part != null && part!.isNotEmpty
        ? TextSpan(
            text: ' as $part',
            style: base.copyWith(color: Tone.silver, fontWeight: FontWeight.w400),
          )
        : null;
    if (!personHasTitles(fold, except: except)) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(text: name, style: base),
            ?partOf(),
          ],
        ),
      );
    }
    return Tap(
      onTap: () => RouterScope.of(context)?.go(personHref(fold)),
      label: name,
      builder: (_, hover) => Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: name,
              style: base.copyWith(
                decoration: hover ? TextDecoration.underline : TextDecoration.none,
                decorationColor: Tone.print,
              ),
            ),
            ?partOf(),
          ],
        ),
      ),
    );
  }
}

// Whether a person's page has something to offer: at least one title of theirs in Watcher with a
// source, other than [except] (the title the name is on). Nobody has without the catalogue's
// people. Kept until the catalogue or the titles with no source change.
bool personHasTitles(String fold, {String? except}) {
  final p = people;
  if (p == null || fold.isEmpty) return false;
  final key = (p.db, HiddenTitles.shared.generation);
  if (key != _linkableFor) {
    _linkable.clear();
    _linkableFor = key;
  }
  final mine = '$fold|${except ?? ''}';
  return _linkable[mine] ??= () {
    try {
      final catalogue = app.catalogue;
      return p.slugsOf(fold).any((slug) => slug != except && !catalogue.noSource(slug));
    } on Object {
      return false;
    }
  }();
}

final _linkable = <String, bool>{};
Object? _linkableFor;

// Whether a title page shows its people as links (and so not as plain text in its facts).
bool hasCredits(String slug) {
  try {
    return people?.creditsOf(slug).isNotEmpty ?? false;
  } on Object {
    return false;
  }
}

// A title page's people, as lines of its facts: Directed by, Created by, Written by and Starring
// (the top 10), each name opening its person's page. Empty without the catalogue's people.
List<(String, Widget)> creditFacts(data.Title movie) {
  const headings = {
    'director': 'Directed by',
    'creator': 'Created by',
    'writer': 'Written by',
    'cast': 'Starring',
  };
  final List<Credit> credits;
  try {
    credits = people?.creditsOf(movie.slug) ?? const [];
  } on Object {
    return const [];
  }
  return [
    for (final r in headings.keys)
      if (credits.where((c) => c.role == r).toList() case final mine when mine.isNotEmpty)
        (headings[r]!, creditLinks(mine.take(r == 'cast' ? 10 : 6).toList(), except: movie.slug)),
  ];
}

// A label and what it labels: side by side, the label in a column of [labelWidth]; on a phone,
// one above the other. (A Flex turned on its side would give its Flexible no height to share.)
Widget labelled({
  required bool phone,
  required double labelWidth,
  required Widget label,
  required Widget value,
}) => phone
    ? Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [label, value],
      )
    : Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: labelWidth, child: label),
          Expanded(child: value),
        ],
      );

// People's names, each a link to their page where it has something to offer (PersonLink), with
// the parts they play, a comma between them.
Widget creditLinks(List<Credit> list, {String? except}) => Wrap(
  spacing: Space.s1,
  runSpacing: Space.s1,
  children: [
    for (final (i, c) in list.indexed)
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PersonLink(name: c.name, fold: c.fold, part: c.part, except: except),
          if (i < list.length - 1) Text(', ', style: textStyle(size: TypeSize.fs15, height: 1.4)),
        ],
      ),
  ],
);

// "More from Christopher Nolan": the other titles of a film's first director (a series' creator,
// else its lead), most popular first. Nothing when there are fewer than three.
class MoreFrom extends StatelessWidget {
  const MoreFrom({super.key, required this.movie, required this.router, required this.gap});

  final data.Title movie;
  final AppRouter router;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final p = people;
    final rows = app.library.bySlug;
    if (p == null || rows.isEmpty) return const SizedBox.shrink();
    final List<Credit> credits;
    try {
      credits = p.creditsOf(movie.slug);
    } on Object {
      return const SizedBox.shrink();
    }
    final who =
        credits.where((c) => c.role == 'director').firstOrNull ??
        credits.where((c) => c.role == 'creator').firstOrNull ??
        (movie.series ? credits.where((c) => c.role == 'cast').firstOrNull : null);
    if (who == null) return const SizedBox.shrink();
    final theirs = [
      for (final slug in p.slugsOf(who.fold))
        if (slug != movie.slug) ?app.library.shownBySlug(slug),
    ]..sort((a, b) => a.rank.compareTo(b.rank));
    if (theirs.length < 3) return const SizedBox.shrink();
    final title = 'More from ${who.name}';
    final movies = theirs.take(20).toList();
    void open(data.Title t) => router.go(data.hrefOf(t));
    return Padding(
      padding: EdgeInsets.only(bottom: gap),
      // A wide window's row stands still with seven across; more than seven scroll.
      child: MediaQuery.sizeOf(context).width > 1100 && movies.length > 7
          ? SevenAcross(title: title, movies: movies, onOpen: open)
          : CardShelf(title: title, movies: movies, onOpen: open),
    );
  }
}

// A wide window's shelf of more than seven: seven across, as CardShelf, and the rest scrolled to.
// A card reached with the keyboard, a remote or a controller slides into view; a mouse drags the
// row or uses the arrows beside its heading, which keys needn't stop at.
class SevenAcross extends StatefulWidget {
  const SevenAcross({super.key, required this.title, required this.movies, required this.onOpen});

  final String title;
  final List<data.Title> movies;
  final ValueChanged<data.Title> onOpen;

  @override
  State<SevenAcross> createState() => _SevenAcrossState();
}

class _SevenAcrossState extends State<SevenAcross> {
  final scroll = ScrollController();

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  // Seven cards on, or back.
  void page(int way, double step) {
    if (!scroll.hasClients) return;
    final p = scroll.position;
    unawaited(
      scroll.animateTo(
        (p.pixels + way * step * 7).clamp(p.minScrollExtent, p.maxScrollExtent),
        duration: const Duration(milliseconds: 450),
        curve: ease,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final w = (width - 2 * g - 6 * Space.s5) / 7;
    Widget arrow(int way) => ListenableBuilder(
      listenable: scroll,
      builder: (_, _) {
        final p = scroll.hasClients && scroll.position.hasContentDimensions
            ? scroll.position
            : null;
        final can =
            p != null && (way < 0 ? p.pixels > p.minScrollExtent : p.pixels < p.maxScrollExtent);
        return Tap(
          label: way < 0 ? 'Back along the row' : 'On along the row',
          onTap: can ? () => page(way, w + Space.s5) : null,
          builder: (_, hover) => Container(
            width: controlHeight,
            height: controlHeight,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: hover ? Tone.controlHover : null,
              border: Border.all(color: can && hover ? Tone.print : Tone.controlEdge),
            ),
            child: Icon(
              way < 0 ? Icons.chevron_left : Icons.chevron_right,
              color: can ? Tone.print : Tone.ruleStrong,
            ),
          ),
        );
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(left: g, right: g, bottom: shelfHeadGap(width)),
          child: Row(
            children: [
              Expanded(child: ShelfHeading(title: widget.title)),
              // For a mouse: the keyboard and a remote move along the cards themselves.
              ExcludeFocus(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    arrow(-1),
                    const SizedBox(width: Space.s2),
                    arrow(1),
                  ],
                ),
              ),
            ],
          ),
        ),
        ScrollConfiguration(
          behavior: ScrollConfiguration.of(context)
              .copyWith(dragDevices: PointerDeviceKind.values.toSet()),
          child: SingleChildScrollView(
            controller: scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: g),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, m) in widget.movies.indexed) ...[
                  if (i > 0) const SizedBox(width: Space.s5),
                  SizedBox(
                    width: w,
                    child: PosterCard(movie: m, width: w, onTap: () => widget.onOpen(m)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// Search's People row: the people whose names answer what's typed, with how many titles each
// has, before the titles found.
class PeopleRow extends StatefulWidget {
  const PeopleRow({super.key, required this.words, required this.router});

  final String words;
  final AppRouter router;

  @override
  State<PeopleRow> createState() => _PeopleRowState();
}

class _PeopleRowState extends State<PeopleRow> {
  List<PersonHit> hits = const [];
  String? asked;
  Timer? soon;

  @override
  void initState() {
    super.initState();
    look();
  }

  @override
  void didUpdateWidget(PeopleRow old) {
    super.didUpdateWidget(old);
    if (old.words != widget.words) look();
  }

  @override
  void dispose() {
    soon?.cancel();
    super.dispose();
  }

  void look() {
    soon?.cancel();
    final words = widget.words;
    if (people == null || foldName(words).replaceAll(' ', '').length < 3) {
      // A look still under way for earlier words mustn't show when it comes back.
      asked = null;
      if (hits.isNotEmpty) setState(() => hits = const []);
      return;
    }
    soon = Timer(const Duration(milliseconds: 250), () async {
      asked = words;
      final p = people;
      if (p == null) return;
      final found = await People.findAway(
        p.path,
        words,
      ).catchError((Object _) => const <PersonHit>[]);
      if (mounted && asked == words) setState(() => hits = found);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (hits.isEmpty) return const SizedBox.shrink();
    final g = gutter(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, 0, g, Space.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'People',
            style: textStyle(size: TypeSize.fs15, weight: 600, color: Tone.silver),
          ),
          const SizedBox(height: Space.s3),
          Wrap(
            spacing: Space.s3,
            runSpacing: Space.s3,
            children: [
              for (final h in hits)
                PersonButton(
                  icon: Icons.person_outline,
                  label: '${h.name} · ${h.titles} title${h.titles == 1 ? '' : 's'}',
                  onTap: () => widget.router.go(personHref(h.fold)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// The filter panel's People box: names typed find people (suggestions as you type), each one
// picked becomes a chip; with two or more, titles have all of them or any of them.
class PeopleBox extends StatefulWidget {
  const PeopleBox({super.key, required this.chosen, required this.any, required this.onChange});

  final List<String> chosen;
  final bool any;
  final void Function(List<String> chosen, bool any) onChange;

  @override
  State<PeopleBox> createState() => _PeopleBoxState();
}

class _PeopleBoxState extends State<PeopleBox> {
  final words = TextEditingController();
  List<PersonHit> hits = const [];
  Timer? soon;

  @override
  void initState() {
    super.initState();
    words.addListener(look);
  }

  @override
  void dispose() {
    soon?.cancel();
    words.dispose();
    super.dispose();
  }

  void look() {
    soon?.cancel();
    final typed = words.text;
    if (foldName(typed).replaceAll(' ', '').length < 3) {
      if (hits.isNotEmpty) setState(() => hits = const []);
      return;
    }
    soon = Timer(const Duration(milliseconds: 200), () async {
      final p = people;
      if (p == null) return;
      final found = await People.findAway(
        p.path,
        typed,
        limit: 6,
      ).catchError((Object _) => const <PersonHit>[]);
      if (mounted && words.text == typed) setState(() => hits = found);
    });
  }

  void pick(String fold) {
    words.clear();
    setState(() => hits = const []);
    widget.onChange([...widget.chosen.where((f) => f != fold), fold], widget.any);
  }

  @override
  Widget build(BuildContext context) {
    final p = people;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Up and Down leave the box for what's around it, as a remote needs. The filter panel
        // has no Material of its own, which a text box needs to draw.
        Material(
          type: MaterialType.transparency,
          child: ArrowsLeave(
            child: TextField(
              controller: words,
              style: textStyle(size: TypeSize.fs15),
              cursorColor: Tone.print,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'A director or an actor',
                hintStyle: textStyle(size: TypeSize.fs15, color: Tone.silver),
                border: const OutlineInputBorder(borderSide: BorderSide(color: Tone.controlEdge)),
                enabledBorder: const OutlineInputBorder(
                  borderSide: BorderSide(color: Tone.controlEdge),
                ),
                focusedBorder: const OutlineInputBorder(borderSide: BorderSide(color: Tone.print)),
              ),
              onSubmitted: (_) {
                if (hits.isNotEmpty) pick(hits.first.fold);
              },
            ),
          ),
        ),
        for (final h in hits)
          Tap(
            onTap: () => pick(h.fold),
            label: h.name,
            builder: (_, hover) => Container(
              color: hover ? Tone.controlHover : null,
              padding: const EdgeInsets.symmetric(vertical: Space.s2, horizontal: Space.s2),
              child: Text(
                '${h.name} · ${h.titles} title${h.titles == 1 ? '' : 's'}',
                style: textStyle(size: TypeSize.fs15, height: 1.3),
              ),
            ),
          ),
        if (widget.chosen.isNotEmpty) ...[
          const SizedBox(height: Space.s3),
          Wrap(
            spacing: Space.s2,
            runSpacing: Space.s2,
            children: [
              for (final f in widget.chosen)
                PersonButton(
                  icon: Icons.close,
                  chosen: true,
                  label: p?.nameOf(f) ?? f,
                  onTap: () => widget.onChange([...widget.chosen.where((x) => x != f)], widget.any),
                ),
            ],
          ),
        ],
        if (widget.chosen.length > 1) ...[
          const SizedBox(height: Space.s3),
          Wrap(
            spacing: Space.s2,
            children: [
              PersonButton(
                label: 'All of them',
                chosen: !widget.any,
                onTap: () => widget.onChange(widget.chosen, false),
              ),
              PersonButton(
                label: 'Any of them',
                chosen: widget.any,
                onTap: () => widget.onChange(widget.chosen, true),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

// Coming soon's "New from people you follow": titles of theirs that came since it was last
// opened. Opening it counts as having seen them.
class FromPeopleYouFollow extends StatefulWidget {
  const FromPeopleYouFollow({super.key, required this.router});

  final AppRouter router;

  @override
  State<FromPeopleYouFollow> createState() => _FromPeopleYouFollowState();
}

class _FromPeopleYouFollowState extends State<FromPeopleYouFollow> {
  List<NewFromPerson> fresh = const [];

  @override
  void initState() {
    super.initState();
    final p = people;
    if (p == null || !followedPeople.any) return;
    try {
      fresh = followedPeople.fresh(p);
    } on Object {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) followedPeople.looked(p);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (fresh.isEmpty) return const SizedBox.shrink();
    data.Title? titleOf(String slug) {
      try {
        return app.library.bySlug[slug] ?? app.catalogue.title(slug);
      } on Object {
        return null;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'New from people you follow',
              style: textStyle(size: 22, weight: 600, height: 1.2),
            ),
          ),
          const SizedBox(height: Space.s4),
          Container(height: 1, color: Tone.rule),
          for (final f in fresh)
            for (final slug in f.slugs)
              if (titleOf(slug) case final m? when !m.noSource)
                Tap(
                  onTap: () => widget.router.go(data.hrefOf(m)),
                  label: m.title,
                  builder: (_, hover) => Container(
                    color: hover ? Tone.controlHover : null,
                    padding: const EdgeInsets.symmetric(vertical: Space.s3),
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: Tone.rule)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            m.year == null ? m.title : '${m.title} (${m.year})',
                            style: textStyle(weight: 600, height: 1.3),
                          ),
                        ),
                        Text(
                          f.name,
                          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                        ),
                      ],
                    ),
                  ),
                ),
        ],
      ),
    );
  }
}

// Home's "From directors you like" (people.dart), worked out again only when the titles, the
// store or the catalogue change. Empty without the catalogue's people.
List<data.Title> directorsYouLike() {
  final p = people;
  if (p == null || app.library.bySlug.isEmpty) return const [];
  final key = (app.library.version, app.store.shape, p.db);
  if (key == _likedFor) return _liked;
  _likedFor = key;
  try {
    return _liked = fromDirectorsYouLike(app.store, app.library.bySlug, p);
  } on Object {
    return _liked = const [];
  }
}

(int, int, Object?)? _likedFor;
List<data.Title> _liked = const [];
