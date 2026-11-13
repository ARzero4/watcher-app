// Home, as src/pages/Home.jsx and Hero.jsx.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show imageUrl, posterUrl;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/streams.dart' show watchHref;
import '../shell/header.dart' show phoneBarSpace;
import '../shell/router.dart';
import 'for_you.dart';
import 'shelves.dart';
import 'widgets.dart';

const _featured = 'interstellar-2014';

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

class FeaturedTitle extends StatelessWidget {
  const FeaturedTitle({super.key, required this.movie, required this.router});

  final data.Title movie;
  final AppRouter router;

  // A phone opens on the picture, from the very top under the wordmark and the chips, then the
  // title with Play and My list right under it, and a few lines about it.
  Widget phonePage(BuildContext context, Widget open) {
    final width = MediaQuery.sizeOf(context).width;
    final inList = app.store.list.contains(movie.slug);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter(width), 0, gutter(width), Space.s8),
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
          FilmTitle(movie.title),
          const SizedBox(height: Space.s4),
          Wrap(
            spacing: Space.s6,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PlayButton(onTap: () => router.go(watchHref(movie.slug, null))),
              LinkButton(
                label: inList ? 'Remove from my list' : 'Add to my list',
                onTap: () => app.store.toggleList(movie.slug),
              ),
            ],
          ),
          const SizedBox(height: Space.s4),
          if (movie.directedBy.isNotEmpty)
            Text(movie.directedBy, style: textStyle(weight: 500, height: 1.35)),
          if (movie.cast.isNotEmpty)
            Text(
              'With ${movie.cast.take(2).join(' and ')}',
              style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
            ),
          if (movie.hasArt && movie.overview != null) ...[
            const SizedBox(height: Space.s3),
            MoreText(
              movie.overview!,
              lines: 3,
              style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.5),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    final g = gutter(size.width);
    // A phone's picture runs the screen's width.
    final pixels = (size.width * (phone ? 1 : 0.58) * MediaQuery.devicePixelRatioOf(context))
        .round();
    final inList = app.store.list.contains(movie.slug);
    final frame = movie.backdrop != null
        ? Picture(
            url: imageUrl(movie.backdrop!, pixels > 780 ? 1280 : 780),
            aspect: 16 / 9,
            decodeWidth: pixels,
            eager: true,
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
          FilmTitle(movie.title),
          const SizedBox(height: Space.s5),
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
              child: Text(movie.overview!, style: textStyle(color: Tone.silver)),
            ),
          ],
          const SizedBox(height: Space.s5),
          Wrap(
            spacing: Space.s6,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PlayButton(onTap: () => router.go(watchHref(movie.slug, null))),
              LinkButton(
                label: inList ? 'Remove from my list' : 'Add to my list',
                onTap: () => app.store.toggleList(movie.slug),
              ),
              if (movie.trailer != null)
                LinkButton(
                  label: 'Watch trailer',
                  onTap: () => openLink(
                    'https://www.youtube.com/watch?v=${Uri.encodeComponent(movie.trailer!)}',
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    final open = Tap(onTap: () => router.go('/title/${movie.slug}'), builder: (_, _) => frame);
    if (phone) return phonePage(context, open);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, Space.s6, g, phone ? Space.s16 : Space.s24),
      child: phone
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                open,
                const SizedBox(height: Space.s6),
                text,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(flex: 7, child: open),
                const SizedBox(width: Space.s10),
                Expanded(flex: 5, child: text),
              ],
            ),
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
  late final data.Title? pick = app.catalogue.title(_featured);
  late String region = app.store.region;
  late data.HomePageData? home = app.catalogue.home(region);

  @override
  void initState() {
    super.initState();
    app.store.addListener(onStore);
    // The shelves made from your own viewing need the whole catalogue, read soon after start.
    app.library.addListener(onLibrary);
  }

  // Made here from what was watched here; nothing until the whole catalogue has been read.
  // Worked out again only when the viewing or the catalogue changes.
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
      like: seed == null ? const [] : alike(seed, rows, app.store),
      fresh: newest(rows),
    );
  }

  void onLibrary() {
    if (mounted) setState(() {});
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final movie = pick;
    final phone = phoneLayout(size);
    final gap = phone ? Space.s8 : Space.s24;
    final moving = home == null ? const <data.Shelf>[] : [...home!.moving, ...home!.rows];
    final latest = app.store.continueWatching.take(7).toList();
    final resume = [for (final p in latest) ?app.catalogue.title(p['slug'] as String)];
    final progress = <String, double>{
      for (final p in latest) p['slug'] as String: (p['time'] as num) / (p['duration'] as num),
    };
    final (:seed, :like, :fresh) = yours;
    void open(data.Title m) => widget.router.go(data.hrefOf(m));
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (movie != null)
          Positioned(
            top: -widget.top,
            left: 0,
            right: 0,
            child: Spill(movie: movie, height: (size.height * 0.8).clamp(0.0, 760.0)),
          ),
        MovingShelves(
          key: ValueKey(region),
          router: widget.router,
          shelves: moving,
          head: movie == null
              ? SizedBox(height: phone ? phoneBarSpace(context) + Space.s6 : Space.s24)
              : FeaturedTitle(movie: movie, router: widget.router),
          between: [
            if (resume.isNotEmpty) ...[
              CardShelf(
                title: 'Continue watching',
                movies: resume,
                progress: progress,
                onOpen: (m) => widget.router.go(data.hrefOf(m)),
              ),
              SizedBox(height: gap),
            ],
            if (like.length >= 4) ...[
              CardShelf(title: 'Because you watched ${seed!.title}', movies: like, onOpen: open),
              SizedBox(height: gap),
            ],
            if (fresh.length >= 4) ...[
              CardShelf(title: 'New on Watcher', movies: fresh, onOpen: open),
              SizedBox(height: gap),
            ],
          ],
        ),
      ],
    );
  }
}
