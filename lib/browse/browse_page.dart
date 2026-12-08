// One index page per kind (/movies, /series, /anime) plus /all, as src/pages/Browse.jsx. Its
// filters are chosen from the menu in the header.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart';
import '../data/hidden.dart';
import '../data/library.dart';
import '../data/people.dart' show creditSearches, creditsPending;
import '../data/source_checks.dart';
import '../data/view_choice.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/shelves.dart';
import '../home/poster_options.dart';
import '../home/widgets.dart';
import '../shell/header.dart' show SearchChips, phoneBarAction, searchAgain;
import '../shell/requests_page.dart' show AskForSearch;
import '../shell/router.dart';
import 'chosen_filters.dart';
import 'filter_sheet.dart' show bringBackFilters;
import 'person_page.dart' show PeopleRow;
import 'dropdown.dart';
import 'results_view.dart';

const _nouns = {'movies': 'movies', 'series': 'series', 'anime': 'anime titles'};
const _page = 100;
// How many rows each list address had shown, so coming back shows as many again.
final _shownBefore = <String, int>{};

const _empties = {'series': 'No series yet.', 'anime': 'No anime yet.'};

// "52,442 movies, 11,362 series and 1,648 anime titles", leaving out empty kinds.
String _census(Map<String, int> counts) {
  final parts = [
    for (final k in _nouns.keys)
      if ((counts[k] ?? 0) > 0) '${count(counts[k]!)} ${_nouns[k]}',
  ];
  return parts.length > 1
      ? '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}'
      : parts.isEmpty
      ? ''
      : parts.first;
}

// .index-page's heading, its intro, and what's under them. On a phone the bar already names the
// page, so the heading leaves its title out and puts its button in the bar; just the intro is
// left, as one small line, and only if it says something.
// The column a page's own content sits in under its heading: the page's margins and one reading
// width, so Settings, Add-ons and the like line up with each other from page to page.
const pageColumnWidth = 720.0;

class PageColumn extends StatelessWidget {
  const PageColumn({super.key, this.width = pageColumnWidth, required this.child});

  // The column's widest, inside the page's margins: Settings' is narrower.
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: gutter(MediaQuery.sizeOf(context).width)),
    child: Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: child,
      ),
    ),
  );
}

// A page that is one column (Controls, Requests, Downloads): its heading and its column
// together in the middle of a wide window, rather than down the left of it with the rest empty.
class CentredPage extends StatelessWidget {
  const CentredPage({super.key, this.width = pageColumnWidth, required this.child});

  // The column's width, inside the page's margins.
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final side = gutter(MediaQuery.sizeOf(context).width);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width + 2 * side),
        child: child,
      ),
    );
  }
}

class PageHeading extends StatefulWidget {
  const PageHeading({
    super.key,
    required this.title,
    this.intro,
    this.bottom = Space.s8,
    this.action,
    this.phoneTitle = false,
  });

  final String title;
  final Widget? intro;
  final double bottom;
  // A button across from the title, on the other side.
  final Widget? action;
  // Keeps the title on a phone too, for a page the bar doesn't name.
  final bool phoneTitle;

  @override
  State<PageHeading> createState() => _PageHeadingState();
}

class _PageHeadingState extends State<PageHeading> {
  // The button this heading put in a phone's bar.
  Widget? lent;

  bool get phone => phoneLayout(MediaQuery.sizeOf(context));

  // The bar is outside the page, so it hears about the button once the frame is drawn.
  void lend() {
    final action = phone && !widget.phoneTitle ? widget.action : null;
    if (action == lent) return;
    lent = action;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && lent == action) phoneBarAction.value = action;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    lend();
  }

  @override
  void didUpdateWidget(PageHeading old) {
    super.didUpdateWidget(old);
    lend();
  }

  @override
  void dispose() {
    final mine = lent;
    if (mine != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (phoneBarAction.value == mine) phoneBarAction.value = null;
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final intro = widget.intro;
    if (phone && !widget.phoneTitle) {
      final said = intro is! Intro || intro.text.isNotEmpty || intro.action != null;
      if (intro == null || !said) return const SizedBox(height: Space.s3);
      return Padding(
        padding: EdgeInsets.fromLTRB(g, Space.s3, g, min(widget.bottom, Space.s6)),
        child: intro,
      );
    }
    final size = width <= phoneWidth ? 32.0 : 40.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.s8, g, widget.bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                // A heading, for a screen reader to jump between.
                child: Semantics(
                  header: true,
                  child: Text(
                    widget.title,
                    style: textStyle(
                      size: size,
                      weight: 700,
                      height: 1.05,
                    ).copyWith(letterSpacing: size * -0.015),
                  ),
                ),
              ),
              if (widget.action != null) ...[const SizedBox(width: Space.s4), widget.action!],
            ],
          ),
          if (intro != null) ...[
            const SizedBox(height: Space.s8 - Space.s4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 60 * 9.1),
              child: intro,
            ),
          ],
        ],
      ),
    );
  }
}

// The recent searches as buttons along a row, for a TV, whose remote can't reach the list under
// the search box. Choosing one searches for it again.
class RecentSearchRow extends StatelessWidget {
  const RecentSearchRow({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.searches,
    builder: (context, _) {
      final words = app.searches.words;
      if (words.isEmpty) return const SizedBox.shrink();
      final g = gutter(MediaQuery.sizeOf(context).width);
      return Padding(
        padding: EdgeInsets.fromLTRB(g, 0, g, Space.s8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Recent searches',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
            ),
            const SizedBox(height: Space.s3),
            Wrap(
              spacing: Space.s3,
              runSpacing: Space.s3,
              children: [
                for (final w in words) FilterButton(label: w, onTap: () => searchAgain(w, router)),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class Intro extends StatelessWidget {
  const Intro(this.text, {super.key, this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    // A phone's intro is a small line under the bar.
    final size = phoneLayout(MediaQuery.sizeOf(context)) ? TypeSize.fs15 : TypeSize.fs17;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          text.isEmpty ? '' : '$text ',
          style: textStyle(size: size, color: Tone.silver),
        ),
        if (action != null)
          Tap(
            onTap: onAction,
            builder: (_, hover) => Text(
              action!,
              style: textStyle(size: size, weight: 500).copyWith(
                decoration: TextDecoration.underline,
                decorationColor: hover ? Tone.print : Tone.ruleStrong,
              ),
            ),
          ),
      ],
    );
  }
}

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.kind, required this.router});

  final String kind;
  final AppRouter router;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  (String, int)? _hiddenFor;
  // Titles with no source this list would offer if they had one (hiddenOffered).
  List<data.Title> hiddenNear = const [];
  // A page's opening shelves, kept once read, and the catalogue they were read from. A newer
  // catalogue taking over empties them.
  static final _openings = <String, data.Opening>{};
  static (int, int) _openingsFrom = (0, 0);
  bool failed = false;

  @override
  void initState() {
    super.initState();
    app.library.addListener(refresh);
    creditSearches.addListener(refresh);
    app.store.addListener(refresh);
    // Movies, Series or Anime opened with no filters of their own: the ones chosen there last.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.kind != 'all') bringBackFilters(widget.router);
    });
  }

  @override
  void dispose() {
    app.library.removeListener(refresh);
    creditSearches.removeListener(refresh);
    app.store.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // What an empty search may have meant, worked out once for each search.
  String? meant(String q, List<data.Title> rows) {
    final key = (q, app.library.version);
    if (key == _meantFor) return _meant;
    _meantFor = key;
    return _meant = didYouMean(q, rows);
  }

  String? _meant;
  (String, int)? _meantFor;

  // The catalogue asked for once at a time, not again at each redraw while it's read.
  Future<void>? asking;

  void loadIndex() {
    if (!mounted || asking != null) return;
    if (failed) setState(() => failed = false);
    final now = app.library.load(app.store.region);
    asking = now;
    unawaited(
      now
          .catchError((Object _) {
            if (mounted) setState(() => failed = true);
          })
          .whenComplete(() {
            if (identical(asking, now)) asking = null;
          }),
    );
  }

  // Nothing found isn't kept, so the next visit asks again.
  data.Opening? openingFor(String kind) {
    // Read again for a newer catalogue, or a change to the titles with no source.
    final from = (app.catalogueChanged.value, HiddenTitles.shared.generation);
    if (_openingsFrom != from) {
      _openings.clear();
      _openingsFrom = from;
    }
    final key = '${app.store.region}-$kind';
    final kept = _openings[key];
    if (kept != null) return kept;
    final read = app.catalogue.opening(kind, app.store.region);
    if (read != null) _openings[key] = read;
    return read;
  }

  Widget box(Widget child) => SliverToBoxAdapter(child: child);

  // A phone's search page starts with the type chips, under its bar.
  @override
  Widget build(BuildContext context) =>
      phoneLayout(MediaQuery.sizeOf(context)) && widget.kind == 'all'
      ? SliverMainAxisGroup(
          slivers: [
            box(
              Padding(
                padding: EdgeInsets.only(left: gutter(MediaQuery.sizeOf(context).width)),
                child: SearchChips(router: widget.router),
              ),
            ),
            listing(context),
          ],
        )
      : listing(context);

  Widget listing(BuildContext context) {
    final router = widget.router;
    final params = router.here.queryParameters;
    final region = app.store.region;
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    // On All, one type chosen alone makes the page that kind's: a phone's chips open search
    // that way, and it shows what the kind's own page would.
    final kind = kindOf(widget.kind, params);
    final label = kindLabels[kind] ?? 'All titles';
    final q = params['q'] ?? '';
    final opens = params.isEmpty || (phone && widget.kind == 'all' && opensKind(params));
    final opening = opens ? openingFor(kind) : null;
    // This page's address with more chosen, keeping the type that makes it this kind.
    String href(Map<String, String> more) => widget.kind == kind
        ? Uri(path: '/$kind', queryParameters: more).toString()
        : Uri(path: '/all', queryParameters: {'type': kindTypes[kind]!, ...more}).toString();

    if (opening != null && opening.shelves.isNotEmpty) {
      // Movies opens with the franchise folders, above the genres.
      final folders = kind == 'movies'
          ? app.catalogue.folderCards(region, limit: 30)
          : const <data.Title>[];
      final shelves = [
        if (folders.length >= 3)
          data.Shelf(title: 'Franchises', href: '/franchises', id: 'franchises', rows: folders),
        for (final s in opening.shelves)
          data.Shelf(
            title: genreLabel(s.title),
            href: href({'genre': slugOf(s.title)}),
            rows: s.rows,
          ),
      ];
      return box(
        MovingShelves(
          key: ValueKey('$region-$kind'),
          router: router,
          shelves: shelves,
          head: PageHeading(
            title: label,
            bottom: Space.s12 + Space.s8,
            intro: Intro(
              kind == 'all'
                  ? '${_census(opening.counts)}.'
                  : '${count(opening.counts[kind] ?? 0)} ${_nouns[kind]}.',
              action: 'Full list',
              onAction: () => router.go(href({'list': '1'})),
            ),
          ),
        ),
      );
    }

    final heading = q.isNotEmpty ? '${kind == 'all' ? 'Results' : label} for "$q"' : label;
    final rows = app.library.rows;
    if (rows == null) {
      if (!failed && asking == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => loadIndex());
      }
      // While the catalogue is read: rows shaped like the ones coming, so nothing jumps when
      // they arrive.
      return SliverMainAxisGroup(
        slivers: [
          box(
            PageHeading(
              title: heading,
              intro: failed
                  ? Intro('The catalogue couldn’t load.', action: 'Try again', onAction: loadIndex)
                  : null,
            ),
          ),
          if (!failed) const PlaceholderRows(),
        ],
      );
    }

    final view = browse(widget.kind, params, app.store, rows, app.library.version);
    final address = '${widget.kind}?$params';
    // Hidden titles this list would offer are asked about again when due (data/source_checks.dart).
    if ((address, app.library.version) != _hiddenFor) {
      _hiddenFor = (address, app.library.version);
      hiddenNear = hiddenOffered(widget.kind, view, app.store, app.library.hidden);
      SourceChecks.shared.hiddenNear([for (final m in hiddenNear) m.slug]);
    }
    final shown = _shownBefore[address] ?? _page;
    // A phone's chip is the type filter, lit in the bar, so it isn't counted as one here.
    final chip = phone && widget.kind == 'all' ? view.active['type']!.length : 0;
    final filtered = view.chosen > chip || view.sort != defaultSort;
    String intro = '';
    // Out of the chip's kind, not every title.
    final outOf = chip > 0
        ? view.found.where((m) => view.active['type']!.contains(m.type)).length
        : view.found.length;
    if (filtered) {
      // How many; what's chosen shows under it as chips, each with an x, and Clear all. Nothing
      // left out isn't "N of N".
      intro = view.results.length == outOf
          ? '${count(outOf)} ${_nouns[kind] ?? 'titles'}.'
          : '${count(view.results.length)} of ${count(outOf)}.';
    } else if (q.isNotEmpty) {
      intro = view.results.isEmpty
          ? ''
          : phone
          ? '${count(view.results.length)} found.'
          : '${count(view.found.length)} found, popular in ${regionName(region)} first.';
    } else if (view.pool.isNotEmpty && kind == 'all') {
      intro =
          '${_census({for (final k in kindTypes.keys) k: view.pool.where((m) => m.type == kindTypes[k]).length})}.';
    } else if (view.pool.isNotEmpty) {
      // With a phone's chip on, the pool is every title; the chip's kind is what's counted.
      intro = '${count(chip > 0 ? view.results.length : view.pool.length)} ${_nouns[kind]}.';
    }

    final empty = view.pool.isEmpty && _empties.containsKey(kind)
        ? _empties[kind]!
        : filtered
        ? 'Nothing matches these filters.'
        : q.isNotEmpty
        ? 'Nothing matches “$q”. Try a title, a director or a year.'
        : 'Nothing here yet.';

    final g = gutter(MediaQuery.sizeOf(context).width);
    final list = view.results.take(shown).toList();
    final more = view.results.length > shown;
    // A search that found nothing, once the titles found through people are in too.
    final nothing = q.isNotEmpty && view.results.isEmpty && !filtered && !creditsPending(q);
    // A phone's List or Posters is one small button at the end of the line under the bar, not a
    // row of its own above the results.
    final introLine = intro.isEmpty && !filtered ? null : Intro(intro);
    final toggle = phone && list.isNotEmpty;
    return SliverMainAxisGroup(
      slivers: [
        box(
          PageHeading(
            title: heading,
            intro: toggle
                ? Row(
                    children: [
                      Expanded(child: introLine ?? const SizedBox.shrink()),
                      const SizedBox(width: Space.s3),
                      const ViewToggle(),
                    ],
                  )
                : introLine,
          ),
        ),
        // What the filters have chosen, each with an x, and Clear all.
        box(ChosenFilters(router: router, kind: widget.kind, view: view)),
        // People whose names answer the search, before the titles (person_page.dart).
        if (q.isNotEmpty) box(PeopleRow(words: q, router: router)),
        // A TV's search page offers its recent searches where the remote reaches them.
        if (onTv && widget.kind == 'all' && q.isEmpty && !filtered)
          box(RecentSearchRow(router: router)),
        IndexSliver(
          movies: list,
          kind: kind,
          empty: empty,
          router: router,
          why: view.why,
          switchable: !toggle,
        ),
        // A search that found titles only with nothing to play: said so, rather than offered as
        // not in Watcher (they're asked about again when due, data/source_checks.dart).
        if (nothing && hiddenNear.isNotEmpty)
          box(
            Padding(
              padding: EdgeInsets.fromLTRB(g, 0, g, Space.s8),
              child: Intro(
                '${hiddenNear.first.title}${hiddenNear.length > 1 ? ' and others are' : ' is'} '
                'in Watcher, with nothing to play from right now. Watcher looks again soon.',
              ),
            ),
          ),
        // A search that found nothing: the title it may have meant, a few letters off.
        if (nothing && hiddenNear.isEmpty)
          if (meant(q, rows) case final name?)
            box(
              Padding(
                padding: EdgeInsets.fromLTRB(g, 0, g, Space.s6),
                child: Intro(
                  'Did you mean $name?',
                  action: 'Search for it',
                  onAction: () => searchAgain(name, router),
                ),
              ),
            ),
        // A search that found nothing: ask for it (requests_page.dart).
        if (nothing && hiddenNear.isEmpty)
          box(
            Padding(
              padding: EdgeInsets.symmetric(horizontal: g),
              child: AskForSearch(
                words: q,
                kind: const {'movies': 'movie', 'series': 'series'}[widget.kind],
              ),
            ),
          ),
        SliverToBoxAdapter(
          // A phone keeps no empty footer above its tabs.
          child: Padding(
            padding: phone
                ? EdgeInsets.fromLTRB(g, more ? Space.s6 : 0, g, more ? Space.s6 : 0)
                : EdgeInsets.fromLTRB(g, Space.s8, g, Space.s24),
            child: more
                ? Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: Space.s4,
                    runSpacing: Space.s3,
                    children: [
                      Text(
                        'Showing ${count(shown)} of ${count(view.results.length)}',
                        style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                      ),
                      FilterButton(
                        label: 'Show more',
                        onTap: () => setState(() => _shownBefore[address] = shown + _page * 2),
                      ),
                    ],
                  )
                : null,
          ),
        ),
      ],
    );
  }
}

const _columns = {
  'movies': ('Director', 'Minutes'),
  'series': ('Starring', 'Episodes'),
  'anime': ('Director or star', 'Length'),
  'all': ('Director or star', 'Length'),
};

// The typographic index used on Movies, Series, Anime, All and My list. Column names follow the
// kind: films have directors and minutes, series have stars and episodes, and a mix names both.
// Grey shapes the size of the index's rows, for the moment before they're there. Still, with no
// shimmer: they're there only briefly, and stillness reads as calm rather than busy.
class PlaceholderRows extends StatelessWidget {
  const PlaceholderRows({super.key, this.count = 12});

  final int count;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(color: Tone.surface2, borderRadius: BorderRadius.circular(3)),
    );
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: g),
      sliver: SliverList.builder(
        itemCount: count,
        itemBuilder: (_, i) => Semantics(
          label: i == 0 ? 'Loading' : null,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: Space.s3),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: Tone.rule)),
            ),
            child: Row(
              children: [
                bar(44, 66),
                const SizedBox(width: Space.s5),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Names of different lengths, as real ones are.
                      FractionallySizedBox(
                        widthFactor: [0.6, 0.4, 0.75, 0.5][i % 4],
                        child: bar(0, 14),
                      ),
                      if (phone) ...[const SizedBox(height: Space.s2), bar(90, 12)],
                    ],
                  ),
                ),
                if (!phone) ...[
                  const SizedBox(width: Space.s5),
                  bar(140, 12),
                  const SizedBox(width: Space.s5),
                  bar(48, 12),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class IndexSliver extends StatelessWidget {
  const IndexSliver({
    super.key,
    required this.movies,
    required this.empty,
    required this.router,
    this.kind = 'all',
    this.place = 'results',
    this.switchable = true,
    this.why = const {},
  });

  final List<data.Title> movies;
  final String kind;
  final String empty;
  final AppRouter router;
  // Why a search found each title through someone, for its row to say (Browsed.why); only a
  // search's own list has any.
  final Map<String, String> why;
  // Which remembered choice of rows or posters this list follows (results_view.dart), and
  // whether it shows the switch itself (a page with two lists shows it once).
  final String place;
  final bool switchable;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.views,
    builder: (context, _) {
      final list = rows(context);
      if (!switchable || movies.isEmpty) return list;
      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                gutter(MediaQuery.sizeOf(context).width),
                0,
                gutter(MediaQuery.sizeOf(context).width),
                Space.s4,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: ViewSwitch(place: place),
              ),
            ),
          ),
          list,
        ],
      );
    },
  );

  Widget rows(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final phone = width <= phoneWidth;
    if (movies.isNotEmpty && app.views.of(place) == ResultsView.posters) {
      return PosterGrid(movies: movies, kind: kind, router: router, why: why);
    }
    if (movies.isEmpty) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(g, Space.s10, g, Space.s10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 52 * 9.1),
            child: Text(empty, style: textStyle(color: Tone.silver)),
          ),
        ),
      );
    }
    final (credit, length) = _columns[kind] ?? _columns['all']!;
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: g),
      sliver: SliverList.builder(
        itemCount: movies.length + 1,
        itemBuilder: (_, i) {
          if (i == 0) return _Head(credit: credit, length: length, phone: phone);
          final m = movies[i - 1];
          return IndexRow(
            key: ValueKey(m.slug),
            movie: m,
            kind: kind,
            phone: phone,
            why: why[m.slug],
            onTap: () => router.go(data.hrefOf(m)),
          );
        },
      ),
    );
  }
}

class _Head extends StatelessWidget {
  const _Head({required this.credit, required this.length, required this.phone});

  final String credit, length;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    if (phone) return Container(height: 1, color: Tone.rule);
    final style = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.6);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border.symmetric(horizontal: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 44 + Space.s5),
          Expanded(flex: 5, child: Text('Title', style: style)),
          const SizedBox(width: Space.s5),
          Expanded(flex: 3, child: Text(credit, style: style)),
          const SizedBox(width: Space.s5),
          SizedBox(
            width: 64,
            child: Text('Year', style: style, textAlign: TextAlign.right),
          ),
          const SizedBox(width: Space.s5),
          SizedBox(
            width: 84,
            child: Text(length, style: style, textAlign: TextAlign.right),
          ),
        ],
      ),
    );
  }
}

const _typeLabel = {'series': 'Series', 'anime': 'Anime'};

class IndexRow extends StatelessWidget {
  const IndexRow({
    super.key,
    required this.movie,
    required this.kind,
    required this.phone,
    required this.onTap,
    this.why,
  });

  final data.Title movie;
  final String kind;
  final bool phone;
  final VoidCallback onTap;
  // Why a search found it through someone ("with Michael Caine"), said in place of its names.
  final String? why;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    // About to be shown: checked for a source if it's due (data/source_checks.dart).
    SourceChecks.shared.seen(m.slug);
    final names = why ?? creditOrPlace(m);
    return Tap(
      onTap: onTap,
      onHold: () => showPosterOptions(context, m),
      ring: 0,
      builder: (_, hover) {
        final title = Text.rich(
          TextSpan(
            text: m.title,
            style: textStyle(weight: 600).copyWith(
              decoration: hover ? TextDecoration.underline : TextDecoration.none,
              decorationColor: Tone.print,
            ),
            children: [
              if (kind == 'all' && _typeLabel.containsKey(m.type))
                TextSpan(
                  text: '   ${_typeLabel[m.type]}',
                  style: textStyle(size: TypeSize.fs13, color: Tone.silver),
                ),
            ],
          ),
        );
        final year = Text(
          m.year == null ? '' : '${m.year}',
          textAlign: TextAlign.right,
          style: textStyle(color: Tone.silver),
        );
        final length = textStyle(size: phone ? TypeSize.fs15 : TypeSize.fs17, color: Tone.silver);
        return Container(
          padding: const EdgeInsets.symmetric(vertical: Space.s3),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Tone.rule)),
          ),
          // A phone stacks the row, so a narrow screen or large text doesn't squeeze the names
          // into a column one word wide.
          child: phone
              ? Row(
                  children: [
                    _Thumb(movie: m),
                    const SizedBox(width: Space.s4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          title,
                          if (names.isNotEmpty)
                            Text(
                              names,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                            ),
                          Text(
                            [
                              if (m.year != null) '${m.year}',
                              if (m.extent.isNotEmpty) m.extent,
                            ].join(', '),
                            style: length,
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : Row(
                  children: [
                    _Thumb(movie: m),
                    const SizedBox(width: Space.s5),
                    Expanded(flex: 5, child: title),
                    const SizedBox(width: Space.s5),
                    Expanded(
                      flex: 3,
                      child: Text(names, style: textStyle(color: Tone.silver)),
                    ),
                    const SizedBox(width: Space.s5),
                    SizedBox(width: 64, child: year),
                    const SizedBox(width: Space.s5),
                    SizedBox(
                      width: 84,
                      child: Text(m.extent, textAlign: TextAlign.right, style: length),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.movie});

  final data.Title movie;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 44,
    child: movie.poster != null
        ? Picture(url: data.posterUrl(movie.poster!, 92), aspect: 2 / 3)
        : ThumbTitle(movie: movie),
  );
}
