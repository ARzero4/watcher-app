// A shelf that keeps moving, as src/components/Conveyor.jsx. A title that slides out of view
// goes behind the shelf and the next unseen one joins at the other end; once the shelf's own
// titles run out it goes round them again, so it never comes to an end. It stops when the
// pointer rests on a poster, a finger is on it or the keyboard is on one, when it's off screen,
// while a film plays in the mini player or Watcher is out of sight, and for good when the system
// asks for less motion. Dragging, swiping, or a sideways wheel moves it by hand, back through
// earlier titles too, and it carries on after a moment. A card reached with the keyboard or a
// remote slides into view. Titles marked Not for me, or that leave the shelf's list (no source
// any more), go from it at once; titles that come back join it as it moves. Its colour trail is
// the posters smeared behind their way of travel, blurred: drawn once as the cards change, and
// slid along with them in between, so a moving shelf draws next to nothing.
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show SliverMultiBoxAdaptorParentData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../data/catalogue.dart' as data;
import '../design/picture.dart';
import '../player/mini_player.dart' show MiniPlayer;
import '../design/tokens.dart';
import 'poster_options.dart' show posterOptionsOpen, releaseCaption;
import 'widgets.dart';

const _speed = 26.0; // px per second
const _gap = 20.0;
const _trailScale = 10;
const _trailSmear = 1.6;
// Behind each poster, copies of it fading away, as the trail left by a shelf moving at its own
// speed for a few seconds: each [_trailStep] further back and [_trailFade] as strong.
const _trailCopies = 14;
const _trailStep = 20.0;
const _trailFade = 0.87;
const _trailInk = 0.7;
const _trailBlur = 56.0;
const _trailSaturate = 1.6;
const _trailOpacity = 0.75;
const _dwell = Duration(milliseconds: 450);
const _handRest = Duration(seconds: 2);
const _flingFade = 0.325; // seconds
// Standing still this long, nothing is left to draw: the ticker stops until it moves.
const _settle = 0.5; // seconds
// How many titles that slid out of view are kept to scroll back to.
const _pastKept = 200;

// A card about 11.5% of the window across (128 to 184). Off a phone, a little more or less, so a
// whole number of cards fills the page's column between its margins: at rest a shelf's cards
// meet both margins, never a card cut at one side only.
double cardWidth(double window) {
  final w = (window * 0.115).clamp(128.0, 184.0);
  if (window <= phoneWidth) return w;
  final room = window - 2 * gutter(window) + _gap;
  return room / max(1, (room / (w + _gap)).round()) - _gap;
}

// Where a shelf's heading and its cards at rest start: the page's margin, in the middle 1600 of a
// big screen, Home's shelves too (with [bleed] they still move out past it to the window's edge,
// shelfFadeFrom).
double shelfMargin(double width, {bool bleed = false}) => gutter(width);

// Where a moving shelf's fade ends at each end, as a share of its width: on its margin, where its
// heading starts, so a card there shows whole. It fades in over the margin, from the window's
// very edge; on a page's shelves on a very wide window over at most 160 points of it, where the
// cards go out of sight before the window's edge.
double shelfFade(Size window, {bool bleed = false}) =>
    shelfMargin(window.width, bleed: bleed) / window.width;
double shelfFadeFrom(Size window, {bool bleed = false}) =>
    bleed ? 0 : max(0.0, gutter(window.width) - 160) / window.width;

// Where a shelf's cards start, at rest, along its way of moving from the end it starts at: a
// card on the headings' left edge whichever way the shelf moves. One moving left starts there;
// one moving right starts from the window's right side, a part of a card's step in from it, so
// that one of its cards still lands on that edge.
//
// Home's shelves ([bleed]) run to the window's very edges: their first card starts a step before
// that place, past the edge, so the cards always reach both edges as they move, rather than
// leaving the margin empty at the start, and at the end each card goes from (up to 160 points on
// a wide screen once the shelves moved into the page's middle column). A card still comes to
// rest on the headings' edge, a step on.
double shelfLead(double width, int direction, {bool bleed = false}) {
  final g = shelfMargin(width, bleed: bleed);
  final w = cardWidth(width);
  final step = w + _gap;
  final at = direction > 0 ? g : (width - w - g) % step;
  if (!bleed || at <= 0) return at;
  return at - step * (at / step).ceil();
}

// How tall a shelf stands, for its trail to sit behind it: heading, card, and their spacing.
// [text] is the text scale (large text in the phone's settings), which the captions grow with.
double conveyorHeight(double width, [double text = 1]) =>
    width * 1.5 + 12 + (39 + 4 + 21) * text + 16;
double shelfHeadHeight(double width, [double text = 1]) =>
    headingSize(width) * 1.2 * text + shelfHeadGap(width);
double textScaleOf(BuildContext context) => MediaQuery.textScalerOf(context).scale(1);

// Shuffled the same way all day, as on the site: the day here, as the hero's is, not in UTC.
List<T> shuffled<T>(List<T> list, String name) {
  final a = [...list];
  var h = _today;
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

// The trail, drawn by the shelf and shown behind the page by whoever lays shelves out. [shown]
// is the posters smeared behind their way of travel, saturated, blurred and faded out at its top
// and bottom, a tenth of the band's size, stretched over it. It's drawn only when the cards
// change (one slides out, a poster arrives) and is moved along with the shelf in between by
// [shift], so a moving shelf costs a sliding picture, not a blur at every step. The band reaches
// [pad] past each side of the window, so the slide never shows its end.
class Trail extends ChangeNotifier {
  ui.Image? shown;
  double pad = 0;
  // How far the posters have moved on screen since it was drawn.
  final shift = ValueNotifier<double>(0);
  // How many times it has been drawn, and how many posters it was last drawn from (tests).
  int draws = 0;
  int inked = 0;
  // Put away with its shelf: nothing is drawn into it or moved any more.
  bool gone = false;
  // Where it was last laid on the window, by the shelves' list (tests).
  Rect? laid;

  void slide(double dx) {
    if (!gone) shift.value = dx;
  }

  // [posters] in the band's own space, which starts [pad] left of the window. [direction] is
  // the way the posters move: 1 to the left, so the trail lies to their right.
  void draw(Size size, List<(ui.Image, Rect)> posters, {int direction = 1, double pad = 0}) {
    if (gone) return;
    final w = max(1, (size.width / _trailScale).round());
    final h = max(1, (size.height / _trailScale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final ink = Paint()..filterQuality = FilterQuality.low;
    for (var k = _trailCopies - 1; k >= 0; k--) {
      ink.color = Color.fromRGBO(255, 255, 255, _trailInk * pow(_trailFade, k));
      for (final (poster, rect) in posters) {
        final back = rect.shift(Offset(direction * k * _trailStep, 0));
        canvas.drawImageRect(
          poster,
          Offset.zero & Size(poster.width.toDouble(), poster.height.toDouble()),
          Rect.fromLTWH(
            back.left / _trailScale,
            back.top / _trailScale,
            back.width / _trailScale,
            back.height / _trailScale,
          ),
          ink,
        );
      }
    }
    final picture = recorder.endRecording();
    final image = picture.toImageSync(w, h);
    picture.dispose();
    final before = shown;
    shown = _soften(image, bounds);
    image.dispose();
    before?.dispose();
    this.pad = pad;
    shift.value = 0;
    draws++;
    inked = posters.length;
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
    gone = true;
    shown?.dispose();
    shown = null;
    shift.dispose();
    super.dispose();
  }
}

// A trail shown on its own, outside the shelves' list (a search's row of posters): its picture on
// a layer of its own, slid along by its shift.
class TrailView extends StatelessWidget {
  const TrailView({super.key, required this.trail});

  final Trail trail;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: trail,
    builder: (_, _) {
      final image = trail.shown;
      if (image == null) return const SizedBox.shrink();
      return LayoutBuilder(
        builder: (_, box) => ValueListenableBuilder<double>(
          valueListenable: trail.shift,
          // Only moved: the picture itself is its own layer, drawn once.
          child: RepaintBoundary(
            child: RawImage(
              image: image,
              width: box.maxWidth + 2 * trail.pad,
              height: box.maxHeight,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.low,
            ),
          ),
          builder: (_, dx, child) => Transform.translate(
            offset: Offset(dx, 0),
            child: OverflowBox(
              minWidth: box.maxWidth + 2 * trail.pad,
              maxWidth: box.maxWidth + 2 * trail.pad,
              child: child,
            ),
          ),
        ),
      );
    },
  );
}

// The posters a trail is drawn from, decoded at the cards' size: each watched once, while a card
// shows it, and [changed] told as each arrives, so the trail is drawn again with its colour. One
// already decoded arrives at once, before [watch] returns.
class TrailPosters {
  TrailPosters(this.changed);

  final VoidCallback changed;
  final images = <String, ui.Image>{};
  final _streams = <String, (ImageStream, ImageStreamListener)>{};
  bool _done = false;

  // The same picture as the card's own (PosterCard), so it's decoded once for both.
  static ImageProvider providerOf(String poster, int pixels) =>
      ResizeImage.resizeIfNeeded(pixels, null, NetPicture(data.posterUrl(poster, pixels)));

  Iterable<String> get watched => _streams.keys;

  void watch(data.Title m, int pixels) {
    if (_done || m.poster == null || _streams.containsKey(m.slug)) return;
    final stream = providerOf(m.poster!, pixels).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      if (_done) return info.image.dispose();
      images[m.slug]?.dispose();
      images[m.slug] = info.image;
      changed();
    }, onError: (_, _) {});
    _streams[m.slug] = (stream, listener);
    stream.addListener(listener);
  }

  void forget(String slug) {
    final s = _streams.remove(slug);
    s?.$1.removeListener(s.$2);
    images.remove(slug)?.dispose();
  }

  void dispose() {
    _done = true;
    for (final (stream, listener) in _streams.values) {
      stream.removeListener(listener);
    }
    _streams.clear();
    for (final image in images.values) {
      image.dispose();
    }
    images.clear();
  }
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
    this.hide,
    this.bleed = false,
    this.onShown,
  });

  final data.Shelf shelf;
  // Across the window's whole width, its heading on the window's edge margin (shelfMargin).
  final bool bleed;
  // Told whether it has anything to show, as that changes: a shelf with nothing takes no place.
  final ValueChanged<bool>? onShown;
  // Titles kept off the shelf (marked Not for me), never taken.
  final bool Function(String slug)? hide;
  final Set<String> seen;
  final int direction;
  final Trail trail;
  final ValueChanged<data.Title> onOpen;
  final VoidCallback? onHead;

  @override
  State<Conveyor> createState() => _ConveyorState();
}

// Where a shelf was when its page went, kept while Watcher runs, so Back finds it as it was
// left: the same cards, at the same place. Its titles stay its own in the shelves' [seen] until
// it's back, or until it can't be (another day, another list), when they're let go.
class _Kept {
  _Kept(_ConveyorState s)
    : day = _today,
      rows = _listOf(s.widget.shelf.rows),
      seen = s.widget.seen,
      next = s.next,
      again = s.again,
      cards = s.cards,
      offset = s.offset.value,
      mine = [...s.mine],
      items = [...s.items],
      past = [...s.past],
      ahead = [...s.ahead];

  // The day, and the shelf's list (its titles in order, hashed): its order is the day's, and its
  // cards from that list.
  final int day, rows, next, again, cards;
  final Set<String> seen;
  final double offset;
  final List<data.Title> mine;
  final List<_Card> items, past, ahead;

  // The shelf won't come back as it was: its titles are free for the shelves to take again,
  // itself too, rather than being skipped as already shown.
  void letGo() => seen.removeAll([for (final m in mine) m.slug]);
}

int _listOf(List<data.Title> rows) => Object.hashAll([for (final m in rows) m.slug]);

final _kept = <String, _Kept>{};

// Every shelf starts afresh (tests).
@visibleForTesting
void forgetShelves() => _kept.clear();

int get _today => DateTime.now().difference(DateTime(2000)).inDays;

// A card on the shelf. A title can come round again, so each card has its own number.
class _Card {
  _Card(this.movie, this.id);

  final data.Title movie;
  final int id;
}

class _ConveyorState extends State<Conveyor> with SingleTickerProviderStateMixin {
  late List<data.Title> order = shuffled(widget.shelf.rows, widget.shelf.title);
  int next = 0;
  // The titles this shelf has taken, in order, to go round again once there are no new ones.
  final mine = <data.Title>[];
  int again = 0;
  int cards = 0;
  final items = <_Card>[];
  // The trail is drawn again, with each new poster's colour.
  late final posters = TrailPosters(() {
    stale = true;
    wake();
  });
  final offset = ValueNotifier<double>(0);
  late final Ticker ticker = createTicker(tick);
  Duration last = Duration.zero;
  // The cards changed since the trail was drawn, and where the shelf was when it was.
  bool stale = true;
  double drawnAt = 0;
  // Watcher is out of sight (minimised, or behind other apps on a phone).
  bool hidden = false;
  late final AppLifecycleListener life;
  bool hovering = false;
  Timer? dwell;
  double window = 0;
  // What has slid out of view, and what was pushed back out by scrolling back to it.
  final past = <_Card>[];
  final ahead = <_Card>[];
  bool held = false;
  // A finger rests on the shelf, perhaps about to tap a poster.
  bool touched = false;
  // A card in the shelf has the keyboard's focus.
  bool focused = false;
  double fling = 0;
  DateTime? handLast;
  // The page's scrolling, which brings a stopped shelf back on screen.
  ScrollPosition? page;
  // How far the shelf still slides to bring a focused card into view.
  double aim = 0;
  // Seconds the shelf has stood still, for the trail to settle before drawing stops.
  double still = 0;

  _Card? take() {
    if (ahead.isNotEmpty) return ahead.removeLast();
    while (next < order.length) {
      final m = order[next++];
      if (widget.hide?.call(m.slug) ?? false) continue;
      if (widget.seen.add(m.slug)) {
        mine.add(m);
        return _Card(m, cards++);
      }
    }
    final m = repeat();
    return m == null ? null : _Card(m, cards++);
  }

  // Out of new titles, the shelf goes round its own again from the first. One with too few to go
  // round without showing a title twice at once takes in the rest of its list, which other
  // shelves show too. One that got none at all stays hidden.
  data.Title? repeat() {
    if (mine.isEmpty) return null;
    final round = mine.length > items.length + 2 ? mine : order;
    final showing = {for (final c in items) c.movie.slug};
    for (var tries = 0; tries < round.length; tries++) {
      final m = round[again++ % round.length];
      if (!showing.contains(m.slug) && !(widget.hide?.call(m.slug) ?? false)) return m;
    }
    // Fewer titles than fit on the screen: one shows twice, never one kept off.
    for (var tries = 0; tries < round.length; tries++) {
      final m = round[again++ % round.length];
      if (!(widget.hide?.call(m.slug) ?? false)) return m;
    }
    return null;
  }

  // A title can be on two cards at once, so its poster is watched once and kept while either
  // shows.
  void watchPoster(data.Title m, int pixels) => posters.watch(m, pixels);

  void forget(data.Title m) {
    if (items.any((c) => c.movie.slug == m.slug)) return;
    posters.forget(m.slug);
  }

  // Enough cards to fill the window and two more past its far edge, so no empty band shows at
  // the end as they move; no more are built. A window grown wider gets more the same way.
  void topUp(double width) {
    final step = cardWidth(width) + _gap;
    while (lead(width) - offset.value + items.length * step < width + 2 * step) {
      final card = take();
      if (card == null) break;
      items.add(card);
      watchPoster(card.movie, _pixels);
    }
  }

  // Not by its way of moving, which a shelf above it coming or going turns round.
  String get keptAs => widget.shelf.id ?? widget.shelf.href ?? widget.shelf.title;

  @override
  void initState() {
    super.initState();
    // Options closed over the shelf: it carries on. So does a film leaving the mini player.
    posterOptionsOpen.addListener(wake);
    MiniPlayer.shared.addListener(wake);
    life = AppLifecycleListener(
      onStateChange: (state) {
        hidden = state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
        hidden ? ticker.stop() : wake();
      },
    );
    restore();
  }

  // Watcher out of sight (minimised, another app in front): nothing to draw. A film in the mini
  // player over Home doesn't stop them: the shelves move on under it (asked 16 Dec).
  bool get paused => hidden;

  // The shelf's list changed (Home's own shelves made again, a title with no source left out or
  // one back), or a title was kept off it (Not for me): the shelf takes it in as it is.
  @override
  void didUpdateWidget(Conveyor old) {
    super.didUpdateWidget(old);
    Set<String>? allowed;
    if (!identical(old.shelf.rows, widget.shelf.rows)) {
      final was = [for (final m in old.shelf.rows) m.slug];
      final now = [for (final m in widget.shelf.rows) m.slug];
      if (!listEquals(was, now)) {
        allowed = now.toSet();
        order = shuffled(widget.shelf.rows, widget.shelf.title);
        // From the start of the new order: titles this shelf already showed are in [seen], so
        // only the new ones are taken.
        next = 0;
        mine.removeWhere((m) => !allowed!.contains(m.slug));
      }
    }
    prune(allowed);
    // Turned round, so it moves against its neighbours: its trail drawn again the other way.
    if (old.direction != widget.direction) {
      aim = 0;
      fling = 0;
      stale = true;
      wake();
    }
  }

  // Takes off the shelf what it may no longer show: kept off ([Conveyor.hide]), or not in
  // [allowed] (its list now).
  void prune([Set<String>? allowed]) {
    bool gone(_Card c) =>
        (widget.hide?.call(c.movie.slug) ?? false) ||
        (allowed != null && !allowed.contains(c.movie.slug));
    past.removeWhere(gone);
    ahead.removeWhere(gone);
    final going = items.where(gone).toList();
    if (going.isEmpty) return;
    items.removeWhere(gone);
    for (final c in going) {
      forget(c.movie);
    }
    stale = true;
    if (window > 0 && mounted) {
      if (items.isEmpty) offset.value = 0;
      topUp(window);
    }
    wake();
  }

  // The shelf as it was left, if it's the same shelf on the same day (its order is the day's)
  // with the same list (not another country's, or a catalogue's since).
  void restore() {
    final kept = _kept.remove(keptAs);
    if (kept == null) return;
    if (kept.day != _today || kept.rows != _listOf(widget.shelf.rows)) {
      kept.letGo();
      return;
    }
    final was = kept;
    next = was.next;
    again = was.again;
    cards = was.cards;
    mine.addAll(was.mine);
    items.addAll(was.items);
    past.addAll(was.past);
    ahead.addAll(was.ahead);
    offset.value = was.offset;
    widget.seen.addAll([for (final m in mine) m.slug]);
    // Anything marked Not for me since stays off.
    prune();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    window = MediaQuery.sizeOf(context).width;
    if (items.isEmpty) {
      topUp(window);
      // A shelf with nothing to show asks for no frames at all.
      if (items.isNotEmpty && !ticker.isActive) ticker.start();
    } else {
      // Brought back as it was: its posters are looked for again.
      for (final c in items) {
        watchPoster(c.movie, _pixels);
      }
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

  // Starts drawing again once the shelf is back on screen, moved by hand, or free to move. Held
  // under the mini player, a shelf whose cards changed (one that just came, as "Because you
  // watched" does for the film in the box) still draws its trail, once.
  void wake() {
    still = 0;
    if (!mounted || items.isEmpty || ticker.isActive || hidden) return;
    if ((paused && !stale) || onScreen == false) return;
    last = Duration.zero;
    ticker.start();
  }

  int get _pixels => (cardWidth(window) * MediaQuery.devicePixelRatioOf(context)).round();

  double lead(double width) => shelfLead(width, widget.direction, bleed: widget.bleed);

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
      // A list's part not placed in it yet (just built, or moved among the others).
      if (o.parentData case SliverMultiBoxAdaptorParentData(layoutOffset: null)) return null;
    }
    // Measured in the app's own space, which a smaller or larger display size scales on screen.
    final root = Overlay.maybeOf(context)?.context.findRenderObject();
    final top = box.localToGlobal(Offset.zero, ancestor: root is RenderBox ? root : null).dy;
    return top < MediaQuery.sizeOf(context).height && top + box.size.height > 0;
  }

  void tick(Duration now) {
    // In milliseconds, to the microsecond: whole ones move it unevenly at 120 Hz and up.
    final dt = min(64.0, (now - last).inMicroseconds / 1000);
    last = now;
    if (!mounted) return;
    if (items.isEmpty || hidden) {
      // Nothing to move, or out of sight: a change wakes it (wake).
      ticker.stop();
      return;
    }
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
    final side = lead(window);
    final height = context.size?.height ?? 0;
    // Drawn when the cards changed; slid along with the shelf otherwise.
    if (stale) {
      paintTrail(w, side, height);
    } else {
      widget.trail.slide(-widget.direction * (offset.value - drawnAt));
    }
    // Out of sight, its trail drawn: coming back wakes it (wake).
    if (paused) {
      ticker.stop();
      return;
    }
    // A poster's options are open: everything stands still under them.
    if (posterOptionsOpen.value) {
      fling = 0;
      return rest(dt);
    }
    // A focused card coming into view: quickly at first, slowing as it arrives.
    if (aim != 0) {
      // The first frame after a start has no time in it yet: nothing to move by.
      if (dt == 0) return;
      final by = aim.sign * min(aim.abs(), max(400.0, aim.abs() * 10) * dt / 1000);
      aim = move(by) ? aim - by : 0;
      if (aim.abs() < 0.5) aim = 0;
      still = 0;
      return;
    }
    if (fling != 0) {
      move(fling * dt / 1000);
      fling *= exp(-dt / 1000 / _flingFade);
      if (fling.abs() < 8) fling = 0;
      still = 0;
      return;
    }
    final hand = handLast;
    if (hand != null && DateTime.now().difference(hand) < _handRest) {
      still = 0;
      return;
    }
    if (held || touched) return rest(dt);
    // Less motion, as the system asks: still by itself, still moved by hand. Once a hand's move
    // has settled there's nothing left to draw until the next one.
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      widget.trail.slide(-widget.direction * (offset.value - drawnAt));
      ticker.stop();
      return;
    }
    if (hovering || focused || !move(_speed * dt / 1000)) return rest(dt);
    still = 0;
  }

  // Held still: after a moment nothing is drawn until the shelf can move again (wake).
  void rest(double dt) {
    still += dt / 1000;
    if (still > _settle) ticker.stop();
  }

  // A card reached with the keyboard or a remote slides into view, a card's width clear of the
  // shelf's ends where there's room, so the next one along is in reach too.
  void reveal(_Card card) {
    final i = items.indexOf(card);
    if (i < 0 || !mounted) return;
    final w = cardWidth(window);
    final step = w + _gap;
    // Clear of the faded ends too.
    final end = shelfMargin(window, bleed: widget.bleed);
    final room = window - 2 * end >= w + 2 * step ? step : 0.0;
    // Along the way the shelf moves, from its starting end.
    final at = lead(window) + i * step - offset.value;
    var by = 0.0;
    if (at < end + room) {
      // Back no further than the titles it has to go back to.
      by = max(at - end - room, -(offset.value + past.length * step));
    } else if (at + w > window - end - room) {
      by = at + w - (window - end - room);
    }
    if (by.abs() < 0.5) return;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      move(by);
      return;
    }
    aim = by;
    wake();
  }

  // Slides the shelf along, bringing titles in at whichever end needs them. False when it
  // couldn't move at all.
  bool move(double by) {
    final w = cardWidth(window);
    final side = lead(window);
    final step = w + _gap;
    final before = offset.value;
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
      forget(gone.movie);
      past.add(gone);
      if (past.length > _pastKept) past.removeAt(0);
      items.add(fresh);
      watchPoster(fresh.movie, _pixels);
      changed = true;
    }
    while (at < side && past.isNotEmpty) {
      at += step;
      final back = items.removeLast();
      forget(back.movie);
      ahead.add(back);
      final earlier = past.removeLast();
      items.insert(0, earlier);
      watchPoster(earlier.movie, _pixels);
      changed = true;
    }
    offset.value = max(0, at);
    if (changed) {
      stale = true;
      setState(() {});
    }
    return changed || offset.value != before;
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

  // Draws the trail for the cards as they are now, over a band a card wider than the window on
  // each side, which it then slides along within.
  void paintTrail(double w, double side, double shelfHeight) {
    stale = false;
    drawnAt = offset.value;
    final pad = w + _gap;
    final band = Size(window + 2 * pad, shelfHeight * 2.6);
    final top = shelfHeight * 0.8 + shelfHeadHeight(window, textScaleOf(context)) + Space.s2;
    final list = <(ui.Image, Rect)>[];
    for (final (i, card) in items.indexed) {
      final image = posters.images[card.movie.slug];
      if (image == null) continue;
      final x = xOf(i, window, side) - widget.direction * offset.value + pad;
      final width = w * _trailSmear;
      final left = widget.direction > 0 ? x : x + w - width;
      list.add((image, Rect.fromLTWH(left, top, width, w * 1.5)));
    }
    widget.trail.draw(band, list, direction: widget.direction, pad: pad);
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
      wake();
    }
  }

  @override
  void dispose() {
    _kept.remove(keptAs)?.letGo();
    _kept[keptAs] = _Kept(this);
    if (_kept.length > 40) _kept.remove(_kept.keys.first)?.letGo();
    page?.removeListener(wake);
    posterOptionsOpen.removeListener(wake);
    MiniPlayer.shared.removeListener(wake);
    life.dispose();
    ticker.dispose();
    dwell?.cancel();
    posters.dispose();
    offset.dispose();
    super.dispose();
  }

  // Whether it last said it had anything to show.
  bool? told;

  // Each card's own part, built once and kept while its size stays the same: a card sliding in
  // or out rebuilds only that card, not every poster on the shelf (a hitch every few seconds on
  // a slow box). Its taps and hover read the shelf as it is when they come.
  final _built = <int, (double, bool, Widget)>{};

  Widget cardOf(_Card card, double w, bool soon) {
    if (_built[card.id] case (final at, final s, final kept) when at == w && s == soon) return kept;
    final made = RepaintBoundary(
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (on) {
          if (on) reveal(card);
        },
        child: PosterCard(
          movie: card.movie,
          width: w,
          caption: soon ? releaseCaption(card.movie) : null,
          onTap: () => widget.onOpen(card.movie),
          onHover: onCardHover,
        ),
      ),
    );
    _built[card.id] = (w, soon, made);
    return made;
  }

  @override
  Widget build(BuildContext context) {
    if (_built.length > items.length) {
      final shown = {for (final c in items) c.id};
      _built.removeWhere((id, _) => !shown.contains(id));
    }
    if (widget.onShown case final onShown? when told != items.isNotEmpty) {
      told = items.isNotEmpty;
      final now = told!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) onShown(now);
      });
    }
    if (items.isEmpty) return const SizedBox.shrink();
    final width = MediaQuery.sizeOf(context).width;
    final g = shelfMargin(width, bleed: widget.bleed);
    final w = cardWidth(width);
    final side = lead(width);
    final fade = shelfFade(MediaQuery.sizeOf(context), bleed: widget.bleed);
    final from = shelfFadeFrom(MediaQuery.sizeOf(context), bleed: widget.bleed);
    // The Coming soon shelf's cards say when each comes out, under its name.
    final soon = widget.shelf.id == 'soon';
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
              onFocusChange: (inside) {
                focused = inside;
                if (!inside) wake();
              },
              // The band moves at every frame: only it is drawn again, not the page around it.
              // Its ends fade into the page: painted over it, the page's black and the trail
              // under it, rather than masking the moving band out of a layer of its own.
              child: SizedBox(
                height: conveyorHeight(w, textScaleOf(context)),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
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
                              for (final (i, card) in items.indexed)
                                Positioned(
                                  key: ValueKey(card.id),
                                  left: xOf(i, width, side),
                                  top: Space.s2,
                                  width: w,
                                  child: cardOf(card, w, soon),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: EdgeFade(
                            from: from,
                            fade: fade,
                            trail: widget.trail,
                            shelfHeight: () => context.size?.height ?? 0,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// A moving shelf's ends fading into the page: from [from] to [fade] of its width at each end
// (shelfFade), the page's black laid over the cards, and the trail that lies under them added
// back in steps, so the cards fade into the page as it is there without a layer of their own.
// [shelfHeight] is the whole shelf's (heading and cards), which its trail is laid by
// (shelves.dart); the band it's painted over is the shelf's foot.
class EdgeFade extends CustomPainter {
  EdgeFade({required this.from, required this.fade, required this.trail, required this.shelfHeight})
    : super(repaint: Listenable.merge([trail, trail.shift]));

  final double from, fade;
  final Trail trail;
  final double Function() shelfHeight;

  static const _steps = 12;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final a = from * w, b = fade * w;
    if (b <= 0 || b <= a) return;
    final image = trail.shown;
    final h = shelfHeight();
    // The trail's band in this band's space (the shelf's foot).
    final band = Rect.fromLTWH(
      -trail.pad + trail.shift.value,
      -h * 0.8 - (h - size.height),
      w + 2 * trail.pad,
      h * 2.6,
    );
    for (final left in [true, false]) {
      final edge = left
          ? Rect.fromLTRB(0, 0, b, size.height)
          : Rect.fromLTRB(w - b, 0, w, size.height);
      canvas.drawRect(
        edge,
        Paint()
          ..shader = LinearGradient(
            begin: left ? Alignment.centerLeft : Alignment.centerRight,
            end: left ? Alignment.centerRight : Alignment.centerLeft,
            colors: const [Tone.screen, Tone.screen, Color(0x00000000)],
            stops: [0, a / b, 1],
          ).createShader(edge),
      );
      if (image == null || h <= 0 || band.width <= 0) continue;
      final ink = Paint()
        ..blendMode = BlendMode.plus
        ..filterQuality = FilterQuality.low;
      final sx = image.width / band.width, sy = image.height / band.height;
      for (var k = 0; k < _steps; k++) {
        final x0 = b * k / _steps, x1 = b * (k + 1) / _steps;
        final mid = (x0 + x1) / 2;
        final strength = mid <= a ? 1.0 : 1 - (mid - a) / (b - a);
        if (strength <= 0) continue;
        final dst = left
            ? Rect.fromLTRB(x0, 0, x1, size.height)
            : Rect.fromLTRB(w - x1, 0, w - x0, size.height);
        final src = Rect.fromLTRB(
          (dst.left - band.left) * sx,
          (dst.top - band.top) * sy,
          (dst.right - band.left) * sx,
          (dst.bottom - band.top) * sy,
        );
        ink.color = Color.fromRGBO(255, 255, 255, strength);
        canvas.drawImageRect(image, src, dst, ink);
      }
    }
  }

  @override
  bool shouldRepaint(EdgeFade old) =>
      old.from != from || old.fade != fade || !identical(old.trail, trail);
}

// A still row's trail (Continue watching): its cards' posters smeared and blurred as a moving
// shelf's are, drawn once, and again only when its cards, their posters or their places change.
// [builder] lays the row out, with [keyOf] on each card's box (its poster at the top, 2:3) in
// [movies]' order. A row a finger scrolls sideways slides its trail along with the cards.
class StillTrail extends StatefulWidget {
  const StillTrail({
    super.key,
    required this.trail,
    required this.movies,
    required this.pixels,
    required this.builder,
  });

  // Where it's drawn, or null with nowhere to show it.
  final Trail? trail;
  final List<data.Title> movies;
  // The cards' posters' width in pixels, the cards' own (PosterCard), so each is decoded once.
  final int pixels;
  final Widget Function(BuildContext context, GlobalKey Function(int i) keyOf) builder;

  @override
  State<StillTrail> createState() => _StillTrailState();
}

class _StillTrailState extends State<StillTrail> {
  late final posters = TrailPosters(() {
    stale = true;
    check();
  });
  final keys = <GlobalKey>[];
  // The cards changed or a poster came since the trail was drawn.
  bool stale = true;
  bool checking = false;
  // As it was drawn: the row's size, each card's place in it (the row scrolled back to its start)
  // and how far it was scrolled then.
  Size? drawnSize;
  List<(String, Rect)> drawnCards = const [];
  double drawnScroll = 0;

  GlobalKey keyOf(int i) {
    while (keys.length <= i) {
      keys.add(GlobalKey());
    }
    return keys[i];
  }

  void watch() {
    final showing = {for (final m in widget.movies) m.slug};
    for (final slug in [...posters.watched]) {
      if (!showing.contains(slug)) posters.forget(slug);
    }
    for (final m in widget.movies) {
      posters.watch(m, widget.pixels);
    }
  }

  @override
  void initState() {
    super.initState();
    watch();
  }

  @override
  void didUpdateWidget(StillTrail old) {
    super.didUpdateWidget(old);
    if (!identical(old.trail, widget.trail)) stale = true;
    watch();
  }

  @override
  void dispose() {
    posters.dispose();
    super.dispose();
  }

  // After the next frame, once the row is laid out: drawn again if anything it shows changed.
  void check() {
    if (checking || !mounted) return;
    checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      checking = false;
      if (mounted) paint();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // The row's own sideways scrolling, if it has one (a narrow window), not the page's.
  ScrollPosition? get row {
    final first = keys.isEmpty ? null : keys.first.currentContext;
    final scrollable = first?.findAncestorStateOfType<ScrollableState>();
    return scrollable?.axisDirection == AxisDirection.right ? scrollable!.position : null;
  }

  // Never once the row has gone (Home left as a poster arrived): it reads nothing of a context
  // that's no longer there, and draws into no trail that's been put away.
  void paint() {
    if (!mounted) return;
    final trail = widget.trail;
    final me = context.findRenderObject();
    if (trail == null || trail.gone || me is! RenderBox || !me.attached || !me.hasSize) return;
    final scroll = row;
    final scrolled = scroll != null && scroll.hasPixels ? scroll.pixels : 0.0;
    final cards = <(String, Rect)>[];
    for (final (i, m) in widget.movies.indexed) {
      if (i >= keys.length) break;
      final box = keys[i].currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final at = box.localToGlobal(Offset.zero, ancestor: me);
      cards.add((m.slug, (at & box.size).shift(Offset(scrolled, 0))));
    }
    if (!stale && me.size == drawnSize && listEquals(cards, drawnCards)) return;
    stale = false;
    drawnSize = me.size;
    drawnCards = cards;
    drawnScroll = scrolled;
    final width = me.size.width, height = me.size.height;
    final step = cards.isEmpty ? 0.0 : cards.first.$2.width + _gap;
    // Wide enough to slide as far as the row scrolls, and for the smear past its last card.
    final pad =
        step +
        _trailCopies * _trailStep +
        (scroll != null && scroll.hasContentDimensions ? scroll.maxScrollExtent : 0.0);
    final list = <(ui.Image, Rect)>[];
    for (final (slug, rect) in cards) {
      final image = posters.images[slug];
      if (image == null) continue;
      final w = rect.width;
      list.add((
        image,
        Rect.fromLTWH(
          rect.left - scrolled + pad,
          rect.top + height * 0.8,
          w * _trailSmear,
          w * 1.5,
        ),
      ));
    }
    trail.draw(Size(width + 2 * pad, height * 2.6), list, pad: pad);
  }

  // The row scrolled by a finger, a wheel or the keyboard: the trail goes with its cards.
  bool onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.horizontal || n.depth != 0) return false;
    widget.trail?.slide(-(n.metrics.pixels - drawnScroll));
    return false;
  }

  @override
  Widget build(BuildContext context) {
    check();
    return NotificationListener<ScrollNotification>(
      onNotification: onScroll,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) {
          if (n.metrics.axis == Axis.horizontal && n.depth == 0) check();
          return false;
        },
        child: widget.builder(context, keyOf),
      ),
    );
  }
}
