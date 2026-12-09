// A few small glowing stars, far apart, for large empty black areas (computers and TV only).
// Seeded, so a page's stars stay where they were between visits. Put a StarField where nothing
// else draws (below a page's content, the margins beside a centred column, an empty state): it
// fills the box it's given, and with a [StarField.child] it centres it and keeps every star clear
// of it, so a star never sits behind text.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../player/net_speed.dart' show dataSaverOn;
import 'tokens.dart';

// About one star in this many square points, and never two nearer than [starsApart].
const starArea = 90000.0;
const starsApart = 140.0;
// How far a star's glow reaches, and how far a star stays from the box's edges.
const starGlow = 4.0;
const _edge = 6.0;

// Whether stars show at all: not on phones and tablets, nor in a window narrow enough for a
// phone's pages.
bool starsWanted(Size screen) => !handheld && !phoneLayout(screen);

class Star {
  const Star(this.at, this.radius, this.alpha, this.period, this.phase);

  final Offset at;
  // 0.6 to 1.3 points across, 18 to 45% bright.
  final double radius, alpha;
  // A twinkle's cycle, in seconds (6 to 11), and where in it the star starts.
  final double period, phase;

  // How bright it is [t] seconds in: ±30% about its own brightness.
  double alphaAt(double? t) =>
      t == null ? alpha : (alpha * (1 + 0.3 * sin(2 * pi * t / period + phase))).clamp(0.0, 1.0);
}

// The stars for a box of [size]: the same seed and size, the same sky. None inside [clear].
List<Star> skyFor(Size size, int seed, double density, {Rect? clear}) {
  if (size.isEmpty || !size.isFinite || density <= 0) return const [];
  final random = Random(seed);
  final want = (size.width * size.height / starArea * density).round();
  final room = Rect.fromLTRB(_edge, _edge, size.width - _edge, size.height - _edge);
  if (want == 0 || room.isEmpty) return const [];
  final stars = <Star>[];
  for (var tries = 0; stars.length < want && tries < want * 40; tries++) {
    final p = Offset(
      room.left + random.nextDouble() * room.width,
      room.top + random.nextDouble() * room.height,
    );
    // Drawn whatever the place, so a star's look doesn't depend on those turned away before it.
    final radius = 0.6 + random.nextDouble() * 0.7;
    final alpha = 0.18 + random.nextDouble() * 0.27;
    final period = 6 + random.nextDouble() * 5;
    final phase = random.nextDouble() * 2 * pi;
    if (clear != null && clear.inflate(starGlow + radius).contains(p)) continue;
    if (stars.any((s) => (s.at - p).distance < starsApart)) continue;
    stars.add(Star(p, radius, alpha, period, phase));
  }
  return stars;
}

class StarField extends StatefulWidget {
  const StarField({
    super.key,
    required this.seed,
    this.density = 1.0,
    this.twinkle = false,
    this.child,
    this.clearance = Space.s6,
  });

  // Which stars: the same seed, the same sky.
  final int seed;
  // 1 is about one star per 90,000 square points; a TV gets half as many.
  final double density;
  // A very slow twinkle, ±30% over 6 to 11 s, drawn at most 10 times a second, and only while
  // on screen; still with less motion asked for or Data Saver on.
  final bool twinkle;
  // Centred in the box, every star kept [clearance] clear of it.
  final Widget? child;
  final double clearance;

  @override
  State<StarField> createState() => _StarFieldState();
}

class _StarFieldState extends State<StarField> {
  final clock = Stopwatch();
  Timer? timer;
  double? t;
  ValueListenable<TickerModeData>? ticking;

  bool get calm =>
      (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
      dataSaverOn.value ||
      !(ticking?.value.enabled ?? true);

  void again() {
    if (!mounted) return;
    final run = widget.twinkle && !calm && starsWanted(MediaQuery.sizeOf(context));
    if (run && timer == null) {
      clock.start();
      timer = Timer.periodic(const Duration(milliseconds: 100), (_) => tick());
    } else if (!run && timer != null) {
      timer?.cancel();
      timer = null;
      clock.stop();
    }
    if (!run && t != null) setState(() => t = null);
  }

  // Drawn again only while some of it is on screen.
  void tick() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final view = View.of(context);
    final screen = Offset.zero & view.physicalSize / view.devicePixelRatio;
    final at = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
    if (!at.overlaps(screen)) return;
    setState(() => t = clock.elapsedMilliseconds / 1000);
  }

  @override
  void initState() {
    super.initState();
    dataSaverOn.addListener(again);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final now = TickerMode.getValuesNotifier(context);
    if (now != ticking) {
      ticking?.removeListener(again);
      ticking = now..addListener(again);
    }
    again();
  }

  @override
  void didUpdateWidget(StarField old) {
    super.didUpdateWidget(old);
    again();
  }

  @override
  void dispose() {
    timer?.cancel();
    dataSaverOn.removeListener(again);
    ticking?.removeListener(again);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = starsWanted(MediaQuery.sizeOf(context));
    final child = widget.child;
    return Sky(
      seed: widget.seed,
      density: shown ? widget.density * (onTv ? 0.5 : 1.0) : 0,
      t: t,
      clearance: widget.clearance,
      child: child == null ? null : RepaintBoundary(child: child),
    );
  }
}

// The stars' own box: fills what it's given (or its child's size where that's unbounded), the
// child in the middle, on a layer of its own so a twinkle draws nothing else again.
class Sky extends SingleChildRenderObjectWidget {
  const Sky({
    super.key,
    required this.seed,
    required this.density,
    required this.t,
    required this.clearance,
    super.child,
  });

  final int seed;
  final double density, clearance;
  final double? t;

  @override
  RenderSky createRenderObject(BuildContext context) => RenderSky()
    ..seed = seed
    ..density = density
    ..t = t
    ..clearance = clearance;

  @override
  void updateRenderObject(BuildContext context, RenderSky renderObject) => renderObject
    ..seed = seed
    ..density = density
    ..t = t
    ..clearance = clearance;
}

class RenderSky extends RenderShiftedBox {
  RenderSky() : super(null);

  int _seed = 0;
  double _density = 1, _clearance = 0;
  double? _t;
  List<Star>? _stars;
  Size? _starsFor;
  Rect? _clearFor;

  set seed(int v) {
    if (v == _seed) return;
    _seed = v;
    _forget();
  }

  set density(double v) {
    if (v == _density) return;
    _density = v;
    _forget();
  }

  set clearance(double v) {
    if (v == _clearance) return;
    _clearance = v;
    _forget();
  }

  // How far into its twinkle it was last drawn; null when still (tests).
  @visibleForTesting
  double? get time => _t;

  set t(double? v) {
    if (v == _t) return;
    _t = v;
    markNeedsPaint();
  }

  void _forget() {
    _stars = null;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  // Where the child sits, in this box.
  Rect? get childRect {
    final c = child;
    if (c == null || !c.hasSize) return null;
    return (c.parentData! as BoxParentData).offset & c.size;
  }

  // The stars as drawn, in this box (tests).
  @visibleForTesting
  List<Star> get stars {
    final clear = childRect?.inflate(_clearance);
    if (_stars == null || _starsFor != size || _clearFor != clear) {
      _stars = skyFor(size, _seed, _density, clear: clear);
      _starsFor = size;
      _clearFor = clear;
    }
    return _stars!;
  }

  Size _sizeFor(BoxConstraints constraints, Size inner) => constraints.constrain(
    Size(
      constraints.hasBoundedWidth ? constraints.maxWidth : inner.width,
      constraints.hasBoundedHeight ? constraints.maxHeight : inner.height,
    ),
  );

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = _sizeFor(constraints, Size.zero);
      return;
    }
    c.layout(constraints.loosen(), parentUsesSize: true);
    size = _sizeFor(constraints, c.size);
    (c.parentData! as BoxParentData).offset = Alignment.center.alongOffset(
      (size - c.size) as Offset,
    );
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _sizeFor(constraints, child?.getDryLayout(constraints.loosen()) ?? Size.zero);

  static final _blur = MaskFilter.blur(BlurStyle.normal, Shadow.convertRadiusToSigma(starGlow));

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    final glow = Paint()..maskFilter = _blur;
    final dot = Paint();
    for (final s in stars) {
      final a = s.alphaAt(_t);
      final p = offset + s.at;
      glow.color = Tone.print.withValues(alpha: a * 0.5);
      canvas.drawCircle(p, s.radius + 1.5, glow);
      dot.color = Tone.print.withValues(alpha: a);
      canvas.drawCircle(p, s.radius, dot);
    }
    final c = child;
    if (c != null) context.paintChild(c, offset + (c.parentData! as BoxParentData).offset);
  }
}
