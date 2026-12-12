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
  if (m.poster != null) {
    return BlurredPoster(
      child: Picture(
        url: posterUrl(m.poster!, 342),
        aspect: 2 / 3,
        decodeWidth: 200,
        eager: true,
        fill: true,
      ),
    );
  }
  return null;
}

// A poster standing in for a backdrop: blurred past recognition (40), its colours only, under a
// darker shade than a backdrop's, so the words over it read as well.
class BlurredPoster extends StatelessWidget {
  const BlurredPoster({super.key, required this.child});

  // The poster, covering the band.
  final Widget child;

  static const blur = 40.0;
  static const shade = Color.fromRGBO(0, 0, 0, 0.35);

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ImageFiltered(
            imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
            child: child,
          ),
          const ColoredBox(color: shade),
        ],
      ),
    ),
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
