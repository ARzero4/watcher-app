// The parts Home and the title page share: display titles, buttons, cards and intertitles.
import 'dart:math';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import '../data/catalogue.dart' hide Title;
import 'poster_options.dart';
import '../data/catalogue.dart' as data show Title;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../title/ask_ahead.dart';

// .film-title: long titles step down in size so they never run past three lines. A phone's
// are a size of their own, 32 to 44 before the display size, rather than the computer's least.
double filmTitleSize(int length, double width) {
  if (width <= phoneWidth) {
    return length <= 12
        ? 44
        : length <= 20
        ? 40
        : length <= 30
        ? 36
        : 32;
  }
  final (low, vw, high) = length <= 12
      ? (64.0, 0.095, 160.0)
      : length <= 20
      ? (56.0, 0.075, 128.0)
      : length <= 30
      ? (48.0, 0.06, 104.0)
      : (42.0, 0.046, 88.0);
  return (width * vw).clamp(low, high);
}

// text-wrap: balance. The narrowest width that doesn't add a line, and never narrower than the
// longest word, which would otherwise be broken in two ("The Pa / radise"). A word too long for
// the space at all makes the text smaller instead.
class Balanced extends StatelessWidget {
  const Balanced(this.text, {super.key, required this.style, this.align = TextAlign.start});

  final String text;
  final TextStyle style;
  final TextAlign align;

  // Measured at the phone's own text size, as the text is drawn at it.
  double _longestWord(TextStyle s, TextScaler scale) {
    var widest = 0.0;
    for (final word in text.split(RegExp(r'\s+'))) {
      if (word.isEmpty) continue;
      final p = TextPainter(
        text: TextSpan(text: word, style: s),
        textDirection: TextDirection.ltr,
        textScaler: scale,
      )..layout();
      widest = max(widest, p.width);
    }
    return widest;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final scale = MediaQuery.textScalerOf(context);
      var style = this.style;
      var longest = _longestWord(style, scale);
      if (longest > box.maxWidth && longest > 0 && style.fontSize != null) {
        final size = style.fontSize! * box.maxWidth / longest * 0.98;
        style = style.copyWith(
          fontSize: size,
          letterSpacing: style.letterSpacing == null
              ? null
              : style.letterSpacing! * size / this.style.fontSize!,
        );
        longest = _longestWord(style, scale);
      }
      TextPainter lay(double width) => TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scale,
      )..layout(maxWidth: width);
      final lines = lay(box.maxWidth).computeLineMetrics().length;
      var low = min(longest, box.maxWidth), high = box.maxWidth;
      while (high - low > 2) {
        final middle = (low + high) / 2;
        if (lay(middle).computeLineMetrics().length > lines) {
          low = middle;
        } else {
          high = middle;
        }
      }
      return SizedBox(
        width: box.maxWidth,
        child: Align(
          alignment: align == TextAlign.center ? Alignment.center : Alignment.centerLeft,
          widthFactor: 1,
          child: SizedBox(
            width: min(high + 1, box.maxWidth),
            child: Text(text, style: style, textAlign: align),
          ),
        ),
      );
    },
  );
}

class FilmTitle extends StatelessWidget {
  const FilmTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    final size = filmTitleSize(title.length, MediaQuery.sizeOf(context).width);
    return Balanced(
      title,
      style: TextStyle(
        fontFamily: Face.display,
        fontSize: size,
        fontVariations: const [FontVariation.weight(700)],
        height: 0.9,
        letterSpacing: size * -0.005,
        color: Tone.print,
      ),
    );
  }
}

class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.onTap, this.label = 'Play'});

  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      height: 48,
      padding: const EdgeInsets.only(left: Space.s5, right: Space.s6),
      decoration: BoxDecoration(
        color: hover ? const Color(0xFFFFFFFF) : Tone.print,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(size: const Size.square(18), painter: _PlayIcon()),
          const SizedBox(width: Space.s2),
          Text(label, style: textStyle(weight: 600, color: Tone.screen, height: 1.2)),
        ],
      ),
    ),
  );
}

// lucide's Play, filled.
class _PlayIcon extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    canvas.drawPath(
      Path()
        ..moveTo(5 * k, 5 * k)
        ..cubicTo(5 * k, 3.4 * k, 6.8 * k, 2.4 * k, 8.1 * k, 3.3 * k)
        ..lineTo(19 * k, 10.3 * k)
        ..cubicTo(20.3 * k, 11.1 * k, 20.3 * k, 12.9 * k, 19 * k, 13.7 * k)
        ..lineTo(8.1 * k, 20.7 * k)
        ..cubicTo(6.8 * k, 21.6 * k, 5 * k, 20.6 * k, 5 * k, 19 * k)
        ..close(),
      Paint()..color = Tone.screen,
    );
  }

  @override
  bool shouldRepaint(_PlayIcon old) => false;
}

class LinkButton extends StatelessWidget {
  const LinkButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.s2),
      child: CustomPaint(
        foregroundPainter: _Line(hover ? Tone.print : Tone.ruleStrong),
        child: Text(label, style: textStyle(weight: 500)),
      ),
    ),
  );
}

class _Line extends CustomPainter {
  _Line(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2 + TypeSize.fs17 * 0.5 + TypeSize.fs17 * 0.3;
    canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Line old) => old.color != color;
}

// Text cut to a few lines, with "More" under it when there's more to read.
class MoreText extends StatefulWidget {
  const MoreText(this.text, {super.key, required this.style, this.lines = 3});

  final String text;
  final TextStyle style;
  final int lines;

  @override
  State<MoreText> createState() => _MoreTextState();
}

class _MoreTextState extends State<MoreText> {
  bool open = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final whole = Text(widget.text, style: widget.style);
      if (open) return whole;
      final painter = TextPainter(
        text: TextSpan(text: widget.text, style: widget.style),
        maxLines: widget.lines,
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: box.maxWidth);
      final cut = painter.didExceedMaxLines;
      painter.dispose();
      if (!cut) return whole;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.text,
            style: widget.style,
            maxLines: widget.lines,
            overflow: TextOverflow.ellipsis,
          ),
          Tap(
            onTap: () => setState(() => open = true),
            builder: (_, hover) => Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.s1),
              child: Text(
                'More',
                style: widget.style.copyWith(
                  color: Tone.print,
                  fontVariations: const [FontVariation.weight(600)],
                  decoration: TextDecoration.underline,
                  decorationColor: hover ? Tone.print : Tone.ruleStrong,
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

// A film's card set in type, until the catalogue has its art.
class Intertitle extends StatelessWidget {
  const Intertitle({super.key, required this.movie, this.hover = false});

  final data.Title movie;
  final bool hover;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 2 / 3,
    child: LayoutBuilder(
      builder: (_, box) {
        final q = box.maxWidth / 100;
        final title = movie.title;
        final word = title.split(RegExp(r'\s+')).map((w) => w.length).reduce(max);
        final size = title.length <= 12 && word <= 7
            ? 22 * q
            : title.length <= 24 && word <= 10
            ? 16 * q
            : 12.5 * q;
        return Container(
          decoration: BoxDecoration(
            border: Border.all(color: hover ? Tone.ruleStrong : Tone.rule),
            borderRadius: BorderRadius.circular(2),
          ),
          padding: EdgeInsets.all(max(5, 4 * q)),
          child: Container(
            decoration: BoxDecoration(border: Border.all(color: Tone.rule)),
            padding: EdgeInsets.all(8 * q),
            alignment: Alignment.center,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Balanced(
                    title,
                    align: TextAlign.center,
                    style: TextStyle(
                      fontFamily: Face.display,
                      fontSize: size,
                      fontVariations: const [FontVariation.weight(700)],
                      height: 0.95,
                      color: Tone.print,
                    ),
                  ),
                ),
                SizedBox(height: 6 * q),
                Container(width: 14 * q, height: 1, color: Tone.ruleStrong),
                SizedBox(height: 6 * q),
                Text(
                  '${movie.year ?? ''}',
                  style: textStyle(size: max(11, 7.5 * q), color: Tone.silver, height: 1.2),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

// A row's small card: the title's initial, in the double frame.
class ThumbTitle extends StatelessWidget {
  const ThumbTitle({super.key, required this.movie});

  final data.Title movie;

  @override
  Widget build(BuildContext context) {
    final initial = movie.title.replaceFirst(RegExp(r'^(the|a|an)\s+', caseSensitive: false), '');
    return AspectRatio(
      aspectRatio: 2 / 3,
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: Tone.rule),
          borderRadius: BorderRadius.circular(2),
        ),
        padding: const EdgeInsets.all(3),
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: Tone.rule)),
          alignment: Alignment.center,
          child: Text(
            initial.isEmpty ? '' : String.fromCharCode(initial.runes.first),
            style: const TextStyle(
              fontFamily: Face.display,
              fontSize: 22,
              fontVariations: [FontVariation.weight(700)],
              height: 1,
              color: Tone.silver,
            ),
          ),
        ),
      ),
    );
  }
}

class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.movie,
    required this.width,
    required this.onTap,
    this.progress,
    this.onHover,
    this.options = true,
  });

  final data.Title movie;
  final double width;
  final VoidCallback onTap;
  // Holding OK on a remote, a long press or a right click shows its options (poster_options.dart).
  final bool options;
  final double? progress;
  final ValueChanged<bool>? onHover;

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  // Pointed at or focused a moment, its streams are asked for, so Play soon after needn't wait.
  final asking = PosterAsk();
  bool hovered = false, focused = false;

  void rest() => asking.rest(widget.movie, hovered || focused);

  @override
  void dispose() {
    asking.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.movie;
    final pixels = (widget.width * MediaQuery.devicePixelRatioOf(context)).round();
    return Tap(
      onTap: widget.onTap,
      onHold: widget.options
          ? () => showPosterOptions(context, m, inContinue: widget.progress != null)
          : null,
      ring: 0,
      onHover: (on) {
        hovered = on;
        rest();
        widget.onHover?.call(on);
      },
      onFocus: (on) {
        focused = on;
        rest();
      },
      builder: (_, hover) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (m.poster != null)
            Picture(url: posterUrl(m.poster!, pixels), aspect: 2 / 3, decodeWidth: pixels)
          else
            Intertitle(movie: m, hover: hover),
          if (widget.progress != null) ...[
            const SizedBox(height: Space.s2),
            Container(
              height: 2,
              color: Tone.rule,
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: widget.progress!.clamp(0, 1),
                child: Container(color: Tone.print),
              ),
            ),
          ],
          const SizedBox(height: Space.s3),
          Text(
            m.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.3).copyWith(
              decoration: hover ? TextDecoration.underline : TextDecoration.none,
              decorationColor: Tone.print,
            ),
          ),
          const SizedBox(height: Space.s1),
          Text(
            m.shortCredit,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.6),
          ),
        ],
      ),
    );
  }
}

// A plain row of cards, as src/components/Shelf.jsx: seven across, or sideways on small windows.
class CardShelf extends StatelessWidget {
  const CardShelf({
    super.key,
    required this.title,
    required this.movies,
    required this.onOpen,
    this.progress = const {},
  });

  final String title;
  final List<data.Title> movies;
  final ValueChanged<data.Title> onOpen;
  final Map<String, double> progress;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final Widget row;
    if (width > 1100) {
      final w = (width - 2 * g - 6 * Space.s5) / 7;
      row = Padding(
        padding: EdgeInsets.symmetric(horizontal: g),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, m) in movies.indexed) ...[
              if (i > 0) const SizedBox(width: Space.s5),
              SizedBox(
                width: w,
                child: PosterCard(
                  movie: m,
                  width: w,
                  progress: progress[m.slug],
                  onTap: () => onOpen(m),
                ),
              ),
            ],
          ],
        ),
      );
    } else {
      final w = width <= phoneWidth ? width * 0.3 : max(150.0, width * 0.22);
      row = ScrollConfiguration(
        behavior: ScrollConfiguration.of(context)
            .copyWith(dragDevices: PointerDeviceKind.values.toSet()),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.fromLTRB(g, 0, g, Space.s3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, m) in movies.indexed) ...[
                if (i > 0) const SizedBox(width: Space.s5),
                SizedBox(
                  width: w,
                  child: PosterCard(
                    movie: m,
                    width: w,
                    progress: progress[m.slug],
                    onTap: () => onOpen(m),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(left: g, right: g, bottom: shelfHeadGap(width)),
          child: ShelfHeading(title: title),
        ),
        row,
      ],
    );
  }
}

// The space under a shelf's heading: less on a phone, where the shelves sit closer too.
double shelfHeadGap(double width) => width <= phoneWidth ? Space.s3 : Space.s8;

// The shelf's heading, a link where it has somewhere to go.
class ShelfHeading extends StatelessWidget {
  const ShelfHeading({super.key, required this.title, this.onTap});

  final String title;
  final VoidCallback? onTap;

  TextStyle _style(bool hover) => textStyle(size: 22, weight: 600, height: 1.2).copyWith(
    letterSpacing: 22 * -0.005,
    decoration: hover ? TextDecoration.underline : TextDecoration.none,
    decorationThickness: 2,
    decorationColor: Tone.print,
  );

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return Text(title, style: _style(false));
    return Tap(
      onTap: onTap,
      builder: (_, hover) => Text(title, style: _style(hover)),
    );
  }
}
