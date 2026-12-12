// Franchise folders: one folder's films in the order they came out, and every folder.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/hidden.dart' show HiddenTitles;
import '../design/picture.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show MoreText;
import '../shell/router.dart';
import 'browse_page.dart';
import 'list_toolbar.dart';

class FranchisePage extends StatefulWidget {
  const FranchisePage({super.key, required this.id, required this.router});

  final String id;
  final AppRouter router;

  @override
  State<FranchisePage> createState() => _FranchisePageState();
}

class _FranchisePageState extends State<FranchisePage> {
  // The folder and its films offered (those with a source), read again when the catalogue or the
  // titles with no source change.
  data.Franchise? get folder {
    _read();
    return _folder;
  }

  List<data.Title> get films {
    _read();
    return _films;
  }

  void _read() {
    final from = (app.catalogue, HiddenTitles.shared.generation);
    if (from == _readFrom) return;
    _readFrom = from;
    final f = _folder = app.catalogue.franchise(widget.id);
    _films = f == null ? const [] : app.catalogue.titlesAt(f.films);
  }

  data.Franchise? _folder;
  List<data.Title> _films = const [];
  (data.Catalogue, int)? _readFrom;

  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
    HiddenTitles.shared.addListener(refresh);
    app.catalogueChanged.addListener(refresh);
  }

  @override
  void dispose() {
    app.store.removeListener(refresh);
    HiddenTitles.shared.removeListener(refresh);
    app.catalogueChanged.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final f = folder;
    if (f == null) {
      return SliverToBoxAdapter(
        child: PageHeading(
          title: 'No such franchise',
          phoneTitle: true,
          intro: Intro(
            'The catalogue no longer has it.',
            action: 'Browse films',
            onAction: () => widget.router.go('/movies'),
          ),
        ),
      );
    }
    final saved = app.store.list.contains(f.slug);
    final width = MediaQuery.sizeOf(context).width;
    final phone = width <= phoneWidth;
    final line = Intro(
      '${films.length} film${films.length == 1 ? '' : 's'}, in the order they came out.',
    );
    // The folder's own words, when the catalogue has them (TMDB's collection's): a phone shows
    // the first few lines, and the rest on "More".
    final overview = f.overview;
    final words = overview == null
        ? null
        : phone
        ? MoreText(overview, style: textStyle(size: TypeSize.fs17, height: 1.55))
        : Text(overview, style: textStyle(size: TypeSize.fs17, height: 1.55));
    return SliverMainAxisGroup(
      slivers: [
        if (f.backdrop != null) SliverToBoxAdapter(child: _Backdrop(f.backdrop!)),
        SliverToBoxAdapter(
          child: PageHeading(
            title: f.name,
            phoneTitle: true,
            bottom: Space.s5,
            intro: words == null
                ? line
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      words,
                      const SizedBox(height: Space.s4),
                      line,
                    ],
                  ),
          ),
        ),
        // One row under the summary: the folder in My list or not, and List | Posters.
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(bottom: phone ? Space.s5 : Space.s6),
            child: ListToolbar(
              tools: [
                ToolButton(
                  label: 'My list',
                  icon: saved ? Icons.bookmark : Icons.bookmark_border,
                  withIcon: true,
                  on: saved,
                  onTap: () => app.store.toggleList(f.slug),
                ),
                if (films.isNotEmpty) viewTool(context),
              ],
            ),
          ),
        ),
        IndexSliver(
          movies: films,
          kind: 'movies',
          router: widget.router,
          switchable: false,
          empty: 'None of its films are in the catalogue now.',
        ),
      ],
    );
  }
}

// A folder's wide picture above its name, within the page's margins and at most 960 wide. Asked
// for at TMDB's address, which the picture loader turns into Watcher's own picture service's.
class _Backdrop extends StatelessWidget {
  const _Backdrop(this.path);

  final String path;

  static const _widest = 960.0;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final shown = min(width - 2 * g, _widest);
    final pixels = (shown * MediaQuery.devicePixelRatioOf(context)).round();
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.s8, g, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: shown,
          child: Picture(
            url: data.imageUrl(path, pixels > 780 ? 1280 : 780),
            aspect: 16 / 9,
            decodeWidth: pixels,
            eager: true,
          ),
        ),
      ),
    );
  }
}

// Every franchise folder, most popular in this country first: the Franchises shelf's whole list.
class FranchisesPage extends StatelessWidget {
  const FranchisesPage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final folders = app.catalogue.folderCards(app.store.region);
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: PageHeading(
            title: 'Franchises',
            intro: Intro(
              folders.isEmpty
                  ? 'This catalogue has no franchises yet.'
                  : '${folders.length} film universes and series, each in one folder.',
            ),
          ),
        ),
        IndexSliver(
          movies: folders,
          kind: 'movies',
          router: router,
          empty: 'They arrive with the next catalogue.',
        ),
      ],
    );
  }
}
