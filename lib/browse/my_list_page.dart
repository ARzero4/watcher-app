// My list, as src/pages/MyList.jsx: folders, then titles, with ways to sort and narrow it, rows or
// posters, and a Select mode to remove, mark as watched or download several at once (with Undo
// after removing).
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show Option;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveChosen;
import '../home/widgets.dart' show ThumbTitle;
import '../shell/router.dart';
import 'browse_page.dart';
import 'dropdown.dart';
import 'results_view.dart';

enum _Sort { added, title, year, notStarted, recent }

const _sorts = {
  _Sort.added: 'Recently added',
  _Sort.title: 'Title, A to Z',
  _Sort.year: 'Newest first',
  _Sort.notStarted: 'Not started first',
  _Sort.recent: 'Recently watched',
};

const _shows = {
  'all': 'All',
  'movie': 'Movies',
  'series': 'Series',
  'anime': 'Anime',
  'folders': 'Folders',
  'new': 'Not started',
  'going': 'In progress',
  'done': 'Finished',
};

class MyListPage extends StatefulWidget {
  const MyListPage({super.key, required this.router});

  final AppRouter router;

  @override
  State<MyListPage> createState() => _MyListPageState();
}

class _MyListPageState extends State<MyListPage> {
  // Kept while Watcher runs, so coming back to My list finds it as it was left.
  static _Sort sort = _Sort.added;
  static String show = 'all';
  bool selecting = false;
  final chosen = <String>{};

  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
  }

  @override
  void dispose() {
    app.store.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // When it was last played, for Recently watched: the newest place saved for it or an episode.
  num lastPlayed(String slug) {
    num newest = 0;
    for (final e in app.store.progress.entries) {
      if (e.key != slug && !e.key.startsWith('$slug/')) continue;
      final value = e.value;
      final at = value is Map ? (value['updated'] as num?) ?? 0 : 0;
      if (at > newest) newest = at;
    }
    return newest;
  }

  bool fits(data.Title m) {
    final store = app.store;
    return switch (show) {
      'movie' || 'series' || 'anime' => m.type == show,
      'folders' => false,
      'new' => !store.started(m.slug) && !store.watched(m.slug),
      'going' => store.started(m.slug) && !store.watched(m.slug),
      'done' => store.watched(m.slug),
      _ => true,
    };
  }

  List<data.Title> ordered(List<data.Title> list) {
    final store = app.store;
    final at = {for (final (i, m) in list.indexed) m.slug: i};
    final out = [...list];
    switch (sort) {
      case _Sort.added:
        break;
      case _Sort.title:
        out.sort((a, b) => a.key.compareTo(b.key));
      case _Sort.year:
        out.sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
      case _Sort.notStarted:
        int rank(data.Title m) => store.watched(m.slug) ? 2 : (store.started(m.slug) ? 1 : 0);
        out.sort((a, b) {
          final r = rank(a).compareTo(rank(b));
          return r != 0 ? r : at[a.slug]!.compareTo(at[b.slug]!);
        });
      case _Sort.recent:
        out.sort((a, b) => lastPlayed(b.slug).compareTo(lastPlayed(a.slug)));
    }
    return out;
  }

  void done() => setState(() {
    chosen.clear();
    selecting = false;
  });

  void removeChosen() {
    final store = app.store;
    final gone = [
      for (final s in store.list)
        if (chosen.contains(s)) s,
    ];
    if (gone.isEmpty) return;
    for (final slug in gone) {
      store.toggleList(slug);
    }
    done();
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            gone.length == 1 ? 'Removed from my list.' : 'Removed ${gone.length} from my list.',
            style: textStyle(size: TypeSize.fs15, height: 1.3),
          ),
          backgroundColor: Tone.surface3,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'Undo',
            textColor: Tone.print,
            // Back in the order they were in, the first of them on top.
            onPressed: () {
              for (final slug in gone.reversed) {
                if (!store.list.contains(slug)) store.toggleList(slug);
              }
            },
          ),
        ),
      );
  }

  void markChosen() {
    for (final slug in chosen) {
      if (!slug.startsWith(data.folderPrefix)) app.store.setWatched(slug, true);
    }
    done();
  }

  Future<void> downloadChosen(List<data.Title> films) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    done();
    for (final m in films) {
      if (!mounted) return;
      final said = await saveChosen(context, m, null);
      if (said.isEmpty) continue;
      messenger?.showSnackBar(
        SnackBar(
          content: Text('${m.title}: $said', style: textStyle(size: TypeSize.fs15)),
          backgroundColor: Tone.surface3,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void moveToTop() {
    app.store.moveToTop([
      for (final s in app.store.list)
        if (chosen.contains(s)) s,
    ]);
    done();
  }

  // The list's titles, looked up again only when the list or the catalogue changes, not at every
  // redraw (choosing, filtering, a film in the small player saving its place).
  List<data.Title> get savedTitles {
    final key = (app.store.shape, app.catalogue);
    if (_titlesFor case (final shape, final catalogue)
        when shape == key.$1 && identical(catalogue, key.$2)) {
      return _titles;
    }
    _titlesFor = key;
    return _titles = [
      for (final slug in app.store.list)
        if (!slug.startsWith(data.folderPrefix)) ?app.catalogue.title(slug),
    ];
  }

  List<data.Title> _titles = const [];
  (int, data.Catalogue)? _titlesFor;

  @override
  Widget build(BuildContext context) {
    final saved = app.store.list;
    final allFolders = app.catalogue.folderCards(
      app.store.region,
      only: [
        for (final s in saved)
          if (s.startsWith(data.folderPrefix)) s.substring(data.folderPrefix.length),
      ],
    );
    final allTitles = savedTitles;
    final nothing = allTitles.isEmpty && allFolders.isEmpty;
    final folders = show == 'all' || show == 'folders' ? allFolders : const <data.Title>[];
    final titles = ordered(allTitles.where(fits).toList());
    final g = gutter(MediaQuery.sizeOf(context).width);
    final router = widget.router;
    final picked = [
      for (final m in [...folders, ...titles])
        if (chosen.contains(m.slug)) m,
    ];
    final films = picked.where((m) => !m.folder && !m.series).toList();

    // All, the kinds there are, and the stages of watching.
    final chips = [
      for (final key in _shows.keys)
        if (key == 'all' ||
            (key == 'folders' && allFolders.isNotEmpty) ||
            (['movie', 'series', 'anime'].contains(key) && allTitles.any((m) => m.type == key)) ||
            ['new', 'going', 'done'].contains(key))
          key,
    ];

    final controls = Padding(
      padding: EdgeInsets.fromLTRB(g, 0, g, Space.s5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final key in chips) ...[
                  _Chip(
                    label: _shows[key]!,
                    on: show == key,
                    onTap: () => setState(() => show = key),
                  ),
                  const SizedBox(width: Space.s2),
                ],
              ],
            ),
          ),
          const SizedBox(height: Space.s4),
          Wrap(
            spacing: Space.s3,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 210,
                child: Dropdown(
                  label: 'Sort by',
                  single: true,
                  floating: true,
                  panelWidth: 230,
                  options: [for (final e in _sorts.entries) Option(e.key.name, e.value, -1)],
                  chosen: [sort.name],
                  onToggle: (v) => setState(() => sort = _Sort.values.byName(v)),
                ),
              ),
              FilterButton(
                label: selecting ? 'Done' : 'Select',
                onTap: () => setState(() {
                  selecting = !selecting;
                  chosen.clear();
                }),
              ),
              if (!selecting) const ViewSwitch(place: 'mylist'),
            ],
          ),
          if (selecting) ...[
            const SizedBox(height: Space.s4),
            Wrap(
              spacing: Space.s3,
              runSpacing: Space.s3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  picked.isEmpty ? 'Choose the ones to change.' : '${picked.length} chosen',
                  style: textStyle(color: Tone.silver),
                ),
                FilterButton(
                  label: 'Remove from my list',
                  onTap: picked.isEmpty ? null : removeChosen,
                ),
                FilterButton(
                  label: 'Mark as watched',
                  onTap: picked.any((m) => !m.folder) ? markChosen : null,
                ),
                FilterButton(
                  label: 'Download',
                  onTap: films.isEmpty ? null : () => downloadChosen(films),
                ),
                if (sort == _Sort.added)
                  FilterButton(label: 'Move to top', onTap: picked.isEmpty ? null : moveToTop),
              ],
            ),
          ],
        ],
      ),
    );

    Widget part(List<data.Title> list, {required String kind}) => selecting
        ? SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: g),
            sliver: SliverList.builder(
              itemCount: list.length,
              itemBuilder: (_, i) => _ChoiceRow(
                key: ValueKey(list[i].slug),
                movie: list[i],
                on: chosen.contains(list[i].slug),
                onTap: () => setState(() {
                  final slug = list[i].slug;
                  chosen.contains(slug) ? chosen.remove(slug) : chosen.add(slug);
                }),
              ),
            ),
          )
        : IndexSliver(
            movies: list,
            kind: kind,
            router: router,
            place: 'mylist',
            switchable: false,
            empty: '',
          );

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: PageHeading(
            title: 'My list',
            intro: Intro(
              nothing
                  ? 'Nothing saved yet. Hold a poster and choose My list, or choose "Add to my '
                        'list" on a title, and it appears here.'
                  : 'Saved to your account.',
              action: nothing ? 'Browse everything' : null,
              onAction: () => router.go('/all'),
            ),
          ),
        ),
        if (!nothing) SliverToBoxAdapter(child: controls),
        if (folders.isNotEmpty) ...[
          part(folders, kind: 'movies'),
          const SliverToBoxAdapter(child: SizedBox(height: 48)),
        ],
        if (titles.isNotEmpty) part(titles, kind: 'all'),
        if (!nothing && titles.isEmpty && folders.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: g, vertical: Space.s6),
              child: Text(
                'Nothing in My list matches ${_shows[show]!}.',
                style: textStyle(color: Tone.silver),
              ),
            ),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.on, required this.onTap});

  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: on ? '$label, chosen' : label,
    builder: (_, hover) => Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: Space.s4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on ? Tone.print : (hover ? Tone.controlHover : null),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: on ? Tone.print : Tone.controlEdge),
      ),
      child: Text(
        label,
        style: textStyle(
          size: TypeSize.fs15,
          weight: 600,
          color: on ? Tone.screen : Tone.print,
          height: 1.2,
        ),
      ),
    ),
  );
}

// A row in Select mode: a box to tick, the poster and the name.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({super.key, required this.movie, required this.on, required this.onTap});

  final data.Title movie;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: '${movie.title}${on ? ', chosen' : ''}',
    ring: 0,
    builder: (_, hover) => Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        children: [
          Icon(on ? Icons.check_box : Icons.check_box_outline_blank, size: 24, color: Tone.print),
          const SizedBox(width: Space.s4),
          SizedBox(
            width: 44,
            child: movie.poster != null
                ? Picture(url: data.posterUrl(movie.poster!, 92), aspect: 2 / 3)
                : ThumbTitle(movie: movie),
          ),
          const SizedBox(width: Space.s4),
          Expanded(
            child: Text(
              movie.title,
              style: textStyle(weight: 600).copyWith(
                decoration: hover ? TextDecoration.underline : TextDecoration.none,
                decorationColor: Tone.print,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
