// The wordmark, as src/components/Wordmark.jsx: "Watcher" in the display face, with its a
// and e set far larger than the rest and an eye in each. The pupils follow the pointer
// and the eyes blink.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart' show Colors;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../design/tokens.dart';

// Measured from the face at 400, in glyph units (1000 per em, y down from the top of the
// box, baseline at 620).
const _base = 620.0;
const _boxHeight = 640.0;
const _gap = 18.0; // dark rim between the letter's stroke and the eyeball
const _big = 2.0;
const _letterSpacing = 0.01;
const _eyeMargin = 0.02;

class _Glyph {
  const _Glyph(this.letter, this.width, this.x, this.w, this.top, this.bottom);
  final String letter;
  final double width, x, w, top, bottom;
  double get cx => x + w / 2;
  double get cy => (top + bottom) / 2;
  double get rx => w / 2 - _gap;
  double get ry => (bottom - top) / 2 - _gap;
  double get r => (rx * 0.62).roundToDouble();
  double get tx => rx - r - 6;
  double get ty => ry - r - 6;
}

const _a = _Glyph('a', 347, 104, 126, 312, 575);
const _e = _Glyph('e', 343, 112, 125, 66, 282);

class Wordmark extends StatefulWidget {
  const Wordmark({super.key, required this.size, required this.pointer, required this.onTap});

  final double size;
  // Where the pointer is on the window.
  final ValueListenable<Offset?> pointer;
  final VoidCallback onTap;

  // How much room it takes at [size], for the header to work out whether it fits on one row.
  static Size sizeAt(double size) => _Layout(size).size;

  @override
  State<Wordmark> createState() => _WordmarkState();
}

class _WordmarkState extends State<Wordmark> with TickerProviderStateMixin {
  final random = Random();
  late final blinkState = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 70),
  );
  late final AnimationController lookState = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
  );
  Offset fromA = Offset.zero, fromE = Offset.zero, toA = Offset.zero, toE = Offset.zero;
  Timer? idle, opening, blinkTimer;

  @override
  void initState() {
    super.initState();
    widget.pointer.addListener(onPointer);
    scheduleBlink();
  }

  @override
  void dispose() {
    widget.pointer.removeListener(onPointer);
    idle?.cancel();
    opening?.cancel();
    blinkTimer?.cancel();
    blinkState.dispose();
    lookState.dispose();
    super.dispose();
  }

  Offset currentOf(Offset from, Offset to) =>
      Offset.lerp(from, to, ease.transform(lookState.value))!;

  void aim(Offset a, Offset e) {
    fromA = currentOf(fromA, toA);
    fromE = currentOf(fromE, toE);
    toA = a;
    toE = e;
    lookState.forward(from: 0);
  }

  Offset reach(Offset pointerAt, Offset eyeCentre, _Glyph g) {
    final d = pointerAt - eyeCentre;
    final far = max(1.0, d.distance);
    final k = min(1.0, far / 200);
    return Offset(d.dx / far * k * g.tx, d.dy / far * k * g.ty);
  }

  // Less motion asked for (the system's setting): the eyes stay still and don't blink.
  bool get _still =>
      WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;

  void onPointer() {
    if (_still) return;
    final at = widget.pointer.value;
    final box = context.findRenderObject() as RenderBox?;
    if (at == null || box == null || !box.attached) return;
    final layout = _Layout(widget.size);
    aim(
      reach(at, box.localToGlobal(layout.centreOf(_a)), _a),
      reach(at, box.localToGlobal(layout.centreOf(_e)), _e),
    );
    idle?.cancel();
    idle = Timer(const Duration(seconds: 4), () => aim(Offset.zero, Offset.zero));
  }

  void blink() {
    if (_still) return;
    blinkState.forward();
    opening?.cancel();
    opening = Timer(const Duration(milliseconds: 160), () => blinkState.reverse());
  }

  void scheduleBlink() {
    blinkTimer = Timer(Duration(milliseconds: 3500 + random.nextInt(5000)), () {
      blink();
      scheduleBlink();
    });
  }

  @override
  Widget build(BuildContext context) {
    final layout = _Layout(widget.size);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          blink();
          widget.onTap();
        },
        child: Semantics(
          link: true,
          label: 'Watcher, home',
          child: AnimatedBuilder(
            animation: Listenable.merge([blinkState, lookState]),
            builder: (_, _) => CustomPaint(
              size: layout.size,
              painter: _Painter(
                layout,
                currentOf(fromA, toA),
                currentOf(fromE, toE),
                1 - Curves.easeIn.transform(blinkState.value) * 0.94,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

TextPainter _letters(String text, double size, int weight, double spacing, double blur) =>
    TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: Face.display,
          fontSize: size,
          fontVariations: [FontVariation.weight(weight.toDouble())],
          letterSpacing: spacing,
          color: Tone.logoInk,
          height: 1,
          shadows: [Shadow(color: Tone.logoGlow, blurRadius: blur)],
        ),
      ),
    )..layout();

// One row with a shared baseline, laid out as the site's inline-flex row is.
class _Layout {
  _Layout(this.em) {
    final spacing = em * _letterSpacing;
    w = _letters('W', em, 700, spacing, 18);
    tch = _letters('tch', em, 700, spacing, 18);
    r = _letters('r', em, 700, spacing, 18);
    scale = em * _big / 1000;
    final margin = em * _eyeMargin;
    final aWidth = _a.width * scale;
    final eWidth = _e.width * scale;
    xA = w.width + margin;
    xTch = xA + aWidth + margin;
    xE = xTch + tch.width + margin;
    xR = xE + eWidth + margin;
    final above = _base * scale;
    final textBaseline = w.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    baseline = max(above, textBaseline);
    final height = baseline + max((_boxHeight - _base) * scale, w.height - textBaseline);
    size = Size(xR + r.width, height);
  }

  final double em;
  late final TextPainter w, tch, r;
  late final double scale, xA, xTch, xE, xR, baseline;
  late final Size size;

  double get eyeTop => baseline - _base * scale;
  double xOf(_Glyph g) => identical(g, _a) ? xA : xE;
  Offset centreOf(_Glyph g) => Offset(xOf(g) + g.cx * scale, eyeTop + g.cy * scale);
}

class _Painter extends CustomPainter {
  _Painter(this.layout, this.lookA, this.lookE, this.open);

  final _Layout layout;
  final Offset lookA, lookE;
  final double open;

  void word(Canvas canvas, TextPainter text, double x) {
    final baseline = text.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    text.paint(canvas, Offset(x, layout.baseline - baseline));
  }

  void eye(Canvas canvas, _Glyph g, Offset look) {
    final s = layout.scale;
    final x = layout.xOf(g);
    final top = layout.eyeTop;
    final glyph = _letters(g.letter, 1000 * s, 400, 0, 10);
    final baseline = glyph.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    glyph.paint(canvas, Offset(x, layout.baseline - baseline));

    final centre = Offset(x + g.cx * s, top + g.cy * s);
    final ball = Rect.fromCenter(center: centre, width: g.rx * 2 * s, height: g.ry * 2 * s * open);
    final pupil = Rect.fromCircle(center: centre + look * s, radius: g.r * s);
    canvas.saveLayer(ball.inflate(2), Paint());
    canvas.drawOval(ball, Paint()..color = Tone.logoEye);
    canvas.drawOval(
      pupil,
      Paint()
        ..color = Colors.black
        ..blendMode = BlendMode.dstOut,
    );
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    word(canvas, layout.w, 0);
    eye(canvas, _a, lookA);
    word(canvas, layout.tch, layout.xTch);
    eye(canvas, _e, lookE);
    word(canvas, layout.r, layout.xR);
  }

  @override
  bool shouldRepaint(_Painter old) =>
      old.lookA != lookA || old.lookE != lookE || old.open != open || old.layout.em != layout.em;
}
