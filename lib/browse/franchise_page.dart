// Franchise folders: one folder's films in the order they came out, under the same hero as a
// title page's (title_hero.dart), and every folder.
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/hidden.dart' show HiddenTitles;
import '../design/picture.dart';
import '../design/tokens.dart';
import '../home/home_page.dart' show heroFactsColor;
import '../home/widgets.dart' show FilmTitle, MoreText, heroTitleMost, pageTakesFocus;
import '../shell/header.dart' show phoneBarSpace;
import '../shell/router.dart';
import '../title/title_hero.dart';
import '../title/title_menu.dart';
import 'browse_page.dart';
import 'list_toolbar.dart';

class FranchisePage extends StatefulWidget {
  const FranchisePage({super.key, required this.id, required this.router, this.top = 0});

  final String id;
  final AppRouter router;
  // How far above the page the window starts: the header, which the picture runs behind.
  final double top;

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
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    final count =
        '${films.length} film${films.length == 1 ? '' : 's'}, in the order they came out.';
    final quiet = textStyle(
      size: phone ? TypeSize.fs15 : TypeSize.fs17,
      color: heroFactsColor,
      height: 1.5,
    );
    // Its name, how many films, the folder's own words (TMDB's collection's) when the catalogue
    // has them, the first few lines with the rest on "More", and My list: a title page's words.
    final words = ListenableBuilder(
      listenable: app.store,
      builder: (context, _) {
        final saved = app.store.list.contains(f.slug);
        final list = describe(TitleDo.myList, on: saved);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilmTitle(f.name, most: heroTitleMost(f.name.length)),
            SizedBox(height: phone ? Space.s2 : Space.s3),
            Text(count, style: quiet),
            if (f.overview case final overview?) ...[
              SizedBox(height: phone ? Space.s3 : Space.s4),
              MoreText(overview, style: quiet),
            ],
            SizedBox(height: phone ? Space.s4 : Space.s5),
            TitleActionRow(
              heading: f.name,
              autofocus: pageTakesFocus,
              actions: [
                TitleAction(
                  what: TitleDo.myList,
                  label: list.label,
                  tip: list.tip,
                  icon: list.icon,
                  toggled: list.toggled,
                  lit: saved,
                  act: () => app.store.toggleList(f.slug),
                ),
              ],
            ),
          ],
        );
      },
    );
    final picture = folderPicture(context, f);
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: phone
              ? PhoneTitleHero(picture: picture, words: words, barSpace: phoneBarSpace(context))
              : TitleHero(picture: picture, words: words, top: widget.top),
        ),
        // List | Posters, over the films.
        if (films.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(
                top: phone ? Space.s6 : Space.s4,
                bottom: phone ? Space.s5 : Space.s6,
              ),
              child: ListToolbar(tools: [viewTool(context)]),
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

// The picture behind a folder's words: its backdrop, else its poster blurred, else none.
Widget? folderPicture(BuildContext context, data.Franchise f) {
  final pixels = (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context))
      .round();
  if (f.backdrop case final backdrop?) {
    return Picture(
      url: data.imageUrl(backdrop, pixels > 780 ? 1280 : 780),
      aspect: 16 / 9,
      decodeWidth: pixels,
      eager: true,
      fill: true,
      alignment: const Alignment(0, -0.3),
    );
  }
  if (f.poster case final poster?) {
    return BlurredPoster(
      child: Picture(
        url: data.posterUrl(poster, 342),
        aspect: 2 / 3,
        decodeWidth: 200,
        eager: true,
        fill: true,
      ),
    );
  }
  return null;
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
