// Home, as src/pages/Home.jsx and Hero.jsx.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../android/host.dart' show AndroidHost;
import '../browse/person_page.dart' show directorsYouLike;
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show imageUrl, posterUrl;
import '../design/picture.dart';
import '../design/tap.dart';
import '../data/filters.dart' show genreLabel;
import '../data/store.dart';
import '../data/ui_memory.dart';
import '../design/tokens.dart';
import '../player/net_speed.dart' show dataSaverOn, network;
import '../player/streams.dart' show watchHref;
import '../title/title_page.dart' show episodeName, formatClock, upNext;
import '../shell/header.dart' show phoneBarSpace;
import '../shell/router.dart';
import 'continue_shelf.dart';
import 'for_you.dart';
import 'shelves.dart';
import 'widgets.dart';

// The title at the top of Home for anyone who hasn't chosen their own: the owner's favourite.
const featuredSlug = 'interstellar-2014';

// The title's own colours spilling into the page: its poster, blurred past recognition,
// glowing behind the top of the page and fading into black. The poster covers the band grown
// by 1.3 about its middle, at 0.42 opacity, saturated and blurred (80). That's worked out once,
// an eighth of the size, when the poster arrives or the band changes size, and shown stretched:
// the same glow, without blurring the top of the page again at every frame.
class Spill extends StatefulWidget {
  const Spill({super.key, required this.movie, required this.height});

  final data.Title movie;
  final double height;

  @override
  State<Spill> createState() => _SpillState();
}

const _spillScale = 8;
const _spillGrow = 1.3;

class _SpillState extends State<Spill> {
  ImageStream? stream;
  late final listener = ImageStreamListener((info, _) {
    if (!mounted) return info.image.dispose();
    setState(() {
      poster?.dispose();
      poster = info.image;
      forget();
    });
  }, onError: (_, _) {});
  ui.Image? poster;
  ui.Image? glow;
  Size? glowFor;

  String? get url {
    final poster = widget.movie.poster, backdrop = widget.movie.backdrop;
    if (poster != null) return posterUrl(poster, 92);
    return backdrop == null ? null : imageUrl(backdrop, 300);
  }

  void watch() {
    final url = this.url;
    final next = url == null
        ? null
        : NetPicture(url).resolve(createLocalImageConfiguration(context));
    if (next?.key != null && next?.key == stream?.key) return;
    stream?.removeListener(listener);
    stream = next?..addListener(listener);
  }

  void forget() {
    glow?.dispose();
    glow = null;
    glowFor = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    watch();
  }

  @override
  void didUpdateWidget(Spill old) {
    super.didUpdateWidget(old);
    if (old.movie.poster == widget.movie.poster && old.movie.backdrop == widget.movie.backdrop) {
      return;
    }
    poster?.dispose();
    poster = null;
    forget();
    watch();
  }

  @override
  void dispose() {
    stream?.removeListener(listener);
    poster?.dispose();
    forget();
    super.dispose();
  }

  // The glow for a band of [size], over the whole of the poster grown by [_spillGrow].
  static ui.Image _glow(ui.Image poster, Size size) {
    final w = max(1, (size.width * _spillGrow / _spillScale).round());
    final h = max(1, (size.height * _spillGrow / _spillScale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.saveLayer(
      bounds,
      Paint()
        ..imageFilter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(sigmaX: 80 / _spillScale, sigmaY: 80 / _spillScale),
          inner: saturate(1.5),
        ),
    );
    paintImage(
      canvas: canvas,
      rect: bounds,
      image: poster,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      opacity: 0.42,
    );
    canvas.restore();
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    return image;
  }

  @override
  Widget build(BuildContext context) {
    if (url == null) return const SizedBox.shrink();
    return SizedBox(
      height: widget.height,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final poster = this.poster;
                if (poster == null || !box.hasBoundedWidth) return const SizedBox.shrink();
                final size = Size(box.maxWidth, widget.height);
                if (glow == null || glowFor != size) {
                  glow?.dispose();
                  glow = _glow(poster, size);
                  glowFor = size;
                }
                return OverflowBox(
                  minWidth: size.width * _spillGrow,
                  maxWidth: size.width * _spillGrow,
                  minHeight: size.height * _spillGrow,
                  maxHeight: size.height * _spillGrow,
                  child: RawImage(
                    image: glow,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                  ),
                );
              },
            ),
            // The fade into the black page is painted over the glow rather than masked out of
            // it, as it always has been.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color.fromRGBO(0, 0, 0, 0.45), Tone.screen],
                  stops: [0, 0.45, 1],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// What the hero's Play does, and says: where a film or series was left ("Resume at 1:12:30",
// with how far along), the next episode ("Play S2 E4"), "Watch again" once it's been watched,
// or Play.
({String label, String href, double? part}) heroPlay(data.Title m, Store store) {
  for (final p in store.continueWatching) {
    if (p['slug'] != m.slug) continue;
    final ep = p['ep'] as String?;
    final duration = (p['duration'] as num).toDouble();
    final time = (p['time'] as num).toDouble();
    if (ep != null && upNext(p)) {
      return (label: 'Play ${episodeName(ep)}', href: watchHref(m.slug, ep), part: null);
    }
    final where = ep == null ? '' : '${episodeName(ep)} ';
    return (
      label: 'Resume ${where}at ${formatClock(time)}',
      href: watchHref(m.slug, ep),
      part: duration > 0 ? (time / duration).clamp(0.0, 1.0) : null,
    );
  }
  if (store.watched(m.slug) || (!m.series && store.finished(m.slug))) {
    return (label: 'Watch again', href: watchHref(m.slug, null, {'t': '0'}), part: null);
  }
  return (label: 'Play', href: watchHref(m.slug, null), part: null);
}

// The hero's facts on one line: year, length, rating and genres.
String heroFacts(data.Title m, data.Title? row) {
  final length = m.series
      ? (m.seasons != null && m.seasons! > 0
            ? '${m.seasons} season${m.seasons == 1 ? '' : 's'}'
            : m.extent)
      : m.runtime != null && m.runtime! > 0
      ? (m.runtime! >= 60
            ? '${m.runtime! ~/ 60} h${m.runtime! % 60 == 0 ? '' : ' ${m.runtime! % 60} min'}'
            : '${m.runtime} min')
      : '';
  return [
    if (m.year != null) '${m.year}',
    if (length.isNotEmpty) length,
    if (row != null && row.scoreLabel.isNotEmpty) '★ ${row.scoreLabel}',
    ...m.genres.take(3).map(genreLabel),
  ].join(' · ');
}

// The title's own lettering, where the catalogue has it, instead of the name in type.
class TitleArt extends StatelessWidget {
  const TitleArt({super.key, required this.movie, required this.height, this.most});

  final data.Title movie;
  final double height;
  // The largest the name in type may be (FilmTitle.most).
  final double? most;

  @override
  Widget build(BuildContext context) {
    final logo = movie.record?['logo'];
    final named = FilmTitle(movie.title, most: most);
    if (logo is! String || logo.isEmpty) return named;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height, maxWidth: 480),
      child: Image(
        image: NetPicture(imageUrl(logo, 500)),
        fit: BoxFit.contain,
        alignment: Alignment.centerLeft,
        semanticLabel: movie.title,
        errorBuilder: (_, _, _) => named,
        frameBuilder: (_, child, frame, sync) => frame == null && !sync ? named : child,
      ),
    );
  }
}

// The hero on a computer: the picture beside its words, 52 to 48, with a gap between.
const _pictureFlex = 13, _textFlex = 12;
const _picture = _pictureFlex / (_pictureFlex + _textFlex);
const heroGap = Space.s12;

// The hero's picture, coming alive after a few seconds: it drifts slowly in, once, and stays.
// Not on a phone, with Data Saver or on mobile data, when less motion is asked for, or while the
// keyboard or a remote is on the hero.
class _Drift extends StatefulWidget {
  const _Drift({required this.child, required this.still});

  final Widget child;
  final bool still;

  @override
  State<_Drift> createState() => _DriftState();
}

class _DriftState extends State<_Drift> with SingleTickerProviderStateMixin {
  late final drift = AnimationController(vsync: this, duration: const Duration(seconds: 40));
  Timer? wait;

  bool get calm =>
      widget.still ||
      (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
      dataSaverOn.value ||
      network.value.mobile;

  void start() {
    wait?.cancel();
    if (calm || drift.isCompleted) return;
    wait = Timer(const Duration(seconds: 4), () {
      if (mounted && !calm) drift.forward();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    start();
  }

  @override
  void didUpdateWidget(_Drift old) {
    super.didUpdateWidget(old);
    if (widget.still) {
      drift.stop();
      wait?.cancel();
    } else if (old.still) {
      start();
    }
  }

  @override
  void dispose() {
    wait?.cancel();
    drift.dispose();
    super.dispose();
  }

  // Its own layer: for the 40 s it drifts, only the picture is drawn again at each frame, not the
  // whole of Home around it.
  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ClipRect(
      child: AnimatedBuilder(
        animation: drift,
        child: widget.child,
        builder: (_, child) {
          final t = Curves.easeInOut.transform(drift.value);
          return Transform.scale(
            scale: 1 + 0.06 * t,
            alignment: const Alignment(0.4, -0.2),
            child: child,
          );
        },
      ),
    ),
  );
}

class FeaturedTitle extends StatefulWidget {
  const FeaturedTitle({super.key, required this.movie, required this.router});

  final data.Title movie;
  final AppRouter router;

  @override
  State<FeaturedTitle> createState() => _FeaturedTitleState();
}

class _FeaturedTitleState extends State<FeaturedTitle> {
  // The keyboard's or a remote's focus is on the hero: its picture stands still.
  bool focused = false;

  data.Title get movie => widget.movie;
  AppRouter get router => widget.router;

  Widget get progressLine {
    final part = heroPlay(movie, app.store).part;
    if (part == null) return const SizedBox.shrink();
    return Container(
      width: 220,
      height: 3,
      margin: const EdgeInsets.only(top: Space.s3),
      color: Tone.rule,
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: part,
        child: Container(color: Tone.print),
      ),
    );
  }

  List<Widget> actions({bool trailer = true}) {
    final inList = app.store.list.contains(movie.slug);
    final play = heroPlay(movie, app.store);
    return [
      // A TV opens Home with Play focused: OK plays at once.
      PlayButton(label: play.label, autofocus: onTv, onTap: () => router.go(play.href)),
      LinkButton(
        label: inList ? 'Remove from my list' : 'Add to my list',
        onTap: () => app.store.toggleList(movie.slug),
      ),
      // Left out on a TV with nothing to play a trailer.
      if (trailer && movie.trailer != null && AndroidHost.linksOpen)
        LinkButton(
          label: 'Watch trailer',
          onTap: () =>
              openLink('https://www.youtube.com/watch?v=${Uri.encodeComponent(movie.trailer!)}'),
        ),
    ];
  }

  String get facts => heroFacts(movie, app.library.bySlug[movie.slug]);

  // A phone opens on the picture, from the very top under the wordmark and the chips, then the
  // title with Play and My list right under it, and its facts: short, so the first shelf shows
  // without scrolling.
  Widget phonePage(BuildContext context, Widget open) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter(width), 0, gutter(width), Space.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (movie.backdrop != null)
            SizedBox(
              height: width * 9 / 16,
              child: OverflowBox(minWidth: width, maxWidth: width, child: open),
            )
          else
            Padding(
              padding: EdgeInsets.only(top: phoneBarSpace(context)),
              child: open,
            ),
          const SizedBox(height: Space.s4),
          TitleArt(movie: movie, height: 72),
          if (facts.isNotEmpty) ...[
            const SizedBox(height: Space.s2),
            Text(
              facts,
              style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
            ),
          ],
          const SizedBox(height: Space.s4),
          Wrap(
            spacing: Space.s6,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: actions(trailer: false),
          ),
          progressLine,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    final g = gutter(size.width);
    // A phone's picture runs the screen's width; a computer's takes about half of it (_picture).
    final pixels = (size.width * (phone ? 1 : _picture) * MediaQuery.devicePixelRatioOf(context))
        .round();
    final Widget frame = movie.backdrop != null
        ? _Drift(
            still: phone || focused,
            child: Picture(
              url: imageUrl(movie.backdrop!, pixels > 780 ? 1280 : 780),
              aspect: 16 / 9,
              decodeWidth: pixels,
              eager: true,
            ),
          )
        : movie.poster != null
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            // Decoded at the size it shows, at most 420 wide, not the file's 780.
            child: Picture(
              url: posterUrl(movie.poster!, 780),
              aspect: 2 / 3,
              decodeWidth: min(
                780,
                min(420 * MediaQuery.devicePixelRatioOf(context), pixels.toDouble()).round(),
              ),
              eager: true,
            ),
          )
        : Intertitle(movie: movie);
    final text = Padding(
      padding: const EdgeInsets.only(bottom: Space.s2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TitleArt(movie: movie, height: 120, most: heroTitleMost(movie.title.length)),
          if (facts.isNotEmpty) ...[
            const SizedBox(height: Space.s4),
            Text(facts, style: textStyle(color: Tone.silver, height: 1.35)),
          ],
          const SizedBox(height: Space.s4),
          if (movie.directedBy.isNotEmpty)
            Text(
              movie.directedBy,
              style: textStyle(size: TypeSize.fs21, weight: 500, height: 1.35),
            ),
          if (movie.cast.isNotEmpty)
            Text(
              'With ${movie.cast.take(2).join(' and ')}',
              style: textStyle(color: Tone.silver, height: 1.35),
            ),
          if (movie.hasArt && movie.overview != null) ...[
            const SizedBox(height: Space.s5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 44 * 9.1),
              child: Text(
                movie.overview!,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: textStyle(color: Tone.silver),
              ),
            ),
          ],
          const SizedBox(height: Space.s5),
          Wrap(
            spacing: Space.s6,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: actions(),
          ),
          progressLine,
        ],
      ),
    );
    final open = Tap(onTap: () => router.go('/title/${movie.slug}'), builder: (_, _) => frame);
    final Widget page = phone
        ? phonePage(context, open)
        // From the page's left edge to its right, as the header and the shelves: the picture a
        // little wider than the words beside it, a clear gap between.
        : Padding(
            padding: EdgeInsets.fromLTRB(g, Space.s6, g, Space.s24),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(flex: _pictureFlex, child: open),
                const SizedBox(width: heroGap),
                Expanded(flex: _textFlex, child: text),
              ],
            ),
          );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (on) => setState(() => focused = on),
      child: page,
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.router, required this.top});

  final AppRouter router;
  // Where the page starts, below the header.
  final double top;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late String region = app.store.region;
  late data.HomePageData? home = app.catalogue.home(region);

  @override
  void initState() {
    super.initState();
    app.store.addListener(onStore);
    // The shelves made from your own viewing need the whole catalogue, read soon after start.
    app.library.addListener(onLibrary);
    // The choice of what the top of Home shows (Settings).
    app.memory.addListener(onLibrary);
  }

  // Made here from what was watched here; nothing until the whole catalogue has been read.
  // Worked out again only when the viewing or the catalogue changes. Enough of each for a
  // moving shelf.
  ({data.Title? seed, List<data.Title> like, List<data.Title> fresh}) _yours = (
    seed: null,
    like: const [],
    fresh: const [],
  );
  (int, int)? _yoursFor;

  ({data.Title? seed, List<data.Title> like, List<data.Title> fresh}) get yours {
    final rows = app.library.rows;
    if (rows == null) return (seed: null, like: const [], fresh: const []);
    final key = (app.store.shape, app.library.version);
    if (key == _yoursFor) return _yours;
    _yoursFor = key;
    final seed = lastWatched(app.store, app.library.bySlug);
    return _yours = (
      seed: seed,
      like: seed == null ? const [] : alike(seed, rows, app.store, most: 24),
      fresh: newest(rows, most: 24),
    );
  }

  // The title at the top: one of the person's favourites, a day each (Interstellar for anyone
  // who hasn't chosen one), or as chosen in Settings, a pick from For you or something new,
  // a day each too.
  data.Title? get hero {
    final choice = HeroChoice.values.asNameMap()[app.memory.get<String>('hero')];
    final day = DateTime.now().difference(DateTime(2000)).inDays;
    final key = (choice, app.store.shape, app.library.version, day);
    if (key == _heroFor) return _hero;
    _heroFor = key;
    final (:seed, :like, :fresh) = yours;
    final from = switch (choice) {
      HeroChoice.pick => [
        for (final m in like)
          if (!app.store.watched(m.slug)) m.slug,
      ],
      HeroChoice.fresh => [for (final m in fresh) m.slug],
      _ => const <String>[],
    };
    final favourites = app.store.favourites;
    final slugs = from.isNotEmpty
        ? from
        : favourites.isNotEmpty
        ? favourites
        : const [featuredSlug];
    // A title with no source (Title.noSource) is passed over, as a missing one is.
    data.Title? offered(String slug) => switch (app.catalogue.title(slug)) {
      final data.Title m when !m.noSource => m,
      _ => null,
    };
    data.Title? title;
    for (var i = 0; i < slugs.length && title == null; i++) {
      title = offered(slugs[(day + i) % slugs.length]);
    }
    return _hero = title ?? offered(featuredSlug);
  }

  data.Title? _hero;
  Object? _heroFor;

  void onLibrary() {
    if (!mounted) return;
    // Home's shelves as offered now: the titles with no source may have changed with it
    // (data/hidden.dart). Kept by the catalogue, so this costs nothing when nothing changed.
    setState(() => home = app.catalogue.home(region));
  }

  void onStore() {
    if (!mounted) return;
    setState(() {
      if (app.store.region == region) return;
      region = app.store.region;
      home = app.catalogue.home(region);
    });
  }

  @override
  void dispose() {
    app.store.removeListener(onStore);
    app.library.removeListener(onLibrary);
    app.memory.removeListener(onLibrary);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final movie = hero;
    final phone = phoneLayout(size);
    final gap = phone ? Space.s8 : Space.s24;
    final (:seed, :like, :fresh) = yours;
    // Made from your own viewing, they move as the catalogue's shelves do, before them.
    final moving = [
      if (seed != null && like.length >= 4)
        data.Shelf(
          title: 'Because you watched ${seed.title}',
          href: null,
          rows: like,
          id: 'like:${seed.slug}',
        ),
      if (fresh.length >= 4)
        data.Shelf(title: 'New on Watcher', href: null, rows: fresh, id: 'new-on-watcher'),
      if (directorsYouLike() case final mine when mine.length >= 4)
        data.Shelf(title: 'From directors you like', href: null, rows: mine, id: 'directors'),
      if (home != null) ...[...home!.moving, ...home!.rows],
    ];
    final watching = app.store.continueWatching;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (movie != null)
          Positioned(
            top: -widget.top,
            left: 0,
            right: 0,
            // Still once worked out, on a layer of its own, so scrolling never draws it again.
            child: RepaintBoundary(
              child: Spill(movie: movie, height: (size.height * 0.8).clamp(0.0, 760.0)),
            ),
          ),
        MovingShelves(
          key: ValueKey(region),
          router: widget.router,
          shelves: moving,
          // A thumbs down keeps a title off Home's shelves.
          hide: (slug) => app.store.rating(slug) < 0,
          head: movie == null
              ? SizedBox(height: phone ? phoneBarSpace(context) + Space.s6 : Space.s24)
              : FeaturedTitle(key: ValueKey(movie.slug), movie: movie, router: widget.router),
          between: [
            if (watching.isNotEmpty) ...[
              ContinueShelf(places: watching, router: widget.router),
              SizedBox(height: gap),
            ],
          ],
        ),
      ],
    );
  }
}
