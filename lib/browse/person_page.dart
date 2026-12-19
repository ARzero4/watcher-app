// A person's page (/person/<folded name>): everything of theirs in Watcher, as director, creator,
// writer or cast, with their roles and Movies or Series to narrow it, the usual sorts, how many
// have been watched, and Play for the next one not seen. Also the small pieces that lead here: the
// names on a title page, "More from", the People row in search and the People box in the filter
// panel. All of it hides when the catalogue has no people table.
import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show releaseOf;
import '../data/filters.dart' show Option;
import '../data/hidden.dart' show HiddenTitles;
import '../data/people.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show CardShelf, PosterCard, ShelfHeading, shelfHeadGap;
import '../home/poster_options.dart' show playHrefOf;
import '../shell/router.dart';
import 'browse_page.dart';
import 'dropdown.dart';
import '../design/chip_row.dart';
import 'list_toolbar.dart' show viewTool;

String personHref(String fold) => '/person/${Uri.encodeComponent(fold)}';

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
  // The catalogue couldn't be read: the page says so, with Try again, as Browse does.
  bool failed = false;

  @override
  void initState() {
    super.initState();
    app.library.addListener(redraw);
    // A title watched or marked changes "N watched" and what Play offers.
    app.store.addListener(redraw);
    if (app.library.rows == null) load();
  }

  void load() {
    if (failed) setState(() => failed = false);
    unawaited(
      app.library.load(app.store.region).catchError((Object _) {
        if (mounted) setState(() => failed = true);
      }),
    );
  }

  @override
  void dispose() {
    app.library.removeListener(redraw);
    app.store.removeListener(redraw);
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
    final kinds = {for (final m in all) m.series};
    return SliverMainAxisGroup(
      slivers: [
        box(
          PageHeading(
            title: name,
            phoneTitle: true,
            bottom: Space.s6,
            intro: rows.isEmpty && failed
                ? Intro(
                    '$offered title${offered == 1 ? '' : 's'}. The catalogue couldn’t load.',
                    action: 'Try again',
                    onAction: load,
                  )
                : Intro(
                    [
                      '$offered title${offered == 1 ? '' : 's'}',
                      if (rows.isNotEmpty) '$seen watched',
                    ].join(' · '),
                  ),
            // A film plays; a series plays where it was left, or, not started, opens on its
            // episodes, and says so.
            beside: next == null
                ? null
                : switch (playHrefOf(next)) {
                    final href? => RoundPlay(
                      label: 'Play ${next.title}',
                      onTap: () => widget.router.go(href),
                    ),
                    null => RoundPlay(
                      label: 'Choose an episode of ${next.title}',
                      onTap: () => widget.router.go(data.hrefOf(next)),
                    ),
                  },
          ),
        ),
        box(
          PersonToolbar(
            roles: present,
            role: role,
            onRole: (r) => setState(() => role = r),
            both: kinds.length > 1,
            type: type,
            onType: (t) => setState(() => type = t),
            sort: sort,
            onSort: (s) => setState(() => sort = s),
            view: viewTool(context),
          ),
        ),
        box(const SizedBox(height: Space.s6)),
        if (rows.isEmpty)
          failed ? box(const SizedBox.shrink()) : const PlaceholderRows()
        else
          IndexSliver(
            movies: list,
            empty: 'Nothing of theirs with these choices.',
            router: widget.router,
            // On the row of choices above.
            switchable: false,
          ),
        box(const SizedBox(height: Space.s24)),
      ],
    );
  }
}

// Play beside a person's name: round and filled, what it plays read out, and shown on a
// computer when pointed at (a TV and touch have nothing that hovers).
class RoundPlay extends StatelessWidget {
  const RoundPlay({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Its own stop for a screen reader, not merged into the heading beside it.
    final button = Tap(
      onTap: onTap,
      label: label,
      builder: (_, hover) => Container(
        width: controlHeight,
        height: controlHeight,
        decoration: BoxDecoration(shape: BoxShape.circle, color: hover ? Tone.logoEye : Tone.print),
        child: Icon(Icons.play_arrow, size: onTv ? 28 : 24, color: Tone.onSelected),
      ),
    );
    if (onTv || touchOf(context)) return Semantics(container: true, child: button);
    return Semantics(
      container: true,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        waitDuration: const Duration(milliseconds: 400),
        child: button,
      ),
    );
  }
}

// A person's one row of choices, as a list's toolbar (list_toolbar.dart): their roles | All,
// Movies or Series, as chips, then Sort and List or Posters at the right, all as high as each
// other. Roles show only when they have two or more, the kinds only when they have both. On a
// phone the chips scroll, the page's margin inside the row, and Sort and the view are icons, kept
// at the right.
class PersonToolbar extends StatelessWidget {
  const PersonToolbar({
    super.key,
    required this.roles,
    required this.role,
    required this.onRole,
    required this.both,
    required this.type,
    required this.onType,
    required this.sort,
    required this.onSort,
    this.view,
  });

  // List or Posters, after Sort.
  final Widget? view;
  // The roles of theirs there are titles for, in people.dart's order.
  final List<String> roles;
  // Both movies and series.
  final bool both;
  final String role, type, sort;
  final ValueChanged<String> onRole, onType, onSort;

  static const _kinds = [('', 'All'), ('movie', 'Movies'), ('series', 'Series')];
  // Room above and below the chips for the focus ring, which the row would cut.
  static const ring = 3.0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    final g = gutter(size.width);
    final byRole = roles.length > 1;
    final chips = [
      if (byRole)
        for (final r in ['', ...roles])
          ListChip(
            label: r.isEmpty ? 'All roles' : roleLabels[r] ?? r,
            on: role == r,
            onTap: () => onRole(r),
          ),
      if (byRole && both) const ChipDivider(),
      if (both)
        for (final (value, label) in _kinds)
          ListChip(label: label, on: type == value, onTap: () => onType(value)),
    ];
    final sortBox = Dropdown(
      label: 'Sort by',
      // Over the page, so nothing under it moves as it opens.
      floating: true,
      icon: phone ? Icons.sort : null,
      panelWidth: dropdownWidth(context, 230),
      options: [for (final e in _sorts.entries) Option(e.key, e.value, -1)],
      chosen: [sort],
      onToggle: onSort,
    );
    return SizedBox(
      height: controlHeight + 2 * ring,
      child: Row(
        children: [
          if (!phone) SizedBox(width: g),
          Expanded(
            child: chips.isEmpty
                ? const SizedBox.shrink()
                // One group, so the keyboard goes through every chip, those scrolled out of
                // sight past Sort too, before Sort.
                : FocusTraversalGroup(
                    child: ChipRow(
                      padding: EdgeInsets.fromLTRB(phone ? g : 0, ring, phone ? Space.s2 : 0, ring),
                      children: chips,
                    ),
                  ),
          ),
          SizedBox(width: phone ? Space.s2 : Space.s4),
          if (phone) sortBox else SizedBox(width: dropdownWidth(context, 200), child: sortBox),
          if (view case final view?) ...[SizedBox(width: phone ? Space.s2 : Space.s3), view],
          SizedBox(width: g),
        ],
      ),
    );
  }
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
    this.spoken,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary, chosen;
  // What a screen reader hears, when the label alone doesn't say what a press does ("Remove
  // Christopher Nolan" for a chosen person's chip).
  final String? spoken;

  @override
  Widget build(BuildContext context) {
    final lit = primary || chosen;
    return Tap(
      onTap: onTap,
      label: spoken ?? label,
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
    this.after,
  });

  final String name, fold;
  final String? part;
  // Plain text after it, in the same run of text (a list's comma), so a long credit wraps as one.
  final String? after;
  // The title the name is shown on, which doesn't count as something of theirs to offer.
  final String? except;
  // The name's style; a small one by default.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final base = style ?? textStyle(size: TypeSize.fs15, weight: 500, height: 1.4);
    final plain = base.copyWith(fontWeight: FontWeight.w400);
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
            if (after case final after?) TextSpan(text: after, style: plain),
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
            if (after case final after?) TextSpan(text: after, style: plain),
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

// Tells personHasTitles about every name on [slug]'s page at once, from one read of a few of
// each one's other titles; a name whose few are all without a source is left to be asked alone.
void knowLinksOf(String slug) {
  final p = people;
  if (p == null) return;
  final key = (p.db, HiddenTitles.shared.generation);
  if (key != _linkableFor) {
    _linkable.clear();
    _linkableFor = key;
  }
  try {
    final catalogue = app.catalogue;
    final credits = p.creditsOf(slug);
    if (credits.every((c) => _linkable.containsKey('${c.fold}|$slug'))) return;
    final others = p.othersOf(slug);
    for (final c in credits) {
      final theirs = others[c.fold] ?? const <String>[];
      final has = theirs.any((s) => !catalogue.noSource(s));
      // Fewer than asked for: that's all of them, so none at all is a no too.
      if (has || theirs.length < 8) _linkable['${c.fold}|$slug'] = has;
    }
  } on Object {
    // Asked a name at a time.
  }
}

// Whether a title page shows its people as links (and so not as plain text in its facts).
bool hasCredits(String slug) {
  try {
    final has = people?.creditsOf(slug).isNotEmpty ?? false;
    if (has) knowLinksOf(slug);
    return has;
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
// the parts they play, a comma between them. Each credit is one run of text, its comma in it, so
// a long "Name as Character" wraps onto a second line inside the column rather than running out.
Widget creditLinks(List<Credit> list, {String? except}) => Wrap(
  spacing: Space.s1,
  runSpacing: Space.s1,
  children: [
    for (final (i, c) in list.indexed)
      PersonLink(
        name: c.name,
        fold: c.fold,
        part: c.part,
        except: except,
        after: i < list.length - 1 ? ',' : null,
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

  // The last title's answer, kept while the catalogue, its order and the titles with no source
  // stay the same: the page builds this again as the store changes.
  static (Object, String, int, int)? _for;
  static (String, List<data.Title>)? _found;

  (String, List<data.Title>)? find(People p) {
    final key = (p.db, movie.slug, app.library.version, HiddenTitles.shared.generation);
    if (key == _for) return _found;
    final List<Credit> credits;
    try {
      credits = p.creditsOf(movie.slug);
    } on Object {
      return null;
    }
    _for = key;
    final who =
        credits.where((c) => c.role == 'director').firstOrNull ??
        credits.where((c) => c.role == 'creator').firstOrNull ??
        (movie.series ? credits.where((c) => c.role == 'cast').firstOrNull : null);
    if (who == null) return _found = null;
    final theirs = [
      for (final slug in p.slugsOf(who.fold))
        if (slug != movie.slug) ?app.library.shownBySlug(slug),
    ]..sort((a, b) => a.rank.compareTo(b.rank));
    if (theirs.length < 3) return _found = null;
    return _found = (who.name, theirs.take(20).toList());
  }

  @override
  Widget build(BuildContext context) {
    final p = people;
    final rows = app.library.bySlug;
    if (p == null || rows.isEmpty) return const SizedBox.shrink();
    final found = find(p);
    if (found == null) return const SizedBox.shrink();
    final (name, movies) = found;
    final title = 'More from $name';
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
  const PeopleRow({super.key, required this.words, required this.router, this.found});

  final String words;
  final AppRouter router;
  // The people to show, in place of looking (tests).
  @visibleForTesting
  final List<PersonHit>? found;

  @override
  State<PeopleRow> createState() => _PeopleRowState();
}

class _PeopleRowState extends State<PeopleRow> {
  late List<PersonHit> hits = widget.found ?? const [];
  String? asked;
  Timer? soon;

  @override
  void initState() {
    super.initState();
    if (widget.found == null) look();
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
      padding: const EdgeInsets.only(bottom: Space.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g),
            child: Text(
              'People',
              style: textStyle(size: TypeSize.fs15, weight: 600, color: Tone.silver),
            ),
          ),
          const SizedBox(height: Space.s3),
          // One line that scrolls sideways, the page's margin inside it, so the titles stay in
          // sight under it however many people match.
          ChipRow(
            padding: EdgeInsets.symmetric(horizontal: g, vertical: 3),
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

  // What was looked for last: a move of the cursor, or a selection, tells the box's listeners
  // too, and mustn't start the look again.
  String looked = '';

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
    final typed = words.text;
    if (typed == looked) return;
    looked = typed;
    soon?.cancel();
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
    // The suggestion picked goes, and the focus to what's near it rather than the panel's top.
    focusNearOnceGone();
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
            // On a TV the keyboard waits for OK, so the remote can move past the box.
            child: OkToType(
              builder: (focus, readOnly) => TextField(
                focusNode: focus,
                readOnly: readOnly,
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
                  focusedBorder: const OutlineInputBorder(
                    borderSide: BorderSide(color: Tone.print),
                  ),
                ),
                onSubmitted: (_) {
                  if (hits.isNotEmpty) pick(hits.first.fold);
                },
              ),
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
                  spoken: 'Remove ${p?.nameOf(f) ?? f}',
                  onTap: () {
                    focusNearOnceGone();
                    widget.onChange([...widget.chosen.where((x) => x != f)], widget.any);
                  },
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
