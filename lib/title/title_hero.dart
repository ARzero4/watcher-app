// A title page's top, the same hero as Home's (home_page.dart's HeroBand): the picture across the
// window from its very top, behind the header, with Home's shade and fade into the page, and the
// title, its facts, Play and the row of actions over its lower left, on the page's left edge. A
// title with no backdrop has its poster blurred behind a darker shade instead, never an empty
// frame. On a TV the picture reaches past the overscan margin to the screen's edges, the words
// staying inside it. A phone has the picture across the screen under its bar, as Home's, and the
// words below it.
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../data/catalogue.dart' as data;
import '../data/catalogue.dart' show imageUrl, posterUrl;
import '../design/picture.dart';
import '../design/tokens.dart';
import '../home/home_page.dart'
    show heroHeight, heroShade, heroTextWidth, heroWordsAt, heroWordsEnd;
import '../main.dart' show tvOverscan;

// How wide the hero's words run: Home's, and on a TV enough for the row of actions on one line.
double titleWordsWidth(Size window) {
  if (!onTv) return heroTextWidth(window.width);
  final room = window.width - tvOverscan.horizontal - 2 * gutter(window.width);
  return min(640.0, room);
}

// The picture behind the words: the backdrop, else the poster blurred, else none.
Widget? titlePicture(BuildContext context, data.Title m, {double share = 1}) {
  final pixels = (MediaQuery.sizeOf(context).width * share * MediaQuery.devicePixelRatioOf(context))
      .round();
  if (m.backdrop != null) {
    return Picture(
      url: imageUrl(m.backdrop!, pixels > 780 ? 1280 : 780),
      aspect: 16 / 9,
      decodeWidth: pixels,
      eager: true,
      fill: true,
      alignment: const Alignment(0, -0.3),
    );
  }
  if (m.poster != null) return BlurredPoster(url: posterUrl(m.poster!, 342));
  return null;
}

// A poster standing in for a backdrop: blurred past recognition (40), its colours only, under a
// darker shade than a backdrop's, so the words over it read as well. The poster at [url] is
// decoded tiny (a pixel of it about as wide as the blur, so nothing is lost), blurred and shaded
// once at an eighth of the band's size as it arrives, and shown stretched: no blur worked out
// again at every frame, which a phone's or a TV's GPU felt all the while the page moved. [child]
// in its place (tests) is blurred as it's drawn.
class BlurredPoster extends StatelessWidget {
  const BlurredPoster({super.key, this.url, this.child});

  final String? url;
  // A picture covering the band, blurred as it's drawn, where there's no [url].
  final Widget? child;

  static const blur = 40.0;
  static const shade = Color.fromRGBO(0, 0, 0, 0.35);

  @override
  Widget build(BuildContext context) {
    final url = this.url;
    if (url != null) return _BlurredOnce(url: url);
    return RepaintBoundary(
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: blur,
                sigmaY: blur,
                tileMode: TileMode.clamp,
              ),
              child: child,
            ),
            const ColoredBox(color: shade),
          ],
        ),
      ),
    );
  }
}

class _BlurredOnce extends StatefulWidget {
  const _BlurredOnce({required this.url});

  final String url;

  @override
  State<_BlurredOnce> createState() => _BlurredOnceState();
}

class _BlurredOnceState extends State<_BlurredOnce> {
  // Worked out at an eighth of the band's size.
  static const _scale = 8;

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
  ui.Image? blurred;
  Size? blurredFor;
  String? held;

  void watch() {
    // A phone's band is narrow: 32 pixels across are a pixel to about every 12 points, well
    // under the blur. A computer's wide window takes 64.
    final next = ResizeImage(
      NetPicture(widget.url),
      width: lowPower ? 32 : 64,
    ).resolve(createLocalImageConfiguration(context));
    if (stream != null && next.key == stream!.key) return;
    stream?.removeListener(listener);
    if (held != widget.url) {
      if (held != null) NetPicture.release(held!, first: true);
      held = widget.url;
      // The page's main picture: fetched first, as a backdrop would be.
      NetPicture.hold(widget.url, first: true);
    }
    stream = next..addListener(listener);
  }

  void forget() {
    blurred?.dispose();
    blurred = null;
    blurredFor = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    watch();
  }

  @override
  void didUpdateWidget(_BlurredOnce old) {
    super.didUpdateWidget(old);
    if (old.url == widget.url) return;
    poster?.dispose();
    poster = null;
    forget();
    watch();
  }

  @override
  void dispose() {
    stream?.removeListener(listener);
    if (held != null) NetPicture.release(held!, first: true);
    poster?.dispose();
    forget();
    super.dispose();
  }

  static ui.Image _blur(ui.Image poster, Size size) {
    final w = max(1, (size.width / _scale).round());
    final h = max(1, (size.height / _scale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.saveLayer(
      bounds,
      Paint()
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: BlurredPoster.blur / _scale,
          sigmaY: BlurredPoster.blur / _scale,
          tileMode: TileMode.clamp,
        ),
    );
    paintImage(
      canvas: canvas,
      rect: bounds,
      image: poster,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
    );
    canvas.restore();
    canvas.drawRect(bounds, Paint()..color = BlurredPoster.shade);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    return image;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final poster = this.poster;
      if (poster == null || !box.hasBoundedWidth || !box.hasBoundedHeight) {
        // The shade alone until it comes, as it was under a poster still on its way.
        return const ColoredBox(color: BlurredPoster.shade);
      }
      final size = box.biggest;
      if (blurred == null || blurredFor != size) {
        blurred?.dispose();
        blurred = _blur(poster, size);
        blurredFor = size;
      }
      return RawImage(
        image: blurred,
        width: size.width,
        height: size.height,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.medium,
      );
    },
  );
}

// The fade from the header's words at the top to the page at the foot, as Home's hero has.
const _fade = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color.fromRGBO(0, 0, 0, 0.6), Color(0x00000000), Color(0x00000000), Tone.screen],
  stops: [0, 0.24, 0.55, 1],
);

// A computer's or a TV's hero.
class TitleHero extends StatelessWidget {
  const TitleHero({super.key, required this.picture, required this.words, required this.top});

  // Null with no art at all: the words alone, clear of the header.
  final Widget? picture;
  final Widget words;
  // How far above the page the window starts: the header, which the picture runs behind.
  final double top;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final width = titleWordsWidth(size);
    final picture = this.picture;
    if (picture == null) {
      return Padding(
        padding: EdgeInsets.fromLTRB(g, Space.s10, g, 0),
        child: SizedBox(width: width, child: words),
      );
    }
    // A TV's page sits inside the overscan margin: the picture reaches past it to the screen's
    // edges (as far as the window lets it draw).
    final bleed = onTv ? tvOverscan : EdgeInsets.zero;
    final share = (bleed.left + heroWordsEnd(size.width, g, width)) / size.width;
    final shaded = Stack(
      fit: StackFit.expand,
      children: [
        picture,
        const DecoratedBox(decoration: BoxDecoration(gradient: _fade)),
        DecoratedBox(decoration: BoxDecoration(gradient: heroShade(share))),
      ],
    );
    return SizedBox(
      width: double.infinity,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: max(0.0, heroHeight(size) - top - bleed.top)),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: AlignmentDirectional.centerStart,
          children: [
            Positioned(
              top: -top - bleed.top,
              left: -bleed.left,
              right: -bleed.right,
              bottom: 0,
              child: ExcludeSemantics(child: shaded),
            ),
            // Taller words than the picture make it taller, so they stay on it. In the middle of
            // its left half, as Home's (heroWordsAt).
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
      ),
    );
  }
}

// How tall a phone's picture is: the screen's width at 16 by 9, no more than 0.6 of its height
// (a phone held sideways).
double phonePictureHeight(Size size) => min(size.width * 9 / 16, size.height * 0.6);

// A phone's hero: the picture across the screen from under its bar ([barSpace]), as Home's
// phone hero, fading into the page at its foot, and the words below it on the page's edge.
class PhoneTitleHero extends StatelessWidget {
  const PhoneTitleHero({
    super.key,
    required this.picture,
    required this.words,
    required this.barSpace,
  });

  final Widget? picture;
  final Widget words;
  final double barSpace;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final picture = this.picture;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(height: barSpace),
        if (picture != null)
          SizedBox(
            width: double.infinity,
            height: phonePictureHeight(size),
            child: ExcludeSemantics(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  picture,
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0x00000000), Tone.screen],
                        stops: [0, 0.6, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(g, picture == null ? Space.s4 : Space.s2, g, 0),
          child: words,
        ),
      ],
    );
  }
}
