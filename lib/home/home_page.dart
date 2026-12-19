// Home, as src/pages/Home.jsx and Hero.jsx.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../android/host.dart' show AndroidHost;
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show imageUrl, posterUrl;
import '../data/coming.dart' show releaseOf;
import '../design/picture.dart';
import '../design/stars.dart';
import '../design/tap.dart';
import '../data/filters.dart' show genreLabel;
import '../data/source_checks.dart';
import '../data/hidden.dart' show HiddenTitles;
import '../data/store.dart';
import '../data/ui_memory.dart';
import '../design/tokens.dart';
import '../input/moves.dart' show SkipFirstMove;
import '../main.dart' show tvOverscan;
import '../player/net_speed.dart' show dataSaverOn, network;
import '../player/streams.dart' show watchHref;
import '../title/title_page.dart' show episodeName, formatClock, upNext;
import '../shell/header.dart' show phoneBarSpace;
import '../shell/router.dart';
import 'continue_shelf.dart';
import 'conveyor.dart' show shelfMargin;
import 'for_you.dart';
import 'shelves.dart';
import 'widgets.dart';

// The title at the top of Home for anyone who hasn't chosen their own: the owner's favourite.
const featuredSlug = defaultHomeFilm;

// Today's pick at the top of Home (A new pick each day), kept while Watcher runs, so coming back
// to Home finds it.
({int day, String slug})? _todays;

// The titles that may go at the top of Home for [choice], best first; the first that can be shown
// there is. A new pick each day: For you's ([like]) less what's been watched, a different one
// first each day. Random: titles that are out, with a picture across the window, in a random
// order. A library row carries neither the picture nor the day it comes out, so each is read
// whole ([whole], catalogue.title) until 8 pass, a few dozen at most. One film: none here, as the
// film itself follows them all (the person's, then Interstellar).
List<String> heroCandidates(
  HeroChoice choice, {
  required Store store,
  required int day,
  List<data.Title> like = const [],
  List<data.Title> rows = const [],
  data.Title? Function(String slug)? whole,
  Random? random,
  DateTime? now,
}) {
  switch (choice) {
    case HeroChoice.film:
      return const [];
    case HeroChoice.pick:
      final unseen = [
        for (final m in like)
          if (!store.watched(m.slug)) m.slug,
      ];
      return [for (var i = 0; i < unseen.length; i++) unseen[(day + i) % unseen.length]];
    case HeroChoice.random:
      final thisYear = (now ?? DateTime.now()).year;
      bool fits(data.Title m) =>
          !m.folder &&
          !m.noSource &&
          store.rating(m.slug) >= 0 &&
          (m.year == null || m.year! <= thisYear);
      // A whole catalogue isn't gone through and shuffled for 48 titles (it held up a frame as
      // the catalogue arrived): that many are drawn at random from it, as a shuffle would give.
      final List<data.Title> pool;
      if (rows.length <= 2000) {
        pool = [
          for (final m in rows)
            if (fits(m)) m,
        ]..shuffle(random);
      } else {
        final draw = random ?? Random();
        final picked = <int>{};
        pool = [];
        for (var tries = 0; pool.length < 48 && tries < 48 * 40; tries++) {
          final i = draw.nextInt(rows.length);
          if (picked.add(i) && fits(rows[i])) pool.add(rows[i]);
        }
      }
      final out = <String>[];
      for (final row in pool.take(48)) {
        final m = whole == null ? row : whole(row.slug);
        if (m != null && m.backdrop != null && releaseOf(m, const [], now: now).out) {
          out.add(m.slug);
          if (out.length == 8) break;
        }
      }
      return out;
  }
}

// The title's own colours spilling into the page: its poster, blurred past recognition,
// glowing behind the top of the page and fading into black. The poster covers the band grown
// by 1.3 about its middle, at 0.42 opacity, toned down and darkened ([spillSaturation],
// [spillBrightness]) so text over it always reads, and blurred (80). That's worked out once,
// an eighth of the size, when the poster arrives or the band changes size, and shown stretched:
// the same glow, without blurring the top of the page again at every frame. Its fade into the
// black page is worked into it too, so the page draws one picture there, not a picture and a
// shade over it; on a phone or a TV the poster is decoded small, as small as the glow needs.
class Spill extends StatefulWidget {
  const Spill({super.key, required this.movie, required this.height});

  final data.Title movie;
  final double height;

  @override
  State<Spill> createState() => _SpillState();
}

const _spillScale = 8;
const _spillGrow = 1.3;
const spillOpacity = 0.42;
// However bright and garish the poster, the glow is never more than this bright: white at most
// [spillBrightness] of itself, at [spillOpacity], over the black page.
const spillSaturation = 0.7, spillBrightness = 0.5;

// The brightest the glow can be behind any text: a white poster's.
Color get spillBrightest {
  final v = (255 * spillBrightness * spillOpacity).round();
  return Color.fromARGB(255, v, v, v);
}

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

  // The picture held for fetching (NetPicture.hold), with no frame of its own to show it.
  String? held;

  void watch() {
    final url = this.url;
    final next = url == null
        ? null
        : ResizeImage.resizeIfNeeded(
            lowPower ? 64 : null,
            null,
            NetPicture(url),
          ).resolve(createLocalImageConfiguration(context));
    if (next?.key != null && next?.key == stream?.key) return;
    stream?.removeListener(listener);
    if (url != held) {
      if (held != null) NetPicture.release(held!);
      held = url;
      if (url != null) NetPicture.hold(url);
    }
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
    if (held != null) NetPicture.release(held!);
    poster?.dispose();
    forget();
    super.dispose();
  }

  // The glow for a band of [size]: the poster covering the band grown by [_spillGrow] about its
  // middle, blurred, and the part of it on the band faded into the page's black at its foot.
  static ui.Image _glow(ui.Image poster, Size size) {
    final w = max(1, (size.width / _spillScale).round());
    final h = max(1, (size.height / _spillScale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final grown = Rect.fromCenter(
      center: bounds.center,
      width: w * _spillGrow,
      height: h * _spillGrow,
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.saveLayer(
      grown,
      Paint()
        ..imageFilter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(sigmaX: 80 / _spillScale, sigmaY: 80 / _spillScale),
          inner: dimmed(spillSaturation, spillBrightness),
        ),
    );
    paintImage(
      canvas: canvas,
      rect: grown,
      image: poster,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      opacity: spillOpacity,
    );
    canvas.restore();
    // The fade into the black page, as a black shade from nothing at the top to 0.45 at 0.45
    // of the way down and the page's own black at the foot: over a black page, the same as
    // taking that much of the glow away.
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF000000), Color.fromRGBO(0, 0, 0, 0.55), Color(0x00000000)],
          stops: [0, 0.45, 1],
        ).createShader(bounds),
    );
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
      width: double.infinity,
      child: LayoutBuilder(
        builder: (context, box) {
          final poster = this.poster;
          if (poster == null || !box.hasBoundedWidth) return const SizedBox.shrink();
          final size = Size(box.maxWidth, widget.height);
          if (glow == null || glowFor != size) {
            glow?.dispose();
            glow = _glow(poster, size);
            glowFor = size;
          }
          return RawImage(image: glow, fit: BoxFit.fill, filterQuality: FilterQuality.medium);
        },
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
  const TitleArt({
    super.key,
    required this.movie,
    required this.height,
    this.most,
    this.maxWidth = 480,
  });

  final data.Title movie;
  final double height, maxWidth;
  // The largest the name in type may be (FilmTitle.most).
  final double? most;

  @override
  Widget build(BuildContext context) {
    final logo = movie.record?['logo'];
    final named = FilmTitle(movie.title, most: most);
    if (logo is! String || logo.isEmpty) return named;
    // Only the lettering is held to [height]: the name in type, shown while it comes or if it
    // can't, takes the lines it needs (large text would otherwise cut it off).
    return Image(
      image: NetPicture(imageUrl(logo, 500)),
      fit: BoxFit.contain,
      alignment: Alignment.centerLeft,
      semanticLabel: movie.title,
      errorBuilder: (_, _, _) => named,
      frameBuilder: (_, child, frame, sync) => frame == null && !sync
          ? named
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: height, maxWidth: maxWidth),
              child: child,
            ),
    );
  }
}

// The black beside a hero with only a poster, on a window wide enough for its margins to be
// empty (wider than the page's 1600): left and right of it, [Space.s6] clear of it, each as its
// left edge and width. None on a narrower window.
List<(double, double)> heroMargins(Size size) {
  final g = gutter(size.width);
  final room = g - Space.s6;
  if (room < Space.s24 || g <= edge(size.width)) return const [];
  return [(0, room), (size.width - room, room)];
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

// The hero on a computer or a TV, with a picture across the window: the picture from the
// window's top, behind the header, fading into the shelves, and the title, its facts and buttons
// over its lower left, on the shelves' left edge. Behind the words a shade, strong enough that
// they read over any picture: white, pale, or garish ([heroShadeUnderText]). The words' colours
// are always Watcher's own, never the picture's.
const heroShadeStrong = 0.86, heroShadeUnderText = 0.72;
// The facts under the title: a light grey that reads on the shade, where the page's silver
// wouldn't.
const heroFactsColor = Color(0xFFD9D7D1);

// The shade across the window: darkest at the left edge, still [heroShadeUnderText] where the
// words end ([share] of the width along), then gone a third of the window further on.
LinearGradient heroShade(double share) => LinearGradient(
  colors: const [
    Color.fromRGBO(0, 0, 0, heroShadeStrong),
    Color.fromRGBO(0, 0, 0, heroShadeUnderText),
    Color(0x00000000),
  ],
  stops: [0, share.clamp(0.0, 1.0), min(1.0, share + 0.33)],
);

// What shows behind the words over a poster of this colour: it under the shade at its lightest.
Color heroBehindText(Color picture) =>
    Color.lerp(picture.withValues(alpha: 1), Tone.screen, heroShadeUnderText)!;

// How tall the hero's picture is, from the window's top: the window's width at 16 by 9, no more
// than most of its height.
double heroHeight(Size size) =>
    min(size.width * 9 / 16, size.height * 0.85).clamp(360.0, 980.0).toDouble();

// How wide the hero's words may run: on a TV, 56% of the screen, so its larger facts stay on one
// line.
double heroTextWidth(double width) => onTv ? width * 0.56 : min(620.0, width * 0.44);

// Where a computer's or a TV's hero has its words: in the middle of the picture's left half,
// halfway down, their lines on one left edge; never nearer the window's edge than the page's
// margin. Their block is as wide as its widest line, up to [heroTextWidth].
const heroWordsAt = Alignment(-0.5, 0);

// How far across the window ([window] wide, [margin] the page's) the words may reach when their
// block is [words] wide at most (as [heroWordsAt] places them), for the shade beside them.
double heroWordsEnd(double window, double margin, double words) =>
    min(window, margin + (window - 2 * margin - words) * (1 + heroWordsAt.x) / 2 + words);

// How far past the page a TV's hero picture reaches: over the margin a TV's pages keep clear of
// its edges (tvOverscan), so the picture fills the screen while the words stay inside it.
EdgeInsets get heroBleed => onTv ? tvOverscan : EdgeInsets.zero;

// The wide hero's frame: [picture] across the window from its very top ([top] above the page,
// behind the header), shaded, fading into the page at its foot, and [words] over its lower left
// on the shelves' left edge, no wider than [heroTextWidth].
class HeroBand extends StatelessWidget {
  const HeroBand({
    super.key,
    required this.picture,
    required this.words,
    required this.top,
    this.label,
    this.onOpen,
    this.wordsWidth,
    this.bleed,
    this.buttons = true,
  });

  final Widget picture, words;
  // Whether [words] hold buttons (Play): then the arrows never land on the picture, which shows
  // no ring, from them (Up from Play); a click or tap on it still opens.
  final bool buttons;
  final double top;
  // What a tap on the picture opens, and what it's read out as; with none, the picture is just a
  // picture (a title's own page).
  final String? label;
  final VoidCallback? onOpen;
  // How wide the words may run: [heroTextWidth] unless given (a title page's TV, up to 640).
  final double? wordsWidth;
  // How far past the page the picture reaches: [heroBleed] unless given (a TV's overscan).
  final EdgeInsets? bleed;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // On the shelves' own edge margin, which on a very wide window is nearer the edge than the
    // page's (shelfMargin).
    final g = shelfMargin(size.width, bleed: true);
    final width = wordsWidth ?? heroTextWidth(size.width);
    final bleed = this.bleed ?? heroBleed;
    // Measured over the whole picture, which on a TV reaches past the page.
    final share =
        (heroWordsEnd(size.width, g, width) + bleed.left) / (size.width + bleed.horizontal);
    final open = onOpen;
    // The fade into the shelves at its foot takes the picture and its shade away to nothing,
    // rather than painting black over them: the shelves' coloured trail behind the page shows
    // through as it goes, where a black foot met it in a hard line.
    Widget layers(BuildContext _, bool _) => ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (box) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
        stops: [0, 0.55, 1],
      ).createShader(box),
      // Short of the mask's foot: scrolled to part of a pixel, the row the foot crosses was
      // drawn unfaded, a bright line under the hero.
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Stack(
          fit: StackFit.expand,
          children: [
            picture,
            // The header's words over its top.
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color.fromRGBO(0, 0, 0, 0.6), Color(0x00000000)],
                  stops: [0, 0.24],
                ),
              ),
            ),
            DecoratedBox(decoration: BoxDecoration(gradient: heroShade(share))),
          ],
        ),
      ),
    );
    final shaded = open == null
        ? layers(context, false)
        // The first arrow press goes to the hero's buttons, not to the picture behind the header.
        : SkipFirstMove(
            child: ExcludeFocusTraversal(
              excluding: buttons,
              child: Tap(label: label, onTap: open, ring: 0, builder: layers),
            ),
          );
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: max(0.0, heroHeight(size) - top),
        minWidth: size.width,
      ),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: AlignmentDirectional.centerStart,
        children: [
          Positioned(
            top: -top - bleed.top,
            left: -bleed.left,
            right: -bleed.right,
            bottom: 0,
            child: shaded,
          ),
          // Taller words than the picture's own height make it taller, so they stay on it.
          Padding(
            padding: EdgeInsets.fromLTRB(g, Space.s8, g, Space.s8),
            child: Align(
              alignment: heroWordsAt,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: width),
                child: words,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FeaturedTitle extends StatefulWidget {
  const FeaturedTitle({super.key, required this.movie, required this.router, this.top = 0});

  final data.Title movie;
  final AppRouter router;
  // How far above the page the window starts: the header, which the picture runs behind.
  final double top;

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
      // A TV opens Home with Play focused: OK plays at once. Not when Back brings the focus back
      // to the card it left from, which would find Play holding it.
      PlayButton(label: play.label, autofocus: pageTakesFocus, onTap: () => router.go(play.href)),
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

  void openDetails() => router.go('/title/${movie.slug}');

  // A phone opens on the picture, under the wordmark and the chips rather than beneath them,
  // then the title with Play and My list right under it, and its facts: short, so the first
  // shelf shows without scrolling.
  Widget phonePage(BuildContext context, Widget open) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter(width), phoneBarSpace(context), gutter(width), Space.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Sideways, no more than 60% of the screen's height, so the title and Play show too.
          if (movie.backdrop != null)
            SizedBox(
              height: min(width * 9 / 16, MediaQuery.sizeOf(context).height * 0.6),
              child: OverflowBox(
                minWidth: width,
                maxWidth: width,
                child: ClipRect(child: open),
              ),
            )
          else
            open,
          const SizedBox(height: Space.s4),
          TitleArt(movie: movie, height: 56, maxWidth: width * 0.7),
          if (facts.isNotEmpty) ...[
            const SizedBox(height: Space.s2),
            Text(
              facts,
              style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
            ),
          ],
          const SizedBox(height: Space.s4),
          // Play and My list on one row: My list a bookmark beside it.
          Wrap(
            spacing: Space.s4,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: phoneActions(),
          ),
          progressLine,
        ],
      ),
    );
  }

  List<Widget> phoneActions() {
    final inList = app.store.list.contains(movie.slug);
    final play = heroPlay(movie, app.store);
    return [
      // "Resume 0:24", "Resume S2 E4 22:00": short enough for My list beside it.
      PlayButton(label: play.label.replaceFirst(' at ', ' '), onTap: () => router.go(play.href)),
      Tap(
        label: 'My list',
        toggled: inList,
        onTap: () => app.store.toggleList(movie.slug),
        builder: (_, hover) => Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
          ),
          child: Icon(
            inList ? Icons.bookmark : Icons.bookmark_add_outlined,
            size: 24,
            color: Tone.print,
          ),
        ),
      ),
    ];
  }

  // The hero across the window (a computer or a TV, a title with a backdrop).
  Widget widePage(BuildContext context, Size size) {
    final pixels = (size.width * MediaQuery.devicePixelRatioOf(context)).round();
    return HeroBand(
      top: widget.top,
      label: '${movie.title}, details',
      onOpen: openDetails,
      picture: _Drift(
        still: focused,
        child: Picture(
          url: imageUrl(movie.backdrop!, pixels > 780 ? 1280 : 780),
          aspect: 16 / 9,
          decodeWidth: pixels,
          eager: true,
          fill: true,
          alignment: const Alignment(0, -0.3),
        ),
      ),
      words: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TitleArt(movie: movie, height: 120, most: heroTitleMost(movie.title.length)),
          if (facts.isNotEmpty) ...[
            const SizedBox(height: Space.s4),
            Text(facts, style: textStyle(color: heroFactsColor, height: 1.35)),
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
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    final g = gutter(size.width);
    final Widget page;
    if (!phone && movie.backdrop != null) {
      page = widePage(context, size);
    } else {
      // A phone's picture runs the screen's width; a computer's takes about half of it.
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
      final open = Tap(
        label: '${movie.title}, details',
        onTap: openDetails,
        builder: (_, _) => frame,
      );
      page = phone
          ? phonePage(context, open)
          // A title with only a poster: the poster beside its words, from the page's left edge
          // to its right, a clear gap between.
          : Stack(
              children: [
                // On a very wide window, a few stars in the margins beside it.
                for (final (left, width) in heroMargins(size))
                  Positioned(left: left, width: width, top: 0, bottom: 0, child: const StarField()),
                Padding(
                  padding: EdgeInsets.fromLTRB(g, Space.s6, g, Space.s24),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(flex: _pictureFlex, child: open),
                      const SizedBox(width: heroGap),
                      Expanded(flex: _textFlex, child: sideText()),
                    ],
                  ),
                ),
              ],
            );
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (on) => setState(() => focused = on),
      child: page,
    );
  }

  // The words beside a poster: over the page's own black and the toned-down glow.
  Widget sideText() => Padding(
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
}

// Home's moving shelves: those made from your own viewing first (enough of each to move), then
// the catalogue's. Every one moves, on a phone, a tablet, a TV and a computer alike; only Continue
// watching, above them, stays still.
List<data.Shelf> homeShelves({
  required data.Title? seed,
  required List<data.Title> like,
  required List<data.Title> fresh,
  required data.HomePageData? home,
}) => [
  if (seed != null && like.length >= 4)
    data.Shelf(
      title: 'Because you watched ${seed.title}',
      href: null,
      rows: like,
      id: 'like:${seed.slug}',
    ),
  if (fresh.length >= 4)
    data.Shelf(title: 'New on Watcher', href: null, rows: fresh, id: 'new-on-watcher'),
  if (home != null) ...[...home.moving, ...home.rows],
];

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
    // The choice of what the top of Home shows (Settings). Only that: the same memory keeps
    // every page's scroll place too, saved as Home scrolls.
    heroChoice = heroChoiceIn(app.memory);
    app.memory.addListener(onMemory);
    // The titles with no source changed (data/hidden.dart), before the whole catalogue is read
    // too: what Home offers is worked out again.
    HiddenTitles.shared.addListener(onLibrary);
    // Once Home has drawn and settled, Continue watching's first lists are asked for ahead.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) askContinue = Timer(continueAsksAfter, askContinueAhead);
    });
  }

  Timer? askContinue;

  // Made here from what was watched here; nothing until the whole catalogue has been read.
  // Worked out again only when the viewing or the catalogue changes. Enough of each for a
  // moving shelf.
  ({data.Title? seed, List<data.Title> like, List<data.Title> fresh}) _yours = (
    seed: null,
    like: const [],
    fresh: const [],
  );
  (int, int)? _yoursFor;

  // Worked out a few milliseconds at a time (for_you.dart's alikeLater, newestLater): read in one
  // go, the whole catalogue held a frame up as it arrived (50 ms on a computer, longer on a
  // phone), a skip in every moving shelf. The shelves as they were stay until the new ones are
  // ready.
  ({data.Title? seed, List<data.Title> like, List<data.Title> fresh}) get yours {
    final rows = app.library.rows;
    if (rows == null) return (seed: null, like: const [], fresh: const []);
    final key = (app.store.shape, app.library.version);
    if (key == _yoursFor) return _yours;
    if (key != _yoursAsked) {
      _yoursAsked = key;
      unawaited(_workOutYours(key, rows));
    }
    return _yours;
  }

  (int, int)? _yoursAsked;

  Future<void> _workOutYours((int, int) key, List<data.Title> rows) async {
    bool still() => mounted && _yoursAsked == key;
    final seed = lastWatched(app.store, app.library.bySlug);
    final like = seed == null
        ? const <data.Title>[]
        : await alikeLater(seed, rows, app.store, most: 24, still: still);
    if (like == null) return;
    final fresh = await newestLater(rows, most: 24, still: still);
    if (fresh == null || !still()) return;
    setState(() {
      _yours = (seed: seed, like: like, fresh: fresh);
      _yoursFor = key;
    });
  }

  // The title at the top, as chosen in Settings: the one film (Interstellar until the person
  // chooses their own), a pick from For you kept all day, or a random title kept for this visit.
  // A pick or a random one stays through My list, Play and the rest, so it never changes under
  // the pointer; only one that can't be shown now (no source, marked Not for me, gone from the
  // catalogue) gives way.
  data.Title? get hero {
    final store = app.store;
    final choice = heroChoiceIn(app.memory);
    final film = store.homeFilm ?? featuredSlug;
    final day = DateTime.now().difference(DateTime(2000)).inDays;
    final key = (
      choice,
      film,
      store.shape,
      app.library.version,
      day,
      HiddenTitles.shared.generation,
    );
    if (key == _heroFor) return _hero;
    _heroFor = key;
    bool shows(data.Title? m) => m != null && !m.noSource && store.rating(m.slug) >= 0;
    final kept = switch (choice) {
      HeroChoice.pick when _todays?.day == day => _todays!.slug,
      HeroChoice.random => _visit,
      _ => null,
    };
    if (kept != null) {
      final m = app.catalogue.title(kept);
      if (shows(m)) {
        SourceChecks.shared.seen(m!.slug);
        return _hero = m;
      }
    }
    final from = heroCandidates(
      choice,
      store: store,
      day: day,
      like: choice == HeroChoice.pick ? yours.like : const [],
      rows: choice == HeroChoice.random ? app.library.rows ?? const [] : const [],
      whole: app.catalogue.title,
    );
    // A title with no source (Title.noSource) is passed over, as a missing one is, and asked
    // about again if it's due, so it can come back (data/source_checks.dart).
    final passed = <String>[];
    data.Title? offered(String slug) {
      final m = app.catalogue.title(slug);
      if (m != null && m.noSource) passed.add(m.slug);
      return shows(m) ? m : null;
    }

    data.Title? title;
    for (final slug in [...from, film, featuredSlug]) {
      title = offered(slug);
      if (title != null) break;
    }
    SourceChecks.shared.hiddenNear(passed);
    if (title != null) {
      SourceChecks.shared.seen(title.slug);
      // A pick or a random one is kept once it's what was asked for: once the catalogue's been
      // read and there's one to give.
      if (from.contains(title.slug)) {
        if (choice == HeroChoice.pick) _todays = (day: day, slug: title.slug);
        if (choice == HeroChoice.random) _visit = title.slug;
      }
    }
    return _hero = title;
  }

  // This visit's random title.
  String? _visit;
  data.Title? _hero;
  Object? _heroFor;

  void onLibrary() {
    if (!mounted) return;
    // Home's shelves as offered now: the titles with no source may have changed with it
    // (data/hidden.dart). Kept by the catalogue, so this costs nothing when nothing changed.
    setState(() => home = app.catalogue.home(region));
  }

  // What the top of Home shows, as last read: Home is made again only when it changes.
  late HeroChoice heroChoice;

  void onMemory() {
    final now = heroChoiceIn(app.memory);
    if (now == heroChoice) return;
    heroChoice = now;
    onLibrary();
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
    askContinue?.cancel();
    app.store.removeListener(onStore);
    app.library.removeListener(onLibrary);
    app.memory.removeListener(onMemory);
    HiddenTitles.shared.removeListener(onLibrary);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final movie = hero;
    final phone = phoneLayout(size);
    final gap = shelfGap(size);
    // Under Continue watching, as under a shelf (shelfAfter).
    final after = phone ? gap : shelfAfter;
    final (:seed, :like, :fresh) = yours;
    final moving = homeShelves(seed: seed, like: like, fresh: fresh, home: home);
    final watching = app.store.continueWatching;
    // The picture across a computer's window brings its own colour; the glow is for a phone's
    // page, and a computer's hero with only a poster.
    final glow = movie != null && (phone || movie.backdrop == null);
    final featured = movie == null
        ? SizedBox(height: phone ? phoneBarSpace(context) + Space.s6 : Space.s24)
        : FeaturedTitle(
            key: ValueKey(movie.slug),
            movie: movie,
            router: widget.router,
            top: widget.top,
          );
    // Its cards' options have Not for me, which takes a card off these shelves.
    return OnHome(
      child: MovingShelves(
        key: ValueKey(region),
        router: widget.router,
        shelves: moving,
        // Across the whole window, headings and cards on its edge margin.
        bleed: true,
        // Not for me keeps a title off Home's shelves.
        hide: (slug) => app.store.rating(slug) < 0,
        // A few stars in the black under the last shelf.
        stars: true,
        head: !glow
            ? featured
            : Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    top: -widget.top,
                    left: 0,
                    right: 0,
                    // Still once worked out, under everything on the page, the trails too.
                    child: UnderShelves(
                      child: Spill(movie: movie, height: (size.height * 0.8).clamp(0.0, 760.0)),
                    ),
                  ),
                  featured,
                ],
              ),
        between: [
          // Titles gone from the catalogue aren't shown, so with nothing else there's no
          // shelf, and no gap for one.
          if (watching.any((p) {
            final m = titleOfPlace(p);
            return m != null && waitingOut(p, m);
          })) ...[
            Trailed(
              id: 'continue',
              builder: (trail) =>
                  ContinueShelf(places: watching, router: widget.router, trail: trail),
            ),
            SizedBox(height: after),
          ],
        ],
      ),
    );
  }
}
