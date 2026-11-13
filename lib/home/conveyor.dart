// A shelf that keeps moving, as src/components/Conveyor.jsx. A title that slides out of view
// goes behind the shelf and the next unseen one joins at the other end. It stops when the
// pointer rests on a poster, a finger is on it or the keyboard is on one, when it's off screen,
// and for good when the system asks for less motion. Dragging, swiping, or a sideways wheel
// moves it by hand, back through earlier titles too, and it carries on after a moment. Its
// colour trail is the site's: each step dims a tiny canvas a little and paints the posters
// faintly, stretched behind them. Off screen, or still, it draws nothing at all.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../data/catalogue.dart' as data;
import '../design/picture.dart';
import '../design/tokens.dart';
import 'poster_options.dart' show posterOptionsOpen;
import 'widgets.dart';

const _speed = 26.0; // px per second
const _gap = 20.0;
const _trailScale = 10;
const _trailFade = 0.006;
const _trailInk = 0.1;
const _trailSmear = 1.6;
// The trail moves on by steps, 30 a second (as it did drawing every other frame of a 60 Hz
// screen), but is drawn only every [_trailBatch] of them, 15 times a second: under its blur
// nothing shows in between, and each draw is a blur. A draw takes all the steps owed, each
// dimming and inking the canvas as one draw used to, so the trail looks the same at any rate.
const _trailSteps = 30.0;
const _trailBatch = 2;
const _trailBlur = 56.0;
const _trailSaturate = 1.6;
const _trailOpacity = 0.75;
const _dwell = Duration(milliseconds: 450);
const _handRest = Duration(seconds: 2);
const _flingFade = 0.325; // seconds

double cardWidth(double window) => (window * 0.115).clamp(128, 184);

// How tall a shelf stands, for its trail to sit behind it: heading, card, and their spacing.
// [text] is the text scale (large text in the phone's settings), which the captions grow with.
double conveyorHeight(double width, [double text = 1]) =>
    width * 1.5 + 12 + (39 + 4 + 21) * text + 16;
double shelfHeadHeight(double width, [double text = 1]) => 26.4 * text + shelfHeadGap(width);
double textScaleOf(BuildContext context) => MediaQuery.textScalerOf(context).scale(1);

// Shuffled the same way all day, as on the site.
List<T> shuffled<T>(List<T> list, String name) {
  final a = [...list];
  var h = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
  int wrap(int v) => v.toSigned(32);
  for (final c in name.codeUnits) {
    h = wrap(wrap(h * 31) + c);
  }
  int next() {
    h = wrap(wrap(h * 1664525) + 1013904223);
    return h & 0xFFFFFFFF;
  }

  for (var i = a.length - 1; i > 0; i--) {
    final j = next() % (i + 1);
    final t = a[i];
    a[i] = a[j];
    a[j] = t;
  }
  return a;
}

// The trail, drawn by the shelf and shown behind the page by whoever lays shelves out. [image] is
// the trail itself, a tenth of the band's size; [shown] is what shows: it saturated, blurred
// and faded out at its top and bottom, at that same small size, stretched over the band. Blurred
// there once a draw (a tenth of the blur, in pixels ten times the size) rather than over the
// whole band at every frame, it looks the same at a sliver of the work.
class Trail extends ChangeNotifier {
  ui.Image? image;
  ui.Image? shown;

  // [steps] of the trail's 30 a second have passed since the last draw.
  void draw(Size size, List<(ui.Image, Rect)> posters, {int steps = 1}) {
    final w = max(1, (size.width / _trailScale).round());
    final h = max(1, (size.height / _trailScale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final previous = image;
    if (previous != null) canvas.drawImage(previous, Offset.zero, Paint());
    final fade = Paint()..color = const Color.fromRGBO(0, 0, 0, _trailFade);
    final ink = Paint()
      ..color = const Color.fromRGBO(255, 255, 255, _trailInk)
      ..filterQuality = FilterQuality.low;
    for (var step = 0; step < max(1, steps); step++) {
      canvas.drawRect(bounds, fade);
      for (final (poster, rect) in posters) {
        canvas.drawImageRect(
          poster,
          Offset.zero & Size(poster.width.toDouble(), poster.height.toDouble()),
          Rect.fromLTWH(
            rect.left / _trailScale,
            rect.top / _trailScale,
            rect.width / _trailScale,
            rect.height / _trailScale,
          ),
          ink,
        );
      }
    }
    final picture = recorder.endRecording();
    image = picture.toImageSync(w, h);
    picture.dispose();
    previous?.dispose();
    final before = shown;
    shown = _soften(image!, bounds);
    before?.dispose();
    notifyListeners();
  }

  static ui.Image _soften(ui.Image trail, Rect bounds) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.saveLayer(
      bounds,
      Paint()
        ..imageFilter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(
            sigmaX: _trailBlur / _trailScale,
            sigmaY: _trailBlur / _trailScale,
          ),
          inner: saturate(_trailSaturate),
        ),
    );
    canvas.drawImage(
      trail,
      Offset.zero,
      Paint()
        ..color = const Color.fromRGBO(0, 0, 0, _trailOpacity)
        ..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    // The fade at the top and bottom, laid over the blurred trail. Its ends sit on the first and
    // last rows' middles, so stretched over the band it reaches nothing at the very edges.
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [
            Color(0x00000000),
            Color(0xFF000000),
            Color(0xFF000000),
            Color(0x00000000),
          ],
          stops: const [0, 0.18, 0.82, 1],
        ).createShader(bounds.deflate(0.5)),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(bounds.width.round(), bounds.height.round());
    picture.dispose();
    return image;
  }

  @override
  void dispose() {
    image?.dispose();
    shown?.dispose();
    super.dispose();
  }
}

class TrailView extends StatelessWidget {
  const TrailView({super.key, required this.trail});

  final Trail trail;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: trail,
    builder: (_, _) => RawImage(
      image: trail.shown,
      width: double.infinity,
      height: double.infinity,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.medium,
    ),
  );
}

class Conveyor extends StatefulWidget {
  const Conveyor({
    super.key,
    required this.shelf,
    required this.seen,
    required this.direction,
    required this.trail,
    required this.onOpen,
    required this.onHead,
  });

  final data.Shelf shelf;
  final Set<String> seen;
  final int direction;
  final Trail trail;
  final ValueChanged<data.Title> onOpen;
  final VoidCallback? onHead;

  @override
  State<Conveyor> createState() => _ConveyorState();
}

class _ConveyorState extends State<Conveyor> with SingleTickerProviderStateMixin {
  late final List<data.Title> order = shuffled(widget.shelf.rows, widget.shelf.title);
  int next = 0;
  final items = <data.Title>[];
  final posters = <String, ui.Image>{};
  final streams = <String, (ImageStream, ImageStreamListener)>{};
  final offset = ValueNotifier<double>(0);
  late final Ticker ticker = createTicker(tick);
  Duration last = Duration.zero;
  // The trail's steps (of [_trailSteps] a second) since it was last drawn.
  double owed = 0;
  bool hovering = false;
  Timer? dwell;
  double window = 0;
  // What has slid out of view, and what was pushed back out by scrolling back to it.
  final past = <data.Title>[];
  final ahead = <data.Title>[];
  bool held = false;
  // A finger rests on the shelf, perhaps about to tap a poster.
  bool touched = false;
  // A card in the shelf has the keyboard's focus.
  bool focused = false;
  double fling = 0;
  DateTime? handLast;
  // The page's scrolling, which brings a stopped shelf back on screen.
  ScrollPosition? page;

  data.Title? take() {
    if (ahead.isNotEmpty) return ahead.removeLast();
    while (next < order.length) {
      final m = order[next++];
      if (widget.seen.add(m.slug)) return m;
    }
    return null;
  }

  void watchPoster(data.Title m, int pixels) {
    if (m.poster == null) return;
    final stream = ResizeImage.resizeIfNeeded(
      pixels,
      null,
      NetPicture(data.posterUrl(m.poster!, pixels)),
    ).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      posters[m.slug]?.dispose();
      posters[m.slug] = info.image;
      // A still shelf draws once more, for the new poster's colour in the trail.
      wake();
    }, onError: (_, _) {});
    stream.addListener(listener);
    streams[m.slug] = (stream, listener);
  }

  void forget(data.Title m) {
    final s = streams.remove(m.slug);
    s?.$1.removeListener(s.$2);
    posters.remove(m.slug)?.dispose();
  }

  void fill(double width, int pixels) {
    for (var n = (width / 150).ceil() + 3; n > 0; n--) {
      final m = take();
      if (m == null) break;
      items.add(m);
      watchPoster(m, pixels);
    }
  }

  // A window grown wider shows more of the shelf: cards are added until they reach past its
  // far edge by two, so no empty band shows at the end.
  void topUp(double width) {
    final step = cardWidth(width) + _gap;
    while (edge(width) - offset.value + items.length * step < width + 2 * step) {
      final m = take();
      if (m == null) break;
      items.add(m);
      watchPoster(m, _pixels);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    window = MediaQuery.sizeOf(context).width;
    if (items.isEmpty) {
      fill(window, _pixels);
      ticker.start();
    } else {
      topUp(window);
    }
    final now = Scrollable.maybeOf(context)?.position;
    if (now != page) {
      page?.removeListener(wake);
      page = now;
      page?.addListener(wake);
    }
    wake();
  }

  // Starts drawing again once the shelf is back on screen, or moved by hand.
  void wake() {
    if (!mounted || items.isEmpty || ticker.isActive || onScreen == false) return;
    last = Duration.zero;
    ticker.start();
  }

  int get _pixels => (cardWidth(window) * MediaQuery.devicePixelRatioOf(context)).round();

  double xOf(int i, double width, double side) {
    final step = cardWidth(width) + _gap;
    final start = side + i * step;
    return widget.direction > 0 ? start : width - start - cardWidth(width);
  }

  // Null while it isn't placed yet, here or above: on Android the page's transition is laid out
  // after the shelf's first tick, and stopping on what it reads then would stop it for good.
  bool? get onScreen {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return null;
    for (RenderObject? o = box; o != null; o = o.parent) {
      if (o is RenderBox && !o.hasSize) return null;
    }
    final top = box.localToGlobal(Offset.zero).dy;
    return top < MediaQuery.sizeOf(context).height && top + box.size.height > 0;
  }

  void tick(Duration now) {
    final dt = min(64, (now - last).inMilliseconds);
    last = now;
    if (!mounted || items.isEmpty) return;
    final visible = onScreen;
    if (visible == null) return;
    if (!visible) {
      // Scrolling it back into view starts it again (wake).
      ticker.stop();
      return;
    }
    final media = MediaQuery.sizeOf(context);
    window = media.width;
    final w = cardWidth(window);
    final side = edge(window);
    final height = context.size?.height ?? 0;
    owed += dt * _trailSteps / 1000;
    final drawn = owed >= _trailBatch;
    if (drawn) paintTrail(w, side, height);
    // A poster's options are open: everything stands still under them.
    if (posterOptionsOpen.value) {
      fling = 0;
      return;
    }
    if (fling != 0) {
      move(fling * dt / 1000);
      fling *= exp(-dt / 1000 / _flingFade);
      if (fling.abs() < 8) fling = 0;
      return;
    }
    final hand = handLast;
    if (held || touched || (hand != null && DateTime.now().difference(hand) < _handRest)) {
      return;
    }
    // Less motion, as the system asks: still by itself, still moved by hand. Once a hand's move
    // has settled there's nothing left to draw until the next one.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      if (!drawn) paintTrail(w, side, height);
      ticker.stop();
      return;
    }
    if (hovering || focused) return;
    move(_speed * dt / 1000);
  }

  // Slides the shelf along, bringing titles in at whichever end needs them.
  void move(double by) {
    final w = cardWidth(window);
    final side = edge(window);
    final step = w + _gap;
    var at = offset.value + by;
    var changed = false;
    while (at >= side + step) {
      final fresh = take();
      if (fresh == null) {
        at = side + step - 0.01;
        break;
      }
      at -= step;
      final gone = items.removeAt(0);
      forget(gone);
      past.add(gone);
      items.add(fresh);
      watchPoster(fresh, _pixels);
      changed = true;
    }
    while (at < side && past.isNotEmpty) {
      at += step;
      final back = items.removeLast();
      forget(back);
      ahead.add(back);
      final earlier = past.removeLast();
      items.insert(0, earlier);
      watchPoster(earlier, _pixels);
      changed = true;
    }
    offset.value = max(0, at);
    if (changed) setState(() {});
  }

  // A hand moved the posters by this much on screen.
  void shift(double dx) {
    handLast = DateTime.now();
    fling = 0;
    move(-widget.direction * dx);
    wake();
  }

  void onDragEnd(DragEndDetails e) {
    held = false;
    handLast = DateTime.now();
    fling = -widget.direction * e.velocity.pixelsPerSecond.dx;
    wake();
  }

  // A sideways wheel or Shift and the wheel. An upright wheel stays with the page.
  void onWheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final shifted = HardwareKeyboard.instance.isShiftPressed;
    if (!shifted && e.scrollDelta.dx.abs() <= e.scrollDelta.dy.abs()) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (event) {
      final d = (event as PointerScrollEvent).scrollDelta;
      shift(-(d.dx != 0 ? d.dx : d.dy));
    });
  }

  // Draws the trail with the steps owed, one at least.
  void paintTrail(double w, double side, double shelfHeight) {
    final steps = max(1, owed.floor());
    owed = max(0, owed - steps);
    final band = Size(window, shelfHeight * 2.6);
    final top = shelfHeight * 0.8 + shelfHeadHeight(window, textScaleOf(context)) + Space.s2;
    final list = <(ui.Image, Rect)>[];
    for (final (i, m) in items.indexed) {
      final image = posters[m.slug];
      if (image == null) continue;
      final x = xOf(i, window, side) - widget.direction * offset.value;
      final width = w * _trailSmear;
      final left = widget.direction > 0 ? x : x + w - width;
      list.add((image, Rect.fromLTWH(left, top, width, w * 1.5)));
    }
    widget.trail.draw(band, list, steps: steps);
  }

  void lift() {
    if (!touched) return;
    touched = false;
    handLast = DateTime.now();
    wake();
  }

  void onCardHover(bool inside) {
    dwell?.cancel();
    if (inside) {
      dwell = Timer(_dwell, () => hovering = true);
    } else {
      hovering = false;
    }
  }

  @override
  void dispose() {
    page?.removeListener(wake);
    ticker.dispose();
    dwell?.cancel();
    for (final m in [...items]) {
      forget(m);
    }
    offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final width = MediaQuery.sizeOf(context).width;
    final g = gutter(width);
    final w = cardWidth(width);
    final side = edge(width);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.only(left: g, right: g, bottom: shelfHeadGap(width)),
          child: ShelfHeading(title: widget.shelf.title, onTap: widget.onHead),
        ),
        Listener(
          onPointerSignal: onWheel,
          // A finger down holds the shelf still, as the mouse resting on a poster does, and it
          // carries on a moment after the finger lifts.
          onPointerDown: (e) {
            if (e.kind == PointerDeviceKind.touch) touched = true;
          },
          onPointerUp: (_) => lift(),
          onPointerCancel: (_) => lift(),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) {
              held = true;
              fling = 0;
            },
            onHorizontalDragUpdate: (e) => shift(e.delta.dx),
            onHorizontalDragEnd: onDragEnd,
            onHorizontalDragCancel: () => held = false,
            child: Focus(
              // Only listens: a card being chosen with the keyboard holds the shelf still.
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (inside) => focused = inside,
              child: ShaderMask(
                shaderCallback: (r) => const LinearGradient(
                  colors: [
                    Color(0x00000000),
                    Color(0xFF000000),
                    Color(0xFF000000),
                    Color(0x00000000),
                  ],
                  stops: [0, 0.06, 0.94, 1],
                ).createShader(r),
                blendMode: BlendMode.dstIn,
                child: SizedBox(
                  height: conveyorHeight(w, textScaleOf(context)),
                  child: ClipRect(
                    child: ValueListenableBuilder<double>(
                      valueListenable: offset,
                      builder: (_, at, child) => Transform.translate(
                        offset: Offset(-widget.direction * at, 0),
                        child: child,
                      ),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          for (final (i, m) in items.indexed)
                            Positioned(
                              key: ValueKey(m.slug),
                              left: xOf(i, width, side),
                              top: Space.s2,
                              width: w,
                              child: RepaintBoundary(
                                child: PosterCard(
                                  movie: m,
                                  width: w,
                                  onTap: () => widget.onOpen(m),
                                  onHover: onCardHover,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
