// Small white stars in large empty black areas: many tiny dim ones, some brighter, now and then
// a bright one with a soft glow that glints every half a minute or so. All twinkle slowly.
//
// Put a StarField where nothing else draws (under a page's content, the margins beside a centred
// column, an empty state): it fills the box it's given, and with a [StarField.child] it places it
// ([StarField.alignment]) and keeps every star clear of it, so a star never sits behind text.
//
// A sky is new each time a page is opened, and stays put while it's open: the stars hang in one
// plane per page (seeded by the page's scroll position), so a field built again, resized, or let
// go and built again as the page scrolls, shows the same stars there. That plane drifts at a third
// of the page's speed as it scrolls (parallax), only the stars' own layer drawn again.
//
// One clock (StarClock) drives every field on screen, at most 15 frames a second. It stops while
// the window is hidden, while a film plays, with Data Saver on; a field asked for less motion
// doesn't twinkle or drift at all.
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../player/net_speed.dart' show dataSaverOn;
import 'tokens.dart';

enum StarKind { faint, mid, bright }

// How far a bright star's glow reaches; every star stays at least this (and its own radius)
// clear of the box's child.
const starGlow = 4.0;
// How far a star stays from the box's edges, and how near the top or bottom it starts to fade
// (a star drifting in or out comes and goes softly).
const _edge = 6.0;
const _fadeEdge = 24.0;
// The plane is laid in squares of this size, each with its own stars, so a box of any size or
// place shows the same stars where it overlaps another.
const starTile = 512.0;
// On a computer, about this many of each kind in a square [starTile] across.
const starsPerTile = {StarKind.bright: 0.35, StarKind.mid: 1.6, StarKind.faint: 7.0};
// How much slower than the page the stars move as it scrolls: a third of its speed.
const starDrift = 1 / 3;

// The least distance between two stars, by kind: bright ones well apart from anything.
double starsApart(StarKind a, StarKind b) => a == StarKind.bright || b == StarKind.bright
    ? 110
    : a == StarKind.mid || b == StarKind.mid
    ? 56
    : 32;

// A phone or a tablet is held near the eye: fewer stars, and smaller.
bool nearStars(Size screen) => !onTv && (handheld || phoneLayout(screen));

// How much of the sky a field shows: half on a TV, a little over half on a phone.
double starDensity(Size screen, [double density = 1]) =>
    (density * (onTv ? 0.5 : 1) * (nearStars(screen) ? 0.55 : 1)).clamp(0.0, 1.0);

double starScale(Size screen) => nearStars(screen) ? 0.8 : 1;

const _white = Color(0xFFFFFFFF);

class Star {
  const Star(
    this.at,
    this.kind,
    this.radius,
    this.alpha,
    this.period,
    this.phase, {
    this.glintEvery = 0,
    this.glintPhase = 0,
    this.keep = 0,
    this.fade = 1,
  });

  // In the plane, or in the box once placed.
  final Offset at;
  final StarKind kind;
  final double radius, alpha;
  // A twinkle's cycle, in seconds, and where in it the star starts.
  final double period, phase;
  // A bright star's glint: how often (20 to 40 s) and when in that.
  final double glintEvery, glintPhase;
  // Shown where the field's density is above this (0 to 1), so a sparser sky is a part of a
  // fuller one, never another.
  final double keep;
  // Softer near the box's top and bottom.
  final double fade;

  static const glintLength = 1.4;

  // How far it swings about its own brightness as it twinkles.
  double get swing => switch (kind) {
    StarKind.faint => 0.35,
    StarKind.mid => 0.25,
    StarKind.bright => 0.15,
  };

  // How bright it is [t] seconds in; its own brightness when still (null).
  double alphaAt(double? t) => t == null
      ? alpha * fade
      : (alpha * fade * (1 + swing * sin(2 * pi * t / period + phase))).clamp(0.0, 1.0);

  // How far into a glint it is [t] seconds in: 0 most of the time, up to 1 at its height.
  double glintAt(double? t) {
    if (t == null || kind != StarKind.bright || glintEvery <= 0) return 0;
    final u = (t + glintPhase) % glintEvery;
    if (u >= glintLength) return 0;
    final s = sin(pi * u / glintLength);
    return s * s;
  }

  Star placed(Offset p, double r, double f) => Star(
    p,
    kind,
    r,
    alpha,
    period,
    phase,
    glintEvery: glintEvery,
    glintPhase: glintPhase,
    keep: keep,
    fade: f,
  );
}

int _mix(int seed, int x, int y) {
  var h = seed ^ (x * 0x27d4eb2d) ^ (y * 0x165667b1);
  h = (h ^ (h >> 15)) * 0x2c1b3c6d;
  h = (h ^ (h >> 12)) * 0x297a2d39;
  return (h ^ (h >> 15)) & 0x7fffffff;
}

// The stars of one square of the plane, the same for the same seed.
List<Star> starTileOf(int seed, int tx, int ty) {
  final random = Random(_mix(seed, tx, ty));
  final origin = Offset(tx * starTile, ty * starTile);
  final stars = <Star>[];
  for (final kind in [StarKind.bright, StarKind.mid, StarKind.faint]) {
    final n = (starsPerTile[kind]! + random.nextDouble()).floor();
    for (var i = 0; i < n; i++) {
      // Drawn whatever the place, so a star's look doesn't depend on those turned away.
      final (radius, alpha) = switch (kind) {
        StarKind.faint => (0.35 + random.nextDouble() * 0.25, 0.10 + random.nextDouble() * 0.12),
        StarKind.mid => (0.7 + random.nextDouble() * 0.3, 0.28 + random.nextDouble() * 0.17),
        StarKind.bright => (1.1 + random.nextDouble() * 0.3, 0.6 + random.nextDouble() * 0.2),
      };
      final period = 5 + random.nextDouble() * 6;
      final phase = random.nextDouble() * 2 * pi;
      final every = 20 + random.nextDouble() * 20;
      final glint = random.nextDouble() * every;
      final keep = random.nextDouble();
      // A bright star keeps off the square's edges, so two in neighbouring squares are apart too.
      final margin = kind == StarKind.bright ? starsApart(kind, kind) / 2 : 0.0;
      for (var tries = 0; tries < 10; tries++) {
        final p =
            origin +
            Offset(
              margin + random.nextDouble() * (starTile - 2 * margin),
              margin + random.nextDouble() * (starTile - 2 * margin),
            );
        if (stars.any((s) => (s.at - p).distance < starsApart(s.kind, kind))) continue;
        stars.add(
          Star(
            p,
            kind,
            radius,
            alpha,
            period,
            phase,
            glintEvery: kind == StarKind.bright ? every : 0,
            glintPhase: glint,
            keep: keep,
          ),
        );
        break;
      }
    }
  }
  return stars;
}

// The stars a box of [size] shows, in the box: those of the plane [seed] lying under it, the box's
// top left at [anchor] in the plane. As many as [density] (0 to 1) keeps, [scale] as large, none
// inside [clear].
List<Star> skyFor(
  Size size,
  int seed,
  double density, {
  Rect? clear,
  Offset anchor = Offset.zero,
  double scale = 1,
  Map<(int, int), List<Star>>? tiles,
}) {
  if (size.isEmpty || !size.isFinite || density <= 0) return const [];
  final room = Rect.fromLTRB(_edge, _edge, size.width - _edge, size.height - _edge);
  if (room.isEmpty) return const [];
  final plane = room.shift(anchor);
  final stars = <Star>[];
  for (var ty = (plane.top / starTile).floor(); ty <= (plane.bottom / starTile).floor(); ty++) {
    for (var tx = (plane.left / starTile).floor(); tx <= (plane.right / starTile).floor(); tx++) {
      final tile = tiles == null
          ? starTileOf(seed, tx, ty)
          : tiles.putIfAbsent((tx, ty), () => starTileOf(seed, tx, ty));
      for (final s in tile) {
        if (s.keep >= density) continue;
        final p = s.at - anchor;
        if (!room.contains(p)) continue;
        final r = s.radius * scale;
        if (clear != null && clear.inflate(starGlow + r).contains(p)) continue;
        final fade = (min(p.dy - room.top, room.bottom - p.dy) / _fadeEdge).clamp(0.0, 1.0);
        stars.add(s.placed(p, r, fade));
      }
    }
  }
  return stars;
}

// The one clock for every star field: seconds since it started, ticking at most 15 times a
// second while any field twinkles, and held while the window is hidden, a film plays or Data
// Saver is on.
class StarClock extends ChangeNotifier implements ValueListenable<double> {
  StarClock._();

  static final shared = StarClock._();

  static const frame = Duration(milliseconds: 67);

  final _watch = Stopwatch();
  Timer? _timer;
  int _users = 0;
  ValueListenable<int>? _players;
  AppLifecycleListener? _life;
  bool _shown = true;

  @override
  double get value => _watch.elapsedMicroseconds / 1e6;

  bool get running => _timer != null;

  @visibleForTesting
  int get users => _users;

  // How many players are open (app.dart's playersOpen): the stars hold still while any is.
  void holdWhilePlaying(ValueListenable<int> open) {
    _players?.removeListener(_check);
    _players = open..addListener(_check);
    _check();
  }

  bool get held => dataSaverOn.value || (_players?.value ?? 0) > 0 || !_shown;

  void join() {
    if (_users++ == 0) {
      dataSaverOn.addListener(_check);
      _shown = _visible(WidgetsBinding.instance.lifecycleState);
      _life = AppLifecycleListener(
        onStateChange: (state) {
          _shown = _visible(state);
          _check();
        },
      );
    }
    _check();
  }

  void leave() {
    if (--_users == 0) {
      dataSaverOn.removeListener(_check);
      _life?.dispose();
      _life = null;
    }
    _check();
  }

  static bool _visible(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

  void _check() {
    final run = _users > 0 && !held;
    if (run == running) return;
    if (run) {
      _watch.start();
      _timer = Timer.periodic(frame, (_) => notifyListeners());
    } else {
      _timer?.cancel();
      _timer = null;
      _watch.stop();
    }
  }
}

class StarField extends StatefulWidget {
  const StarField({
    super.key,
    this.density = 1.0,
    this.child,
    this.clearance = Space.s6,
    this.alignment = Alignment.center,
    this.fill = false,
    this.fillReserve = 0,
  });

  // How much of the sky shows, up to 1 (a computer's own); a TV shows half, a phone fewer.
  final double density;
  // Placed in the box by [alignment], every star kept [clearance] clear of it.
  final Widget? child;
  final double clearance;
  final Alignment alignment;
  // In a page that scrolls, at least as tall as the window's room under it (less [fillReserve],
  // what the shell keeps at the foot), so a short page has stars down to the bottom.
  final bool fill;
  final double fillReserve;

  @override
  State<StarField> createState() => _StarFieldState();
}

class _StarFieldState extends State<StarField> {
  static final _random = Random();
  // A page's sky, by its scroll position: a new one each time a page is opened.
  static final _visits = Expando<int>('stars');

  late final int own = _random.nextInt(1 << 30);
  ScrollPosition? scroll;
  ValueListenable<TickerModeData>? ticking;
  bool joined = false;

  int get seed {
    final s = scroll;
    return s == null ? own : (_visits[s] ??= _random.nextInt(1 << 30));
  }

  bool get moving =>
      widget.density > 0 &&
      !(MediaQuery.maybeDisableAnimationsOf(context) ?? false) &&
      (ticking?.value.enabled ?? true);

  void again({bool build = true}) {
    if (!mounted) return;
    final want = moving;
    if (want == joined) return;
    if (want) {
      StarClock.shared.join();
    } else {
      StarClock.shared.leave();
    }
    joined = want;
    if (build) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final now = TickerMode.getValuesNotifier(context);
    if (now != ticking) {
      ticking?.removeListener(again);
      ticking = now..addListener(again);
    }
    scroll = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    again(build: false);
  }

  @override
  void didUpdateWidget(StarField old) {
    super.didUpdateWidget(old);
    again(build: false);
  }

  @override
  void dispose() {
    ticking?.removeListener(again);
    if (joined) StarClock.shared.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final child = widget.child;
    return Sky(
      seed: seed,
      density: starDensity(screen, widget.density),
      scale: starScale(screen),
      clearance: widget.clearance,
      alignment: widget.alignment,
      fill: widget.fill,
      fillReserve: widget.fillReserve,
      scroll: scroll,
      follow: joined ? starDrift : 1,
      time: joined ? StarClock.shared : null,
      screen: screen,
      child: child == null ? null : RepaintBoundary(child: child),
    );
  }
}

// The stars' own box: fills what it's given (or its child's size where that's unbounded), the
// child placed in it, on a layer of its own so a twinkle or a drift draws nothing else again.
class Sky extends SingleChildRenderObjectWidget {
  const Sky({
    super.key,
    required this.seed,
    required this.density,
    this.scale = 1,
    this.clearance = Space.s6,
    this.alignment = Alignment.center,
    this.fill = false,
    this.fillReserve = 0,
    this.scroll,
    this.follow = 1,
    this.time,
    this.screen = Size.infinite,
    super.child,
  });

  final int seed;
  final double density, scale, clearance, fillReserve, follow;
  final Alignment alignment;
  final bool fill;
  final ScrollPosition? scroll;
  final ValueListenable<double>? time;
  final Size screen;

  @override
  RenderSky createRenderObject(BuildContext context) => updateRenderObject(context, RenderSky());

  @override
  RenderSky updateRenderObject(BuildContext context, RenderSky renderObject) => renderObject
    ..seed = seed
    ..density = density
    ..scale = scale
    ..clearance = clearance
    ..alignment = alignment
    ..fill = fill
    ..fillReserve = fillReserve
    ..scroll = scroll
    ..follow = follow
    ..time = time
    ..screen = screen;
}

class RenderSky extends RenderShiftedBox {
  RenderSky() : super(null);

  int _seed = 0;
  double _density = 1, _scale = 1, _clearance = 0, _fillReserve = 0, _follow = 1;
  Alignment _alignment = Alignment.center;
  bool _fill = false;
  ScrollPosition? _scroll;
  ValueListenable<double>? _time;
  Size _screen = Size.infinite;

  final _tiles = <(int, int), List<Star>>{};
  List<Star>? _stars;
  Object? _starsFor;

  set seed(int v) {
    if (v == _seed) return;
    _seed = v;
    _tiles.clear();
    markNeedsPaint();
  }

  set density(double v) {
    if (v == _density) return;
    _density = v;
    markNeedsPaint();
  }

  set scale(double v) {
    if (v == _scale) return;
    _scale = v;
    markNeedsPaint();
  }

  set clearance(double v) {
    if (v == _clearance) return;
    _clearance = v;
    markNeedsPaint();
  }

  set follow(double v) {
    if (v == _follow) return;
    _follow = v;
    markNeedsPaint();
  }

  set screen(Size v) => _screen = v;

  set alignment(Alignment v) {
    if (v == _alignment) return;
    _alignment = v;
    markNeedsLayout();
  }

  set fill(bool v) {
    if (v == _fill) return;
    _fill = v;
    markNeedsLayout();
  }

  set fillReserve(double v) {
    if (v == _fillReserve) return;
    _fillReserve = v;
    markNeedsLayout();
  }

  set scroll(ScrollPosition? v) {
    if (v == _scroll) return;
    if (attached) _scroll?.removeListener(_moved);
    _scroll = v;
    if (attached) _scroll?.addListener(_moved);
    markNeedsPaint();
  }

  set time(ValueListenable<double>? v) {
    if (v == _time) return;
    if (attached) _time?.removeListener(_moved);
    _time = v;
    if (attached) _time?.addListener(_moved);
    markNeedsPaint();
  }

  // How far into its twinkle it is; null when still.
  @visibleForTesting
  double? get time => _time?.value;

  @visibleForTesting
  int get seed => _seed;

  @visibleForTesting
  double get density => _density;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scroll?.addListener(_moved);
    _time?.addListener(_moved);
  }

  @override
  void detach() {
    _scroll?.removeListener(_moved);
    _time?.removeListener(_moved);
    super.detach();
  }

  // Drawn again on a tick or a scroll only while some of it is on screen. Its place and the
  // window measured the same way, in the view's own space: the app's size (MediaQuery) is
  // another under a larger or smaller display size, which left stars on screen standing still.
  void _moved() {
    if (!attached || !hasSize) return;
    final at = MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size);
    final root = owner?.rootNode;
    final window = root is RenderView ? root.size : _screen;
    if (at.overlaps(Offset.zero & window)) markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  // Where the child sits, in this box.
  Rect? get childRect {
    final c = child;
    if (c == null || !c.hasSize) return null;
    return (c.parentData! as BoxParentData).offset & c.size;
  }

  // Where this box's top left lies in the page's plane of stars: its place in the window, and as
  // the page scrolls, the stars [_follow] as fast as it.
  Offset get _anchor {
    final s = _scroll;
    final pixels = s != null && s.hasPixels ? s.pixels : 0.0;
    return localToGlobal(Offset.zero) + Offset(0, pixels * _follow);
  }

  // The stars as drawn now, in this box.
  List<Star> get stars {
    final clear = childRect?.inflate(_clearance);
    final anchor = _anchor;
    final key = (size, clear, anchor, _seed, _density, _scale);
    if (_stars == null || _starsFor != key) {
      if (_tiles.length > 256) _tiles.clear();
      _stars = skyFor(
        size,
        _seed,
        _density,
        clear: clear,
        anchor: anchor,
        scale: _scale,
        tiles: _tiles,
      );
      _starsFor = key;
    }
    return _stars!;
  }

  // The room the window has under this box's top, in a page that scrolls (a sliver's), less what
  // the shell keeps at its foot; null elsewhere.
  double? get _room {
    for (var p = parent; p != null; p = p.parent) {
      if (p is RenderAbstractViewport) return null;
      if (p is RenderSliver) {
        final c = p.constraints;
        return max(0.0, c.viewportMainAxisExtent - c.precedingScrollExtent - _fillReserve);
      }
    }
    return null;
  }

  Size _sizeFor(BoxConstraints constraints, Size inner, {bool fill = false}) {
    final room = fill && _fill && !constraints.hasBoundedHeight ? _room : null;
    return constraints.constrain(
      Size(
        constraints.hasBoundedWidth ? constraints.maxWidth : inner.width,
        constraints.hasBoundedHeight ? constraints.maxHeight : max(inner.height, room ?? 0),
      ),
    );
  }

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = _sizeFor(constraints, Size.zero, fill: true);
      return;
    }
    c.layout(constraints.loosen(), parentUsesSize: true);
    size = _sizeFor(constraints, c.size, fill: true);
    (c.parentData! as BoxParentData).offset = _alignment.alongOffset((size - c.size) as Offset);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _sizeFor(constraints, child?.getDryLayout(constraints.loosen()) ?? Size.zero);

  static final _glow = MaskFilter.blur(BlurStyle.normal, Shadow.convertRadiusToSigma(starGlow));
  static final _halo = MaskFilter.blur(BlurStyle.normal, Shadow.convertRadiusToSigma(1.5));

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    final t = time;
    final soft = Paint();
    final dot = Paint();
    for (final s in stars) {
      final a = s.alphaAt(t);
      final g = s.glintAt(t);
      final p = offset + s.at;
      switch (s.kind) {
        case StarKind.bright:
          soft
            ..maskFilter = _glow
            ..color = _white.withValues(alpha: a * (0.3 + 0.3 * g));
          canvas.drawCircle(p, s.radius * (1.8 + 0.8 * g), soft);
        case StarKind.mid:
          // A TV's GPU is the weakest: its halo a plain faint ring, not blurred.
          soft
            ..maskFilter = onTv ? null : _halo
            ..color = _white.withValues(alpha: a * (onTv ? 0.2 : 0.3));
          canvas.drawCircle(p, s.radius + 0.8, soft);
        case StarKind.faint:
          break;
      }
      dot.color = _white.withValues(alpha: (a + (1 - a) * 0.7 * g).clamp(0.0, 1.0));
      canvas.drawCircle(p, s.radius * (1 + 0.25 * g), dot);
    }
    final c = child;
    if (c != null) context.paintChild(c, offset + (c.parentData! as BoxParentData).offset);
  }
}
