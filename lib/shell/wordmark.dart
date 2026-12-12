// The wordmark, as src/components/Wordmark.jsx: "Watcher" in the display face, with its a
// and e set far larger than the rest and an eye in each. The pupils follow the pointer
// and the eyes blink.
import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart' show Colors;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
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
  static Size sizeAt(double size) => _Layout.of(size).size;

  @override
  State<Wordmark> createState() => _WordmarkState();
}

// Where the pupils look: they ease toward the pointer's latest place each frame, on one ticker
// that stops once they've arrived, and the painter is told directly (no rebuild).
class _Look extends ChangeNotifier {
  Offset a = Offset.zero, e = Offset.zero;

  void set(Offset a, Offset e) {
    this.a = a;
    this.e = e;
    notifyListeners();
  }
}

// How quickly the pupils close on where they're going: about two thirds of the way in this time,
// whatever the frame rate, so they arrive in about 140 ms as the site's do.
const _follow = 0.045; // seconds

class _WordmarkState extends State<Wordmark> with TickerProviderStateMixin {
  final random = Random();
  late final blinkState = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 70),
  );
  late final Ticker looking = createTicker(onTick);
  final look = _Look();
  Offset toA = Offset.zero, toE = Offset.zero;
  Duration last = Duration.zero;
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
    looking.dispose();
    look.dispose();
    super.dispose();
  }

  // Toward [a] and [e] from wherever the pupils are now: the ticker carries them there.
  void aim(Offset a, Offset e) {
    toA = a;
    toE = e;
    if (look.a == a && look.e == e) return;
    if (!looking.isActive) {
      last = Duration.zero;
      looking.start();
    }
  }

  void onTick(Duration now) {
    final dt = last == Duration.zero ? 1 / 60 : (now - last).inMicroseconds / 1e6;
    last = now;
    final k = 1 - exp(-min(dt, 0.1) / _follow);
    var a = Offset.lerp(look.a, toA, k)!, e = Offset.lerp(look.e, toE, k)!;
    // Close enough to be still: there, and the ticker stops until the pointer moves again.
    final done = (a - toA).distance < 0.05 && (e - toE).distance < 0.05;
    if (done) {
      a = toA;
      e = toE;
      looking.stop();
    }
    look.set(a, e);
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
    final layout = _Layout.of(widget.size);
    aim(
      reach(at, box.localToGlobal(layout.centreOf(_a)), _a),
      reach(at, box.localToGlobal(layout.centreOf(_e)), _e),
    );
    idle?.cancel();
    idle = Timer(const Duration(seconds: 4), () {
      if (mounted) aim(Offset.zero, Offset.zero);
    });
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
    final layout = _Layout.of(widget.size);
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
          // Its own layer: the eyes moving draw only the wordmark, not the header around it.
          child: RepaintBoundary(
            child: CustomPaint(size: layout.size, painter: _Painter(layout, look, blinkState)),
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

// One row with a shared baseline, laid out as the site's inline-flex row is. Made once for each
// size and kept, the eyes' letters with it, so neither a build nor a frame lays out any text.
class _Layout {
  factory _Layout.of(double em) {
    // A font arriving later (a system one) lays them out afresh. Not before the app has started
    // (Header.fitsOneRow asked on its own): nothing is kept then.
    if (!_heard) {
      try {
        PaintingBinding.instance.systemFonts.addListener(_made.clear);
        _heard = true;
      } on FlutterError {
        return _Layout(em);
      }
    }
    if (_made.length > 8) _made.clear();
    return _made[em] ??= _Layout(em);
  }

  static final _made = <double, _Layout>{};
  static var _heard = false;

  _Layout(this.em) {
    final spacing = em * _letterSpacing;
    w = _letters('W', em, 700, spacing, 18);
    tch = _letters('tch', em, 700, spacing, 18);
    r = _letters('r', em, 700, spacing, 18);
    scale = em * _big / 1000;
    glyphA = _letters(_a.letter, 1000 * scale, 400, 0, 10);
    glyphE = _letters(_e.letter, 1000 * scale, 400, 0, 10);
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
  late final TextPainter w, tch, r, glyphA, glyphE;
  late final double scale, xA, xTch, xE, xR, baseline;
  late final Size size;

  double get eyeTop => baseline - _base * scale;
  double xOf(_Glyph g) => identical(g, _a) ? xA : xE;
  Offset centreOf(_Glyph g) => Offset(xOf(g) + g.cx * scale, eyeTop + g.cy * scale);
}

class _Painter extends CustomPainter {
  _Painter(this.layout, this.look, this.blink) : super(repaint: Listenable.merge([look, blink]));

  final _Layout layout;
  final _Look look;
  final Animation<double> blink;

  void word(Canvas canvas, TextPainter text, double x) {
    final baseline = text.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    text.paint(canvas, Offset(x, layout.baseline - baseline));
  }

  void eye(Canvas canvas, _Glyph g, TextPainter glyph, Offset look, double open) {
    final s = layout.scale;
    final x = layout.xOf(g);
    final top = layout.eyeTop;
    word(canvas, glyph, x);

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
    final open = 1 - Curves.easeIn.transform(blink.value) * 0.94;
    word(canvas, layout.w, 0);
    eye(canvas, _a, layout.glyphA, look.a, open);
    word(canvas, layout.tch, layout.xTch);
    eye(canvas, _e, layout.glyphE, look.e, open);
    word(canvas, layout.r, layout.xR);
  }

  @override
  bool shouldRepaint(_Painter old) =>
      !identical(old.layout, layout) || old.look != look || old.blink != blink;
}
