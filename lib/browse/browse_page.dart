// One index page per kind (/movies, /series, /anime) plus /all, as src/pages/Browse.jsx. Its
// filters are chosen from the menu in the header.
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart';
import '../data/library.dart';
import '../data/names.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/shelves.dart';
import '../home/widgets.dart';
import '../shell/router.dart';
import 'dropdown.dart';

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

// .index-page's heading, its intro, and what's under them.
class PageHeading extends StatelessWidget {
  const PageHeading({super.key, required this.title, this.intro, this.bottom = Space.s8});

  final String title;
  final Widget? intro;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final size = width <= phoneWidth ? 32.0 : 40.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.s8, g, bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: textStyle(
              size: size,
              weight: 700,
              height: 1.05,
            ).copyWith(letterSpacing: size * -0.015),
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

class Intro extends StatelessWidget {
  const Intro(this.text, {super.key, this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(text.isEmpty ? '' : '$text ', style: textStyle(color: Tone.silver)),
      if (action != null)
        Tap(
          onTap: onAction,
          builder: (_, hover) => Text(
            action!,
            style: textStyle(weight: 500).copyWith(
              decoration: TextDecoration.underline,
              decorationColor: hover ? Tone.print : Tone.ruleStrong,
            ),
          ),
        ),
    ],
  );
}

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.kind, required this.router});

  final String kind;
  final AppRouter router;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  // A page's opening shelves, kept once read.
  static final _openings = <String, data.Opening?>{};
  bool failed = false;

  @override
  void initState() {
    super.initState();
    app.library.addListener(refresh);
    app.store.addListener(refresh);
  }

  @override
  void dispose() {
    app.library.removeListener(refresh);
    app.store.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  void loadIndex() {
    setState(() => failed = false);
    app.library.load(app.store.region).catchError((Object _) {
      if (mounted) setState(() => failed = true);
    });
  }

  data.Opening? openingFor(String key) => _openings.putIfAbsent(key, () {
    return app.catalogue.opening(widget.kind, app.store.region);
  });

  Widget box(Widget child) => SliverToBoxAdapter(child: child);

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind, router = widget.router;
    final params = router.here.queryParameters;
    final region = app.store.region;
    final label = kindLabels[kind] ?? 'All titles';
    final q = params['q'] ?? '';
    final opens = params.isEmpty;
    final opening = opens ? openingFor('$region-$kind') : null;

    if (opening != null && opening.shelves.isNotEmpty) {
      final shelves = [
        for (final s in opening.shelves)
          data.Shelf(
            title: genreLabel(s.title),
            href: '/$kind?genre=${slugOf(s.title)}',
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
              onAction: () => router.go('/$kind?list=1'),
            ),
          ),
        ),
      );
    }

    final heading = q.isNotEmpty
        ? '${kind == 'all' ? 'Results' : label} for "$q"'
        : kind == 'movies' && programmes.containsKey(params['programme'])
        ? programmes[params['programme']]!.$1
        : label;
    final rows = app.library.rows;
    if (rows == null) {
      if (!failed) {
        WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? loadIndex() : null);
      }
      return box(
        PageHeading(
          title: heading,
          intro: failed
              ? Intro('The catalogue couldn’t load.', action: 'Try again', onAction: loadIndex)
              : const Intro('Loading the catalogue…'),
        ),
      );
    }

    final view = browse(kind, params, app.store, rows, app.library.version);
    final address = '$kind?$params';
    final shown = _shownBefore[address] ?? _page;
    void clear() => router.go(filterHref(kind, params, noFilters(), defaultSort), replace: true);

    String intro = '';
    if (view.filtered) {
      intro =
          '${count(view.results.length)} of ${count(view.found.length)}. ${describe(view.active, view.sort, view.found)}';
    } else if (q.isNotEmpty) {
      intro = view.found.isEmpty
          ? ''
          : '${count(view.found.length)} found, popular in ${regionName(region)} first.';
    } else if (view.programme.isNotEmpty) {
      intro = programmes[view.programme]!.$2;
    } else if (view.pool.isNotEmpty && kind == 'all') {
      intro =
          '${_census({for (final k in kindTypes.keys) k: view.pool.where((m) => m.type == kindTypes[k]).length})}.';
    } else if (view.pool.isNotEmpty) {
      intro = '${count(view.pool.length)} ${_nouns[kind]}.';
    }

    final empty = view.pool.isEmpty && _empties.containsKey(kind)
        ? _empties[kind]!
        : view.filtered
        ? 'Nothing matches these filters.'
        : q.isNotEmpty
        ? 'Nothing matches "$q". Try a title, a director or a year.'
        : 'Nothing in this programme yet.';

    final g = gutter(MediaQuery.sizeOf(context).width);
    final list = view.results.take(shown).toList();
    return SliverMainAxisGroup(
      slivers: [
        box(
          PageHeading(
            title: heading,
            intro: intro.isEmpty && !view.filtered
                ? null
                : Intro(intro, action: view.filtered ? 'Clear filters' : null, onAction: clear),
          ),
        ),
        IndexSliver(movies: list, kind: kind, empty: empty, router: router),
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(g, Space.s8, g, Space.s24),
            child: view.results.length > shown
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
class IndexSliver extends StatelessWidget {
  const IndexSliver({
    super.key,
    required this.movies,
    required this.empty,
    required this.router,
    this.kind = 'all',
  });

  final List<data.Title> movies;
  final String kind;
  final String empty;
  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final phone = width <= phoneWidth;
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
            onTap: () => router.go('/title/${m.slug}'),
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
  });

  final data.Title movie;
  final String kind;
  final bool phone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final names = (m.director.isNotEmpty ? m.director : m.cast).join(', ');
    return Tap(
      onTap: onTap,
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
          child: phone
              ? Row(
                  children: [
                    _Thumb(movie: m),
                    const SizedBox(width: Space.s5),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          title,
                          if (names.isNotEmpty)
                            Text(
                              names,
                              style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: Space.s5),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        year,
                        Text(m.extent, style: length),
                      ],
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
