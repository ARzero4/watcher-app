// The parts Home and the title page share: display titles, buttons, cards and intertitles.
import 'dart:math';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';

import '../data/catalogue.dart' hide Title;
import 'poster_options.dart';
import '../data/catalogue.dart' as data show Title;
import '../data/source_checks.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart' show RouterScope;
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
      p.dispose();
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
      // How many lines the text takes in [width]; each measure let go once it's read.
      int linesIn(double width) {
        final p = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: TextDirection.ltr,
          textScaler: scale,
        )..layout(maxWidth: width);
        final n = p.computeLineMetrics().length;
        p.dispose();
        return n;
      }

      final lines = linesIn(box.maxWidth);
      var low = min(longest, box.maxWidth), high = box.maxWidth;
      while (high - low > 2) {
        final middle = (low + high) / 2;
        if (linesIn(middle) > lines) {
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

// Home's hero sets the title beside its picture, in about half the width: it grows with the
// window as the title page's does, but stops well short of it, long titles sooner.
double heroTitleMost(int length) => length <= 12
    ? 96
    : length <= 20
    ? 84
    : length <= 30
    ? 72
    : 60;

class FilmTitle extends StatelessWidget {
  const FilmTitle(this.title, {super.key, this.most});

  final String title;
  // The largest it may be set, where it shares the width (Home's hero).
  final double? most;

  @override
  Widget build(BuildContext context) {
    final size = min(
      filmTitleSize(title.length, MediaQuery.sizeOf(context).width),
      most ?? double.infinity,
    );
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
  const PlayButton({super.key, required this.onTap, this.label = 'Play', this.autofocus = false});

  final VoidCallback onTap;
  final String label;
  // On a TV, Play has the remote's focus as the page opens, so OK plays at once.
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    autofocus: autofocus,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      // 48 high, taller for large text, and the label cut short rather than running out of a
      // narrow space.
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.only(left: Space.s5, right: Space.s6, top: 6, bottom: 6),
      decoration: BoxDecoration(
        color: hover ? const Color(0xFFFFFFFF) : Tone.print,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(size: const Size.square(18), painter: _PlayIcon()),
          const SizedBox(width: Space.s2),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle(weight: 600, color: Tone.screen, height: 1.2),
            ),
          ),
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

// The card each page opened a title from, by the page's address, and the one to give the
// remote's focus back to as that page shows again (a TV's Back lands where it left).
final cardsOpened = <String, String>{};
final refocusCard = ValueNotifier<String?>(null);

// A card is opened: noted against the page it's on.
void noteCardOpened(BuildContext context, String slug) {
  final here = RouterScope.of(context)?.here;
  if (here == null) return;
  cardsOpened[here.toString()] = slug;
  if (cardsOpened.length > 50) cardsOpened.remove(cardsOpened.keys.first);
}

// Whether a page's first control (Play) takes the remote's focus as the page shows: on a TV, unless
// a card on it is to have it back ([refocusCard]); a lazily built card's own would be passed over
// with the focus already taken.
bool get pageTakesFocus => onTv && refocusCard.value == null;

// Whether this card takes the focus as its page shows again (on a TV).
bool takesFocusBack(String slug) {
  if (!onTv || refocusCard.value != slug) return false;
  WidgetsBinding.instance.addPostFrameCallback((_) => refocusCard.value = null);
  return true;
}

// Marks Home's shelves, whose cards' options have Not for me, which takes a card off them.
class OnHome extends InheritedWidget {
  const OnHome({super.key, required super.child});

  static bool of(BuildContext context) => context.getInheritedWidgetOfExactType<OnHome>() != null;

  @override
  bool updateShouldNotify(OnHome old) => false;
}

// The width in pixels a poster is decoded at for a card [width] points across on a screen of
// [ratio] pixels a point, rounded up to a step of 64: a computer's window dragged wider changes
// the cards' width at every frame, and each new width decoded every poster again. The card and
// its shelf's trail ask for the same, so each poster is decoded once for both.
int posterPixels(double width, double ratio) => max(64, (width * ratio / 64).ceil() * 64);

// A card's poster: its picture over its name set in type, so a picture that's slow to come, or
// never does (a link the catalogue has whose image is gone), leaves the name on a black card
// rather than an empty frame; with no picture at all, the name alone. [fade]: it fades in as it
// arrives (not on a moving shelf, Picture.fade).
Widget posterOf(
  data.Title m,
  int pixels, {
  bool hover = false,
  bool eager = false,
  bool fade = true,
}) => m.poster != null
    ? AspectRatio(
        aspectRatio: 2 / 3,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Intertitle(movie: m, hover: hover),
            Picture(
              url: posterUrl(m.poster!, pixels),
              aspect: 2 / 3,
              decodeWidth: pixels,
              eager: eager,
              fade: fade,
            ),
          ],
        ),
      )
    : Intertitle(movie: m, hover: hover);

// A poster pointed at: 3% larger, with a 1 point ring of the page's white at 40%.
class PosterLift extends StatelessWidget {
  const PosterLift({super.key, required this.on, required this.child});

  final bool on;
  final Widget child;

  static const scale = 1.03;
  static final ring = Tone.print.withValues(alpha: 0.4);

  @override
  Widget build(BuildContext context) => AnimatedScale(
    scale: on ? scale : 1,
    duration: const Duration(milliseconds: 150),
    curve: ease,
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(border: Border.all(color: on ? ring : const Color(0x00000000))),
      child: child,
    ),
  );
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
    this.caption,
    this.inContinue = false,
    this.fade = true,
  });

  // Its poster fades in as it arrives: not on a moving shelf (Picture.fade).
  final bool fade;
  final data.Title movie;
  // A card in Continue watching, whose options keep Remove and Mark as watched.
  final bool inContinue;
  // In place of the names under the title: Continue watching's "S2 E4 · 18 min left".
  final String? caption;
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
    // About to be shown: checked for a source if it's due (data/source_checks.dart).
    SourceChecks.shared.seen(m.slug);
    final pixels = posterPixels(widget.width, MediaQuery.devicePixelRatioOf(context));
    return Tap(
      onTap: () {
        noteCardOpened(context, m.slug);
        widget.onTap();
      },
      autofocus: takesFocusBack(m.slug),
      onHold: widget.options
          ? () => showPosterOptions(
              context,
              m,
              inContinue: widget.inContinue,
              onHome: OnHome.of(context),
              poster: posterOf(m, pixels, eager: true),
            )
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
          // On a computer the poster the pointer is on grows a little, with a soft ring.
          PosterLift(
            on: hover && !onTv && !handheld,
            child: posterOf(m, pixels, hover: hover, fade: widget.fade),
          ),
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
            widget.caption ?? m.shortCredit,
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

// The space under a shelf's heading: less on a phone, where the shelves sit closer too. The
// heading is large and bold, so a little less than the shelves' own spacing keeps it with its
// shelf rather than floating between two.
double shelfHeadGap(double width) => width <= phoneWidth ? Space.s3 : Space.s6;

// The space from the last line under one shelf's posters to the next heading: 72 on a short
// window (800 high or less, a laptop or a TV), so more of the page shows at once; 96 on a taller
// one; 24 on a phone.
double shelfGap(Size size) => phoneLayout(size)
    ? Space.s6
    : size.height <= 800
    ? 72
    : Space.s24;

// What a moving shelf keeps in its own box (conveyorHeight, its cards 8 down in it) under the
// foot of two lines of title and the line under them.
const conveyorFoot = Space.s2;

// On a computer or a TV, from the foot of a shelf's captions to the next heading, with room kept
// for two lines of title under every shelf (a shelf whose titles all fit on one line shows 19.5
// more): the same under every shelf, Continue watching too, whatever its titles.
const shelfAfter = Space.s12;

// The height of a card's captions with room for two lines of title: the title's two lines (15
// at 1.3), 4, and the line under them (13 at 1.6), with 12 above them, at text scale [text].
double captionRoom(double text) => Space.s3 + (39 + Space.s1 + 20.8) * text;

// The shelf's heading, a link where it has somewhere to go (headingStyle, tokens.dart).
class ShelfHeading extends StatelessWidget {
  const ShelfHeading({super.key, required this.title, this.onTap});

  final String title;
  final VoidCallback? onTap;

  static TextStyle _style(double width, bool hover) => headingStyle(width).copyWith(
    decoration: hover ? TextDecoration.underline : TextDecoration.none,
    decorationThickness: 2,
    decorationColor: Tone.print,
  );

  // A heading, for a screen reader to jump between shelves.
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return Semantics(
      header: true,
      child: onTap == null
          ? Text(title, style: _style(width, false))
          : Tap(
              onTap: onTap,
              builder: (_, hover) => Text(title, style: _style(width, hover)),
            ),
    );
  }
}
