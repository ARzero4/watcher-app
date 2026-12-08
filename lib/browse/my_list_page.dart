// My list, as src/pages/MyList.jsx: folders, then titles, with ways to sort and narrow it, rows or
// posters, and a Select mode to remove, mark as watched or download several at once (with Undo
// after removing).
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show Option;
import '../data/library.dart' show sortKey;
import '../data/people.dart' show byDirector, byLead, creditSearches;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveFilms;
import '../home/widgets.dart' show ThumbTitle;
import '../shell/note.dart';
import '../shell/router.dart';
import 'browse_page.dart';
import 'dropdown.dart';
import 'results_view.dart';

enum _Sort { added, title, year, notStarted, recent, director, lead }

const _sorts = {
  _Sort.added: 'Recently added',
  _Sort.title: 'Title, A to Z',
  _Sort.year: 'Newest first',
  _Sort.notStarted: 'Not started first',
  _Sort.recent: 'Recently watched',
  _Sort.director: 'Director, A to Z',
  _Sort.lead: 'Lead actor, A to Z',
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

// Filed as a library would: "The Stranger" under S. By the name itself, as the titles in My list
// can be the title's own record, which has no sort key of its own.
List<data.Title> sortedByTitle(Iterable<data.Title> list) =>
    [...list]..sort((a, b) => sortKey(a.title).compareTo(sortKey(b.title)));

class MyListPage extends StatefulWidget {
  const MyListPage({super.key, required this.router});

  final AppRouter router;

  @override
  State<MyListPage> createState() => _MyListPageState();
}

class _MyListPageState extends State<MyListPage> {
  // Kept while Watcher runs, so coming back to My list finds it as it was left.
  // Kept on this device, so My list opens as it was left, after a restart too.
  _Sort sort = _Sort.values.asNameMap()[app.memory.get<String>('myListSort')] ?? _Sort.added;
  String show = _shows.containsKey(app.memory.get<String>('myListShow'))
      ? app.memory.get<String>('myListShow')!
      : 'all';
  bool selecting = false;
  final chosen = <String>{};

  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
    // The whole catalogue's rows carry the scores, read soon after Watcher starts.
    app.library.addListener(refresh);
    app.following.addListener(refresh);
    // The people's directors and leads, read a moment after (people.dart): sorted again by them.
    creditSearches.addListener(refresh);
  }

  @override
  void dispose() {
    app.store.removeListener(refresh);
    app.library.removeListener(refresh);
    app.following.removeListener(refresh);
    creditSearches.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // From one pass over everything saved, for each change to the store rather than for each title
  // or each comparison of a sort: the titles with a place to resume from, and when each title (or
  // any of its episodes) was last played, for Recently watched.
  ({Set<String> started, Map<String, num> played}) get progressNow {
    final store = app.store;
    if (identical(_progressOf, store) && _progressAt == store.shape) return _progress;
    final started = <String>{};
    final played = <String, num>{};
    for (final MapEntry(:key, :value) in store.progress.entries) {
      if (key.startsWith('#')) continue;
      final slug = key.split('/').first;
      if (store.resumeOf(key) != null) started.add(slug);
      final at = value is Map ? (value['updated'] as num?) ?? 0 : 0;
      if (at > (played[slug] ?? 0)) played[slug] = at;
    }
    _progressOf = store;
    _progressAt = store.shape;
    return _progress = (started: started, played: played);
  }

  ({Set<String> started, Map<String, num> played}) _progress = (started: {}, played: {});
  Object? _progressOf;
  int _progressAt = -1;

  bool fits(data.Title m) {
    final store = app.store;
    final started = progressNow.started.contains(m.slug);
    return switch (show) {
      'movie' || 'series' || 'anime' => m.type == show,
      'folders' => false,
      'new' => !started && !store.watched(m.slug),
      'going' => started && !store.watched(m.slug),
      'done' => store.watched(m.slug),
      _ => true,
    };
  }

  List<data.Title> ordered(List<data.Title> list) {
    final store = app.store;
    final at = {for (final (i, m) in list.indexed) m.slug: i};
    final (:started, :played) = progressNow;
    final out = [...list];
    switch (sort) {
      case _Sort.added:
        break;
      case _Sort.title:
        return sortedByTitle(out);
      case _Sort.year:
        out.sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0));
      case _Sort.notStarted:
        int rank(data.Title m) => store.watched(m.slug) ? 2 : (started.contains(m.slug) ? 1 : 0);
        out.sort((a, b) {
          final r = rank(a).compareTo(rank(b));
          return r != 0 ? r : at[a.slug]!.compareTo(at[b.slug]!);
        });
      case _Sort.recent:
        out.sort((a, b) => (played[b.slug] ?? 0).compareTo(played[a.slug] ?? 0));
      // By surname (data/people.dart).
      case _Sort.director:
        out.sort(byDirector);
      case _Sort.lead:
        out.sort(byLead);
    }
    return out;
  }

  void done() => setState(() {
    chosen.clear();
    selecting = false;
  });

  // Each acts on the ones chosen that show under the chip that's on, as the count says.
  void removeChosen(Set<String> picked) {
    final store = app.store;
    // Where each was, for Undo to put it back there.
    final places = {for (final (i, s) in store.list.indexed) s: i};
    final gone = [
      for (final s in store.list)
        if (picked.contains(s)) s,
    ];
    if (gone.isEmpty) return;
    for (final slug in gone) {
      store.toggleList(slug);
    }
    done();
    showNote(
      context,
      gone.length == 1 ? 'Removed from my list.' : 'Removed ${gone.length} from my list.',
      duration: const Duration(seconds: 6),
      action: 'Undo',
      // Back in the order they were in, the first of them on top.
      onAction: () {
        for (final slug in gone) {
          store.putInList(slug, places[slug]!);
        }
      },
    );
  }

  void markChosen(Set<String> picked) {
    final store = app.store;
    final marking = [
      for (final slug in picked)
        if (!slug.startsWith(data.folderPrefix)) slug,
    ];
    if (marking.isEmpty) return;
    final before = store.watchedBefore(marking);
    for (final slug in marking) {
      store.setWatched(slug, true);
    }
    done();
    showNote(
      context,
      marking.length == 1 ? 'Marked as watched.' : 'Marked ${marking.length} as watched.',
      duration: const Duration(seconds: 6),
      action: 'Undo',
      onAction: () => store.putBack(before),
    );
  }

  Future<void> downloadChosen(List<data.Title> films) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    done();
    // The quality is asked once, for all of them (save_best.dart).
    final said = await saveFilms(context, films);
    if (said.isNotEmpty) messenger?.showSnackBar(note(said));
  }

  void moveToTop(Set<String> picked) {
    app.store.moveToTop([
      for (final s in app.store.list)
        if (picked.contains(s)) s,
    ]);
    done();
  }

  // The list's titles, looked up again only when the list or the catalogue changes, not at every
  // redraw (choosing, filtering, a film in the small player saving its place). The whole
  // catalogue's rows once they're read, which carry the scores; the title's own until then.
  List<data.Title> get savedTitles {
    final key = (app.store.shape, app.catalogue, app.library.version);
    if (_titlesFor case (final shape, final catalogue, final version)
        when shape == key.$1 && identical(catalogue, key.$2) && version == key.$3) {
      return _titles;
    }
    _titlesFor = key;
    final rows = app.library.bySlug;
    return _titles = [
      for (final slug in app.store.list)
        if (!slug.startsWith(data.folderPrefix)) rows[slug] ?? _titleOf(slug) ?? gone(slug),
    ];
  }

  static data.Title? _titleOf(String slug) {
    try {
      return app.catalogue.title(slug);
    } on Object {
      return null;
    }
  }

  // A title saved that the catalogue no longer has: still listed, by the name its address gives,
  // so it can be seen and taken off.
  static data.Title gone(String slug) => data.Title(
    slug: slug,
    title: () {
      final words = slug.split('-').where((w) => w.isNotEmpty).toList();
      if (words.length > 1 && RegExp(r'^\d{4}$').hasMatch(words.last)) words.removeLast();
      final name = words.join(' ');
      return name.isEmpty ? slug : '${name[0].toUpperCase()}${name.substring(1)}';
    }(),
    year: null,
    type: 'movie',
    genres: const [],
    runtime: null,
    episodes: null,
    director: const [goneNote],
    cast: const [],
    poster: null,
  );

  static const goneNote = 'No longer in Watcher';

  List<data.Title> _titles = const [];
  (int, data.Catalogue, int)? _titlesFor;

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
    final pickedSlugs = {for (final m in picked) m.slug};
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
                  ListChip(
                    label: _shows[key]!,
                    on: show == key,
                    // Ones ticked under another chip are let go, so nothing hidden is changed.
                    onTap: () => setState(() {
                      show = key;
                      app.memory.set('myListShow', key);
                      chosen.clear();
                    }),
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
                width: dropdownWidth(context, 210),
                child: Dropdown(
                  label: 'Sort by',
                  single: true,
                  floating: true,
                  panelWidth: dropdownWidth(context, 230),
                  options: [for (final e in _sorts.entries) Option(e.key.name, e.value, -1)],
                  chosen: [sort.name],
                  onToggle: (v) => setState(() {
                    sort = _Sort.values.byName(v);
                    app.memory.set('myListSort', v);
                  }),
                ),
              ),
              FilterButton(
                label: selecting ? 'Done' : 'Select',
                onTap: () => setState(() {
                  selecting = !selecting;
                  chosen.clear();
                }),
              ),
              if (!selecting) const ViewToggle(),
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
                  onTap: picked.isEmpty ? null : () => removeChosen(pickedSlugs),
                ),
                FilterButton(
                  label: 'Mark as watched',
                  onTap: picked.any((m) => !m.folder) ? () => markChosen(pickedSlugs) : null,
                ),
                FilterButton(
                  label: 'Download',
                  onTap: films.isEmpty ? null : () => downloadChosen(films),
                ),
                if (sort == _Sort.added)
                  FilterButton(
                    label: 'Move to top',
                    onTap: picked.isEmpty ? null : () => moveToTop(pickedSlugs),
                  ),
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
            // New and coming episodes of the series here, with how many have something new.
            action: FilterButton(
              label: 'Coming soon',
              // None while new episodes aren't to be told (Settings).
              count: app.following.count,
              onTap: () => router.go('/coming'),
            ),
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

class ListChip extends StatelessWidget {
  const ListChip({super.key, required this.label, required this.on, required this.onTap});

  final String label;
  final bool on;
  final VoidCallback onTap;

  // Chosen, for a screen reader, outside the tap, whose label stands for what's inside it.
  @override
  Widget build(BuildContext context) => Semantics(
    selected: on,
    checked: on,
    child: Tap(
      onTap: onTap,
      label: label,
      builder: (_, hover) => Container(
        height: controlHeight,
        padding: const EdgeInsets.symmetric(horizontal: Space.s4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(controlHeight / 2),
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
