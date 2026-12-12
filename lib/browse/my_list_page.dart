// My list, as src/pages/MyList.jsx: folders, then titles, everything saved, with a way to sort it,
// rows or posters, and a Select mode to remove, mark as watched or download several at once (with
// Undo after removing). A quiet summary under the heading, then one small row at the right: Sort,
// List | Posters and Select. How far each was watched is on it: a bar along the poster (or the
// thumbnail, or a computer's Progress column), empty before it's started, part filled while
// it's being watched, full with a small tick once it's watched. A computer has the list as real
// columns; Select mode ticks posters (or rows) and keeps its actions in a bar along the bottom.
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show Option, genreLabel;
import '../data/library.dart' show sortKey;
import '../data/view_choice.dart';
import '../design/empty_state.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveFilms;
import '../home/poster_options.dart';
import '../home/widgets.dart' show noteCardOpened, takesFocusBack;
import '../shell/note.dart';
import '../shell/router.dart';
import 'browse_page.dart';
import '../data/coming.dart' show dayLabel;
import 'list_toolbar.dart';
import 'results_view.dart';

enum _Sort { added, title, year, notStarted, recent }

const _sorts = {
  _Sort.added: 'Recently added',
  _Sort.title: 'Title, A to Z',
  _Sort.year: 'Newest first',
  _Sort.notStarted: 'Not started first',
  _Sort.recent: 'Recently watched',
};

// Where My list gets the computer's toolbar and columns: a window this wide, or a TV.
const myListWide = 1100.0;
bool myListWideAt(Size size) => onTv || (!phoneLayout(size) && size.width >= myListWide);

// Where Select mode's actions float along the bottom of the window: a computer's wide one. A TV
// keeps them under the toolbar, where Down from it reaches them, not past every row.
bool myListBarAt(Size size) => !onTv && myListWideAt(size);

// "23 titles · 2 folders · 6 watching": what's there, leaving out what's none.
String myListSummary({required int titles, int folders = 0, int watching = 0}) => [
  '$titles title${titles == 1 ? '' : 's'}',
  if (folders > 0) '$folders folder${folders == 1 ? '' : 's'}',
  if (watching > 0) '$watching watching',
].join(' · ');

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
  // Kept on this device, so My list opens as it was left, after a restart too.
  // A sort no longer offered (Director, Lead actor) goes back to the first.
  _Sort sort = _Sort.values.asNameMap()[app.memory.get<String>('myListSort')] ?? _Sort.added;
  bool selecting = false;
  final chosen = <String>{};
  final bar = OverlayPortalController();
  // Select's, for the focus to come back to once an action or Done puts the actions away.
  final selectNode = FocusNode(debugLabel: 'Select');

  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
    // The whole catalogue's rows carry the scores, read soon after Watcher starts.
    app.library.addListener(refresh);
    app.views.addListener(refresh);
    if (app.memory.get<String>('myListSort') case final saved?
        when !_Sort.values.asNameMap().containsKey(saved)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => app.memory.set('myListSort', null));
    }
  }

  @override
  void dispose() {
    app.store.removeListener(refresh);
    app.library.removeListener(refresh);
    app.views.removeListener(refresh);
    selectNode.dispose();
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // From one pass over everything saved, for each change to the store rather than for each title
  // or each comparison of a sort: the titles with a place to resume from, and when each title (or
  // any of its episodes) was last played, for Recently watched.
  // And how many of each series' episodes were played, for its bar.
  _Progress get progressNow {
    final store = app.store;
    if (identical(_progressOf, store) && _progressAt == store.shape) return _progress;
    final started = <String>{};
    final played = <String, num>{};
    final episodes = <String, int>{};
    for (final MapEntry(:key, :value) in store.progress.entries) {
      if (key.startsWith('#')) continue;
      final slug = key.split('/').first;
      if (store.resumeOf(key) != null) started.add(slug);
      if (key.contains('/') && store.played(key)) episodes[slug] = (episodes[slug] ?? 0) + 1;
      final at = value is Map ? (value['updated'] as num?) ?? 0 : 0;
      if (at > (played[slug] ?? 0)) played[slug] = at;
    }
    _progressOf = store;
    _progressAt = store.shape;
    return _progress = (started: started, played: played, episodes: episodes);
  }

  _Progress _progress = (started: {}, played: {}, episodes: {});
  Object? _progressOf;
  int _progressAt = -1;

  // How far [m] was watched, for its bar: 0 before it's started, 1 once it's watched, and in
  // between while it's being watched (a film's place in it; a series' share of its episodes
  // played, never shown as none or all). Null for a folder, which has no watching of its own.
  double? watchedPart(data.Title m) {
    if (m.folder) return null;
    final store = app.store;
    if (store.watched(m.slug)) return 1;
    final (:started, played: _, :episodes) = progressNow;
    if (m.series) {
      final seen = episodes[m.slug] ?? 0;
      if (seen == 0 && !started.contains(m.slug)) return 0;
      final all = m.episodes ?? 0;
      return all > 0 ? (seen / all).clamp(0.05, 0.95).toDouble() : 0.5;
    }
    final left = store.resumeOf(m.slug);
    final duration = (left?['duration'] as num?)?.toDouble() ?? 0;
    return left == null || duration <= 0
        ? 0
        : ((left['time'] as num) / duration).clamp(0.0, 1.0).toDouble();
  }

  List<data.Title> ordered(List<data.Title> list) {
    final store = app.store;
    final at = {for (final (i, m) in list.indexed) m.slug: i};
    final (:started, :played, episodes: _) = progressNow;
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
    }
    return out;
  }

  void choose(String slug) => setState(() {
    chosen.contains(slug) ? chosen.remove(slug) : chosen.add(slug);
  });

  void startSelecting(bool on) => setState(() {
    selecting = on;
    chosen.clear();
    on && floating ? bar.show() : hideBar();
  });

  // The actions go, and a remote's focus with them: it comes back to Select, rather than to
  // nothing, where the arrows would have nowhere to start from.
  void done() {
    startSelecting(false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = FocusManager.instance.primaryFocus;
      if (!mounted || selectNode.context == null) return;
      if (now == null || now is FocusScopeNode) selectNode.requestFocus();
    });
  }

  // The bar of actions put away, if it's up: a narrower window never had it in its overlay, and
  // hiding it there trips the overlay.
  void hideBar() {
    if (bar.isShowing) bar.hide();
  }

  bool get floating => myListBarAt(MediaQuery.sizeOf(context));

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
    final folders = allFolders;
    final titles = ordered(allTitles);
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final wide = myListWideAt(size);
    final floating = myListBarAt(size);
    final phone = phoneLayout(size);
    final router = widget.router;
    final picked = [
      for (final m in [...folders, ...titles])
        if (chosen.contains(m.slug)) m,
    ];
    final pickedSlugs = {for (final m in picked) m.slug};
    final films = picked.where((m) => !m.folder && !m.series).toList();
    final posters = app.views.of() == ResultsView.posters;
    // The window made wider or narrower while selecting: the bar goes with the layout.
    if (selecting && floating != bar.isShowing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !selecting) return;
        myListBarAt(MediaQuery.sizeOf(context)) ? bar.show() : hideBar();
      });
    }

    final started = progressNow.started;
    final summary = myListSummary(
      titles: allTitles.length,
      folders: allFolders.length,
      watching: allTitles
          .where((m) => started.contains(m.slug) && !app.store.watched(m.slug))
          .length,
    );

    // Lit while choosing; Done, to stop, is with the actions, once.
    final select = ToolButton(
      label: 'Select',
      icon: Icons.checklist,
      iconOnly: phone,
      on: selecting,
      focusNode: selectNode,
      onTap: () => startSelecting(!selecting),
    );
    final actions = SelectActions(
      chosen: picked.length,
      onRemove: picked.isEmpty ? null : () => removeChosen(pickedSlugs),
      onMark: picked.any((m) => !m.folder) ? () => markChosen(pickedSlugs) : null,
      onDownload: films.isEmpty ? null : () => downloadChosen(films),
      onTop: sort == _Sort.added && picked.isNotEmpty ? () => moveToTop(pickedSlugs) : null,
    );
    // No chips: Sort, List | Posters and Select at the right.
    final toolbar = ListToolbar(
      tools: [
        sortTool(
          context,
          options: [for (final e in _sorts.entries) Option(e.key.name, e.value, -1)],
          chosen: sort.name,
          onChoose: (v) => setState(() {
            sort = _Sort.values.byName(v);
            app.memory.set('myListSort', v);
          }),
        ),
        viewTool(context),
        select,
      ],
    );

    // One row 44 high. A computer's bar of actions in Select mode is along the bottom of the
    // window; a narrower window's, and a TV's, sits under the row.
    final Widget controls = floating
        ? OverlayPortal(
            controller: bar,
            overlayChildBuilder: (_) => Positioned(
              left: 0,
              right: 0,
              bottom: Space.s6,
              child: Center(
                child: SelectBar(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: actions),
                      const SizedBox(width: Space.s4),
                      FilterButton(label: 'Done', onTap: done),
                    ],
                  ),
                ),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: Space.s6),
              child: toolbar,
            ),
          )
        : Padding(
            padding: const EdgeInsets.only(bottom: Space.s5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                toolbar,
                if (selecting)
                  Padding(
                    padding: EdgeInsets.fromLTRB(g, Space.s4, g, 0),
                    child: SelectActions(
                      chosen: actions.chosen,
                      onRemove: actions.onRemove,
                      onMark: actions.onMark,
                      onDownload: actions.onDownload,
                      onTop: actions.onTop,
                      onDone: done,
                    ),
                  ),
              ],
            ),
          );

    Widget narrowPart(List<data.Title> list, {required String kind}) {
      if (!posters && selecting) {
        return SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g),
          sliver: SliverList.builder(
            itemCount: list.length,
            itemBuilder: (_, i) => _ChoiceRow(
              key: ValueKey(list[i].slug),
              movie: list[i],
              on: chosen.contains(list[i].slug),
              onTap: () => choose(list[i].slug),
            ),
          ),
        );
      }
      return IndexSliver(
        movies: list,
        kind: kind,
        router: router,
        switchable: false,
        empty: '',
        chosen: selecting ? chosen : null,
        onChoose: selecting ? (m) => choose(m.slug) : null,
        progress: watchedPart,
      );
    }

    Widget part(List<data.Title> list, {required String kind}) {
      if (!posters && wide) {
        return ListTable(
          movies: list,
          chosen: selecting ? chosen : null,
          onTap: (m) => selecting ? choose(m.slug) : router.go(data.hrefOf(m)),
          facts: rowFacts,
          // Too little room for the columns (a TV at a larger display size): the rows a
          // narrower window has.
          narrow: narrowPart(list, kind: kind),
        );
      }
      return narrowPart(list, kind: kind);
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: PageHeading(
            title: 'My list',
            aside: nothing || phone ? null : summary,
            bottom: nothing ? Space.s8 : Space.s6,
            intro: !nothing && phone ? Intro(summary) : null,
          ),
        ),
        if (nothing)
          SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.bookmark_border,
              text:
                  'Nothing saved yet. Hold a poster and choose My list, or choose “Add to my '
                  'list” on a title, and it appears here.',
              action: 'Browse everything',
              onAction: () => router.go('/all'),
            ),
          ),
        if (!nothing) SliverToBoxAdapter(child: controls),
        if (folders.isNotEmpty) ...[
          part(folders, kind: 'movies'),
          const SliverToBoxAdapter(child: SizedBox(height: 48)),
        ],
        if (titles.isNotEmpty) part(titles, kind: 'all'),
        // Room under the last row for the bar of actions along the bottom.
        if (selecting && floating) const SliverToBoxAdapter(child: SizedBox(height: 96)),
      ],
    );
  }

  // A row's progress and when it was added, for the list's columns.
  RowFacts rowFacts(data.Title m) {
    final store = app.store;
    final mark = store.progress['#list/${m.slug}'];
    final at = mark is Map && ((mark['time'] as num?) ?? 0) > 0
        ? (mark['updated'] as num?)?.toInt()
        : null;
    return (
      watched: !m.folder && store.watched(m.slug),
      // An empty bar before it's started, as on the posters.
      part: watchedPart(m),
      episode: placeParts(m),
      added: at == null || at <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(at),
    );
  }
}

// What Select mode can do with the ones ticked.
class SelectActions extends StatelessWidget {
  const SelectActions({
    super.key,
    required this.chosen,
    this.onRemove,
    this.onMark,
    this.onDownload,
    this.onTop,
    this.onDone,
  });

  final int chosen;
  final VoidCallback? onRemove, onMark, onDownload, onTop;
  // Out of Select mode, at the end of the actions where there's no bar of them to hold it.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: Space.s3,
    runSpacing: Space.s3,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        chosen == 0 ? 'Choose the ones to change.' : '$chosen chosen',
        style: textStyle(color: Tone.silver, height: 1.3),
      ),
      FilterButton(label: 'Remove from my list', onTap: onRemove),
      FilterButton(label: 'Mark as watched', onTap: onMark),
      FilterButton(label: 'Download', onTap: onDownload),
      if (onTop != null) FilterButton(label: 'Move to top', onTap: onTop),
      if (onDone != null) FilterButton(label: 'Done', onTap: onDone),
    ],
  );
}

// The bar Select mode's actions sit in, along the bottom of a computer's window, over the page.
class SelectBar extends StatelessWidget {
  const SelectBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(maxWidth: 960),
    margin: const EdgeInsets.symmetric(horizontal: Space.s6),
    padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
    decoration: BoxDecoration(
      color: Tone.surface3,
      borderRadius: BorderRadius.circular(controlHeight / 2 + Space.s3),
      border: Border.all(color: Tone.edgeTop),
      boxShadow: const [
        BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.6), offset: Offset(0, 12), blurRadius: 32),
      ],
    ),
    child: child,
  );
}

typedef _Progress = ({Set<String> started, Map<String, num> played, Map<String, int> episodes});

// A row's facts for the list's columns: watched, how far a film is, where a series was left,
// and when it was added (if that's still known).
typedef RowFacts = ({
  bool watched,
  double? part,
  ({String season, String episode})? episode,
  DateTime? added,
});

// Which of the list's columns there's room for in [width]: the title keeps at least 260.
({bool genre, bool added}) listColumns(double width) {
  const base = 56 + Space.s4 + 260 + 220 + 120 + 64 + 128 + 4 * Space.s5;
  return (
    genre: width >= base + _genreWidth + Space.s5,
    added: width >= base + _genreWidth + _addedWidth + 2 * Space.s5,
  );
}

// My list as a table on a computer: a thumbnail and the title, then director or star, genre,
// progress, year, length (never on two lines) and when it was added, in columns with their names
// above; Genre and Added only with room for them. In Select mode each row has a box to tick.
class ListTable extends StatelessWidget {
  const ListTable({
    super.key,
    required this.movies,
    required this.onTap,
    required this.facts,
    this.chosen,
    this.narrow,
  });

  final List<data.Title> movies;
  final ValueChanged<data.Title> onTap;
  final RowFacts Function(data.Title m) facts;
  final Set<String>? chosen;
  // Shown instead where the columns don't fit (listTableFits).
  final Widget? narrow;

  @override
  Widget build(BuildContext context) {
    final g = gutter(MediaQuery.sizeOf(context).width);
    return SliverLayoutBuilder(
      builder: (context, outer) {
        final inside = outer.crossAxisExtent - 2 * g;
        if (narrow case final narrow? when !listTableFits(inside, ticking: chosen != null)) {
          return narrow;
        }
        return SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: g),
          sliver: SliverLayoutBuilder(
            builder: (context, box) {
              final room = listColumns(box.crossAxisExtent - (chosen == null ? 0 : 28 + Space.s4));
              return SliverList.builder(
                itemCount: movies.length + 1,
                itemBuilder: (_, i) => i == 0
                    ? ListTableHead(room: room, ticking: chosen != null)
                    : ListTableRow(
                        key: ValueKey(movies[i - 1].slug),
                        movie: movies[i - 1],
                        room: room,
                        facts: facts(movies[i - 1]),
                        chosen: chosen?.contains(movies[i - 1].slug),
                        onTap: () => onTap(movies[i - 1]),
                      ),
              );
            },
          ),
        );
      },
    );
  }
}

// Whether the table's columns fit in [width]: the thumbnail and at least 200 of title, then the
// columns always shown (director or star, progress, year, length), and a box to tick in Select
// mode.
bool listTableFits(double width, {bool ticking = false}) =>
    width >=
    56 +
        Space.s4 +
        200 +
        _creditWidth +
        _progressWidth +
        _yearWidth +
        _lengthWidth +
        4 * Space.s5 +
        (ticking ? 28 + Space.s4 : 0);

const _creditWidth = 220.0, _genreWidth = 160.0, _progressWidth = 120.0;
const _yearWidth = 64.0, _lengthWidth = 128.0, _addedWidth = 110.0;

List<Widget> _cells({
  required ({bool genre, bool added}) room,
  required Widget? tick,
  required Widget title,
  required Widget credit,
  required Widget genre,
  required Widget progress,
  required Widget year,
  required Widget length,
  required Widget added,
  bool ticking = false,
}) => [
  if (ticking) ...[SizedBox(width: 28, child: tick), const SizedBox(width: Space.s4)],
  Expanded(child: title),
  const SizedBox(width: Space.s5),
  SizedBox(width: _creditWidth, child: credit),
  if (room.genre) ...[const SizedBox(width: Space.s5), SizedBox(width: _genreWidth, child: genre)],
  const SizedBox(width: Space.s5),
  SizedBox(width: _progressWidth, child: progress),
  const SizedBox(width: Space.s5),
  SizedBox(width: _yearWidth, child: year),
  const SizedBox(width: Space.s5),
  SizedBox(width: _lengthWidth, child: length),
  if (room.added) ...[const SizedBox(width: Space.s5), SizedBox(width: _addedWidth, child: added)],
];

class ListTableHead extends StatelessWidget {
  const ListTableHead({super.key, required this.room, this.ticking = false});

  final ({bool genre, bool added}) room;
  final bool ticking;

  @override
  Widget build(BuildContext context) {
    final style = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.6);
    Text name(String t, {bool right = false}) =>
        Text(t, style: style, maxLines: 1, textAlign: right ? TextAlign.right : null);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border.symmetric(horizontal: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        children: _cells(
          ticking: ticking,
          room: room,
          tick: null,
          title: Padding(
            padding: const EdgeInsets.only(left: 56 + Space.s4),
            child: name('Title'),
          ),
          credit: name('Director or star'),
          genre: name('Genre'),
          progress: name('Progress'),
          year: name('Year', right: true),
          length: name('Length', right: true),
          added: name('Added', right: true),
        ),
      ),
    );
  }
}

class ListTableRow extends StatelessWidget {
  const ListTableRow({
    super.key,
    required this.movie,
    required this.room,
    required this.facts,
    required this.onTap,
    this.chosen,
  });

  final data.Title movie;
  final ({bool genre, bool added}) room;
  final RowFacts facts;
  final VoidCallback onTap;
  final bool? chosen;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    final quiet = textStyle(color: Tone.silver, height: 1.3);
    Widget line(String t, {bool right = false}) => Text(
      t,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      textAlign: right ? TextAlign.right : null,
      style: quiet,
    );
    final ep = facts.episode;
    final part = facts.part;
    final progress = facts.watched
        ? Row(
            children: [
              const Icon(Icons.check_circle, size: 16, color: Tone.print),
              const SizedBox(width: Space.s1),
              Flexible(child: line('Watched')),
            ],
          )
        : ep != null
        ? line('S${ep.season} E${ep.episode}')
        : part != null
        ? Row(
            children: [
              Expanded(
                child: Container(
                  height: 3,
                  color: Tone.rule,
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: part,
                    child: const ColoredBox(color: Tone.print),
                  ),
                ),
              ),
              if (part > 0) ...[
                const SizedBox(width: Space.s2),
                Text('${(part * 100).round()}%', style: quiet),
              ],
            ],
          )
        : const SizedBox.shrink();
    return Semantics(
      checked: chosen,
      child: Tap(
        // As a poster: a TV's Back lands on the row it opened (home/widgets.dart).
        onTap: () {
          if (chosen == null) noteCardOpened(context, m.slug);
          onTap();
        },
        autofocus: chosen == null && takesFocusBack(m.slug),
        onHold: chosen == null ? () => showPosterOptions(context, m) : null,
        label: '${m.title}${chosen == true ? ', chosen' : ''}',
        ring: 0,
        builder: (_, hover) => Container(
          padding: const EdgeInsets.symmetric(vertical: Space.s3),
          decoration: BoxDecoration(
            color: hover ? const Color(0x0DFFFFFF) : null,
            border: const Border(bottom: BorderSide(color: Tone.rule)),
          ),
          child: Row(
            children: _cells(
              ticking: chosen != null,
              room: room,
              tick: chosen == null ? null : TickBox(on: chosen!),
              title: Row(
                children: [
                  SizedBox(width: 56, child: PosterOrCard(movie: m, width: 56)),
                  const SizedBox(width: Space.s4),
                  Expanded(
                    child: WordFit(
                      m.title,
                      lines: 2,
                      style: textStyle(weight: 600, height: 1.3).copyWith(
                        decoration: hover ? TextDecoration.underline : TextDecoration.none,
                        decorationColor: Tone.print,
                      ),
                    ),
                  ),
                ],
              ),
              credit: line((m.director.isNotEmpty ? m.director : m.cast).take(2).join(', ')),
              genre: WordFit('', parts: [for (final g in m.genres) genreLabel(g)], style: quiet),
              progress: progress,
              year: line(m.year == null ? '' : '${m.year}', right: true),
              // "327 episodes" on one line, never broken over two.
              length: line(m.extent, right: true),
              added: line(facts.added == null ? '' : dayLabel(facts.added!), right: true),
            ),
          ),
        ),
      ),
    );
  }
}

// A row in Select mode on a narrower window's list: a box to tick, the poster and the name.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({super.key, required this.movie, required this.on, required this.onTap});

  final data.Title movie;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: on,
    child: Tap(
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
            TickBox(on: on),
            const SizedBox(width: Space.s4),
            SizedBox(width: 44, child: PosterOrCard(movie: movie, width: 44)),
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
    ),
  );
}
