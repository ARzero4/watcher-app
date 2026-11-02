// A shelf that keeps moving, as src/components/Conveyor.jsx. A title that slides out of view
// goes behind the shelf and the next unseen one joins at the other end. It stops when the
// pointer rests on a poster, when it's off screen, and for good when the system asks for less
// motion. Dragging, swiping, or a sideways wheel
// moves it by hand, back through earlier titles too, and it carries on after a moment. Its
// colour trail is the site's: each draw dims a tiny canvas a little and paints the posters
// faintly, stretched behind them.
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
import 'widgets.dart';

const _speed = 26.0; // px per second
const _gap = 20.0;
const _trailScale = 10;
const _trailFade = 0.006;
const _trailInk = 0.1;
const _trailSmear = 1.6;
const _dwell = Duration(milliseconds: 450);
const _handRest = Duration(seconds: 2);
const _flingFade = 0.325; // seconds

double cardWidth(double window) => (window * 0.115).clamp(128, 184);

// How tall a shelf stands, for its trail to sit behind it: heading, card, and their spacing.
double conveyorHeight(double width) => width * 1.5 + 12 + 39 + 4 + 21 + 16;
const shelfHeadHeight = 26.4 + Space.s8;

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

// The trail, drawn by the shelf and shown behind the page by whoever lays shelves out.
class Trail extends ChangeNotifier {
  ui.Image? image;

  void draw(Size size, List<(ui.Image, Rect)> posters) {
    final w = max(1, (size.width / _trailScale).round());
    final h = max(1, (size.height / _trailScale).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final previous = image;
    if (previous != null) canvas.drawImage(previous, Offset.zero, Paint());
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..color = const Color.fromRGBO(0, 0, 0, _trailFade),
    );
    final ink = Paint()
      ..color = const Color.fromRGBO(255, 255, 255, _trailInk)
      ..filterQuality = FilterQuality.low;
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
    final picture = recorder.endRecording();
    image = picture.toImageSync(w, h);
    picture.dispose();
    previous?.dispose();
    notifyListeners();
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }
}

class TrailView extends StatelessWidget {
  const TrailView({super.key, required this.trail});

  final Trail trail;

  @override
  // Clipped, because the blur reaches past the band, where the mask no longer fades it.
  Widget build(BuildContext context) => ClipRect(
    child: ShaderMask(
      shaderCallback: (r) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00000000), Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
        stops: [0, 0.18, 0.82, 1],
      ).createShader(r),
      blendMode: BlendMode.dstIn,
      child: ImageFiltered(
        imageFilter: ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(sigmaX: 56, sigmaY: 56),
          inner: saturate(1.6),
        ),
        child: ListenableBuilder(
          listenable: trail,
          builder: (_, _) => RawImage(
            image: trail.image,
            width: double.infinity,
            height: double.infinity,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.low,
            // Set here because an Opacity around an image filter has no effect.
            opacity: const AlwaysStoppedAnimation(0.75),
          ),
        ),
      ),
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
  bool odd = false;
  bool hovering = false;
  Timer? dwell;
  double window = 0;
  // What has slid out of view, and what was pushed back out by scrolling back to it.
  final past = <data.Title>[];
  final ahead = <data.Title>[];
  bool held = false;
  double fling = 0;
  DateTime? handLast;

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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (items.isEmpty) {
      window = MediaQuery.sizeOf(context).width;
      fill(window, _pixels);
      ticker.start();
    }
  }

  int get _pixels => (cardWidth(window) * MediaQuery.devicePixelRatioOf(context)).round();

  double xOf(int i, double width, double side) {
    final step = cardWidth(width) + _gap;
    final start = side + i * step;
    return widget.direction > 0 ? start : width - start - cardWidth(width);
  }

  bool get onScreen {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return false;
    // Not placed yet, here or above: on Android the page's transition is laid out after the
    // shelf's first tick, and reading through it then would stop the shelf for good.
    for (RenderObject? o = box; o != null; o = o.parent) {
      if (o is RenderBox && !o.hasSize) return false;
    }
    final top = box.localToGlobal(Offset.zero).dy;
    return top < MediaQuery.sizeOf(context).height && top + box.size.height > 0;
  }

  void tick(Duration now) {
    final dt = min(64, (now - last).inMilliseconds);
    last = now;
    if (!mounted || items.isEmpty) return;
    final visible = onScreen;
    if (!visible) return;
    final media = MediaQuery.sizeOf(context);
    window = media.width;
    final w = cardWidth(window);
    final side = edge(window);
    final height = context.size?.height ?? 0;
    odd = !odd;
    if (odd) paintTrail(w, side, height);
    if (fling != 0) {
      move(fling * dt / 1000);
      fling *= exp(-dt / 1000 / _flingFade);
      if (fling.abs() < 8) fling = 0;
      return;
    }
    final hand = handLast;
    if (hovering || held || (hand != null && DateTime.now().difference(hand) < _handRest)) return;
    // Less motion, as the system asks: still by itself, still moved by hand.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;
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
  }

  void onDragEnd(DragEndDetails e) {
    held = false;
    handLast = DateTime.now();
    fling = -widget.direction * e.velocity.pixelsPerSecond.dx;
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

  void paintTrail(double w, double side, double shelfHeight) {
    final band = Size(window, shelfHeight * 2.6);
    final top = shelfHeight * 0.8 + shelfHeadHeight + Space.s2;
    final list = <(ui.Image, Rect)>[];
    for (final (i, m) in items.indexed) {
      final image = posters[m.slug];
      if (image == null) continue;
      final x = xOf(i, window, side) - widget.direction * offset.value;
      final width = w * _trailSmear;
      final left = widget.direction > 0 ? x : x + w - width;
      list.add((image, Rect.fromLTWH(left, top, width, w * 1.5)));
    }
    widget.trail.draw(band, list);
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
          padding: EdgeInsets.only(left: g, right: g, bottom: Space.s8),
          child: ShelfHeading(title: widget.shelf.title, onTap: widget.onHead),
        ),
        Listener(
          onPointerSignal: onWheel,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) {
              held = true;
              fling = 0;
            },
            onHorizontalDragUpdate: (e) => shift(e.delta.dx),
            onHorizontalDragEnd: onDragEnd,
            onHorizontalDragCancel: () => held = false,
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
                height: conveyorHeight(w),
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
      ],
    );
  }
}
