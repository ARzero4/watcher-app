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

import 'package:flutter/foundation.dart' show ValueListenable, listEquals, setEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, PipelineOwner, RenderProxyBox, SliverMultiBoxAdaptorParentData;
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
const _trailSmear = 1.08;
// Behind each poster, copies of it fading away, as the trail left by a shelf moving at its own
// speed for a few seconds: each [_trailStep] further back and [_trailFade] as strong.
const _trailCopies = 4;
const _trailStep = 10.0;
const _trailFade = 0.74;
const _trailInk = 0.82;
const _trailBlur = 22.0;
// A stationary poster needs a symmetric halo extending just beyond its edges.
const _stillGlowSpread = 10.0;
const _stillGlowBlur = 20.0;
const _stillGlowOpacity = 0.72;
// How far the blur carries a poster's colour (two and a half times its spread), past which
// nothing of it shows. A trail's band reaches this far past what may come into view, so the
// band's own end, blurred out into nothing, never slides into sight.
const _trailReach = _trailBlur * 2.5;
// How far a moving shelf's trail may slide, in cards' steps, before it's drawn again.
const _trailRoom = 1.5;
const _trailSaturate = 1.35;
const _trailOpacity = 0.7;
const _dwell = Duration(milliseconds: 450);
const _handRest = Duration(seconds: 2);
const _flingFade = 0.325; // seconds
// After standing still, it takes this long to come back up to its own speed, rather than
// jumping straight to it.
const _easeIn = 0.4; // seconds
// A trail is drawn again at most this often: cards coming and posters arriving close together
// make one drawing, the old one sliding along meanwhile.
const _redrawEvery = Duration(milliseconds: 300);
// How many titles past the shelf's far end have their posters fetched and decoded before they
// come, so a card arrives with its picture rather than drawing the trail again once it lands.
const _fetchAhead = 2;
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

// Where a shelf's trail lies, as shares of the shelf's height: from [trailAbove] above its top,
// [trailTall] high. On a phone, a TV or a box short of memory the bands are shorter, so fewer of
// them lie over each other: every band is drawn at every frame while the shelves move.
double get trailAbove => lowPower ? 0.3 : 0.8;
double get trailTall => lowPower ? 1.6 : 2.6;

// How tall a shelf stands, for its trail to sit behind it: heading, card, and their spacing.
// [text] is the text scale (large text in the phone's settings), which the captions grow with.
double conveyorHeight(double width, [double text = 1]) =>
    width * 1.5 + 12 + (39 + 4 + 21) * text + 16;
double shelfHeadHeight(double width, [double text = 1]) =>
    headingSize(width) * 1.2 * text + shelfHeadGap(width);
double textScaleOf(BuildContext context) => MediaQuery.textScalerOf(context).scale(1);

// The shelves moving on screen now (a shelf stopped, scrolled away, under another page or gone
// isn't). The app runs at the screen's own rate throughout: a phone isn't held to 60 Hz for them.
class _Pacing {
  static final _moving = <Object>{};

  static void set(Object shelf, bool on) => on ? _moving.add(shelf) : _moving.remove(shelf);
}

// How many shelves count as moving on screen now (tests).
@visibleForTesting
int get shelvesPacing => _Pacing._moving.length;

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
  // How far it may slide either way before the band's blurred-out end would show (tests).
  double room = 0;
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
  //
  // One offscreen pass: the copies are drawn straight into the blurred, saturated layer, at
  // [_trailOpacity] as it's laid down, and the fade at the top and bottom over that, all made
  // into the one picture together.
  void draw(
    Size size,
    List<(ui.Image, Rect)> posters, {
    int direction = 1,
    double pad = 0,
    double room = 0,
    bool still = false,
  }) {
    if (gone) return;
    final w = max(1, (size.width / _trailScale).round());
    final h = max(1, (size.height / _trailScale).round());
    final bounds = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    // Only what's on the band is blurred, as when the copies were a picture of their own first.
    canvas.clipRect(bounds);
    canvas.saveLayer(
      bounds,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, still ? _stillGlowOpacity : _trailOpacity)
        ..imageFilter = ui.ImageFilter.compose(
          outer: ui.ImageFilter.blur(
            sigmaX: (still ? _stillGlowBlur : _trailBlur) / _trailScale,
            sigmaY: (still ? _stillGlowBlur : _trailBlur) / _trailScale,
          ),
          inner: saturate(_trailSaturate),
        ),
    );
    final ink = Paint()..filterQuality = FilterQuality.low;
    for (var k = (still ? 1 : _trailCopies) - 1; k >= 0; k--) {
      ink.color = Color.fromRGBO(255, 255, 255, _trailInk * pow(_trailFade, k));
      for (final (poster, rect) in posters) {
        final back = still
            ? rect.inflate(_stillGlowSpread)
            : rect.shift(Offset(direction * k * _trailStep, 0));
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
    final before = shown;
    shown = picture.toImageSync(w, h);
    picture.dispose();
    before?.dispose();
    this.pad = pad;
    this.room = room;
    shift.value = 0;
    draws++;
    inked = posters.length;
    notifyListeners();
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
// already decoded arrives at once, before [watch] returns. A title about to come on ([early]) is
// fetched and decoded the same way, ahead of its card, without drawing the trail again for it.
class TrailPosters {
  TrailPosters(this.changed);

  final VoidCallback changed;
  final images = <String, ui.Image>{};
  final _streams = <String, (ImageStream, ImageStreamListener, String)>{};
  // Fetched ahead of their cards: their arrival changes nothing on the trail yet.
  final _early = <String>{};
  bool _done = false;

  // The same picture as the card's own (PosterCard), so it's decoded once for both.
  static ImageProvider providerOf(String poster, int pixels) =>
      ResizeImage.resizeIfNeeded(pixels, null, NetPicture(data.posterUrl(poster, pixels)));

  Iterable<String> get watched => _streams.keys;

  // Watched ahead of its card, not yet shown (tests).
  bool isEarly(String slug) => _early.contains(slug);

  void watch(data.Title m, int pixels, {bool early = false}) {
    if (!early) _early.remove(m.slug);
    if (_done || m.poster == null || _streams.containsKey(m.slug)) return;
    if (early) _early.add(m.slug);
    final url = data.posterUrl(m.poster!, pixels);
    // Fetched even once no card shows it, while this wants it (NetPicture puts aside downloads
    // nothing shows).
    NetPicture.hold(url);
    final stream = providerOf(m.poster!, pixels).resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      if (_done) return info.image.dispose();
      images[m.slug]?.dispose();
      images[m.slug] = info.image;
      if (!_early.contains(m.slug)) changed();
    }, onError: (_, _) {});
    _streams[m.slug] = (stream, listener, url);
    stream.addListener(listener);
  }

  void forget(String slug) {
    _early.remove(slug);
    final s = _streams.remove(slug);
    if (s != null) {
      s.$1.removeListener(s.$2);
      NetPicture.release(s.$3);
    }
    images.remove(slug)?.dispose();
  }

  // Of the titles fetched ahead, those no longer about to come are let go.
  void keepEarly(Set<String> slugs) {
    for (final slug in [..._early]) {
      if (!slugs.contains(slug)) forget(slug);
    }
  }

  void dispose() {
    _done = true;
    for (final (stream, listener, url) in _streams.values) {
      stream.removeListener(listener);
      NetPicture.release(url);
    }
    _streams.clear();
    _early.clear();
    for (final image in images.values) {
      image.dispose();
    }
    images.clear();
  }
}

// What a shelf's state holds for its trail: the titles it fetched ahead of their cards, and those
// whose posters it keeps (tests).
@visibleForTesting
({Set<String> ahead, Set<String> held}) postersOf(State<Conveyor> shelf) =>
    (ahead: (shelf as _ConveyorState).fetchedAhead, held: shelf.posters.watched.toSet());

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
  // The shelves' set its titles are in: a new page's, once it claims them (claimKept).
  Set<String> seen;
  final double offset;
  final List<data.Title> mine;
  final List<_Card> items, past, ahead;

  // The shelf won't come back as it was: its titles are free for the shelves to take again,
  // itself too, rather than being skipped as already shown.
  void letGo() => seen.removeAll([for (final m in mine) m.slug]);
}

int _listOf(List<data.Title> rows) => Object.hashAll([for (final m in rows) m.slug]);

final _kept = <String, _Kept>{};

// A page's shelves, as it's made again (Back to Home): the titles of each that will come back as
// it was left are put in the page's new [seen] at once, before any shelf takes a title. Claimed
// only as each kept shelf came back, a shelf built before one further down took titles that one
// still showed, and the same title was on two shelves.
void claimKept(Iterable<data.Shelf> shelves, Set<String> seen) {
  for (final shelf in shelves) {
    final kept = _kept[shelf.id ?? shelf.href ?? shelf.title];
    if (kept == null || identical(kept.seen, seen)) continue;
    if (kept.day != _today || kept.rows != _listOf(shelf.rows)) continue;
    kept.seen = seen;
    seen.addAll([for (final m in kept.mine) m.slug]);
  }
}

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
  // A finger rests on the shelf, perhaps about to tap a poster. Only while it might be a tap or
  // a sideways drag: one that moves off upright, or scrolls the page, lets the shelf go on at
  // once, so scrolling down a phone's Home past the shelves never stops them.
  bool touched = false;
  // The finger that's on it, and where it went down.
  int? finger;
  Offset? fingerFrom;
  // That finger went off upright: a sideways drag it turns into after all (where nothing else
  // takes it, a page too short to scroll) doesn't move or hold the shelf.
  bool upright = false;
  // Its speed, from 0 back up to 1 (its own), after standing still (_easeIn).
  double easing = 1;
  // When its trail was last drawn, by the frames' clock.
  Duration? drewAt;
  // The titles fetched ahead of their cards, the last time they were looked for.
  Set<String> fetchedAhead = const {};
  // It moves, on screen, and is counted among the shelves that do (_Pacing).
  bool pacing = false;
  ValueListenable<TickerModeData>? tickerMode;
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
  // How far back a focused card's slide may take the shelf: past where it began, so the first
  // card comes out of the fade at the shelf's start (reveal).
  double? aimFloor;
  // Where the shelf was at the end of the last frame, for how far it moves in one.
  double? tickedAt;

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
    final (m, at) = repeatFrom(again, {for (final c in items) c.movie.slug});
    again = at;
    return m;
  }

  // The title going round would take next from [at], not showing any of [showing] where it can,
  // and where it would take the one after from.
  (data.Title?, int) repeatFrom(int at, Set<String> showing) {
    if (mine.isEmpty) return (null, at);
    final round = mine.length > items.length + 2 ? mine : order;
    for (var tries = 0; tries < round.length; tries++) {
      final m = round[at++ % round.length];
      if (!showing.contains(m.slug) && !(widget.hide?.call(m.slug) ?? false)) return (m, at);
    }
    // Fewer titles than fit on the screen: one shows twice, never one kept off.
    for (var tries = 0; tries < round.length; tries++) {
      final m = round[at++ % round.length];
      if (!(widget.hide?.call(m.slug) ?? false)) return (m, at);
    }
    return (null, at);
  }

  // A title can be on two cards at once, so its poster is watched once and kept while either
  // shows.
  void watchPoster(data.Title m, int pixels) => posters.watch(m, pixels);

  // The cards just gone off either end ([past], [ahead]), by their place along the shelf, whose
  // trail, blurred, still reaches what the band may show. They stay in the trail, their posters
  // kept, until they've moved out of its reach: dropped as each went, the colour at the shelf's
  // end changed all at once.
  List<(int, _Card)> lingering() {
    if (window <= 0) return const [];
    final w = cardWidth(window);
    final step = w + _gap;
    final side = lead(window);
    final room = _trailRoom * step;
    final long = w * _trailSmear + (_trailCopies - 1) * _trailStep + _trailReach;
    bool reaches(int i) {
      final s = side + i * step - offset.value;
      return s + long > -room && s - _trailReach < window + room;
    }

    final out = <(int, _Card)>[];
    for (var k = 1; k <= past.length && reaches(-k); k++) {
      out.add((-k, past[past.length - k]));
    }
    final end = items.length - 1;
    for (var k = 1; k <= ahead.length && reaches(end + k); k++) {
      out.add((end + k, ahead[ahead.length - k]));
    }
    return out;
  }

  // Lets go of the posters nothing wants any more: no card shows it, its trail is out of reach
  // (lingering) and it isn't about to come (fetchAhead). One about to come again (a shelf going
  // round) is kept as it goes, not fetched again for its next turn.
  void tidy() {
    final keep = {
      for (final c in items) c.movie.slug,
      for (final (_, c) in lingering()) c.movie.slug,
      ...fetchedAhead,
    };
    for (final slug in [...posters.watched]) {
      if (!keep.contains(slug)) posters.forget(slug);
    }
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
    fetchAhead();
  }

  // The next titles to come on at the far end, without taking them: those pushed back by
  // scrolling back, then new ones not yet on any shelf, then, once there are none, those it goes
  // round again (their posters let go since they last showed).
  List<data.Title> get comingNext {
    final out = <data.Title>[];
    for (var i = ahead.length - 1; i >= 0 && out.length < _fetchAhead; i--) {
      out.add(ahead[i].movie);
    }
    for (var i = next; i < order.length && out.length < _fetchAhead; i++) {
      final m = order[i];
      if (widget.seen.contains(m.slug) || (widget.hide?.call(m.slug) ?? false)) continue;
      out.add(m);
    }
    final showing = {for (final c in items) c.movie.slug, for (final m in out) m.slug};
    var at = again;
    for (var n = 0; out.length < _fetchAhead && n < _fetchAhead; n++) {
      final (m, then) = repeatFrom(at, showing);
      if (m == null) break;
      at = then;
      showing.add(m.slug);
      out.add(m);
    }
    return out;
  }

  // Fetches and decodes the next titles' posters before they come on, and lets go of those no
  // longer next.
  void fetchAhead() {
    if (!mounted || window <= 0) return;
    final coming = comingNext;
    final slugs = {for (final m in coming) m.slug};
    if (setEquals(slugs, fetchedAhead)) return;
    fetchedAhead = slugs;
    final showing = {for (final c in items) c.movie.slug};
    posters.keepEarly({...slugs, ...showing});
    for (final m in coming) {
      if (!showing.contains(m.slug)) posters.watch(m, _pixels, early: true);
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
        hidden ? halt() : wake();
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
    final lingered = past.length + ahead.length;
    past.removeWhere(gone);
    ahead.removeWhere(gone);
    final going = items.where(gone).toList();
    if (going.isEmpty) {
      if (past.length + ahead.length != lingered && window > 0 && mounted) {
        stale = true;
        tidy();
        wake();
      }
      return;
    }
    // Cards gone from before the first one in view: the ones after them each come a step back
    // along the shelf, so the shelf goes back as many steps, and what's in view stays where it
    // is (Not for me on a title elsewhere jumped the whole shelf a step).
    if (window > 0) {
      final w = cardWidth(window);
      final step = w + _gap;
      final side = lead(window);
      var before = 0;
      for (final (i, c) in items.indexed) {
        if (gone(c) && side + i * step - offset.value + w <= 0) before++;
      }
      offset.value -= before * step;
      drawnAt -= before * step;
    }
    items.removeWhere(gone);
    stale = true;
    if (window > 0 && mounted) {
      if (items.isEmpty) offset.value = 0;
      topUp(window);
      tidy();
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
    // Claimed already as the page was made again (claimKept), unless it's another page's.
    widget.seen.addAll([for (final m in mine) m.slug]);
    // Anything marked Not for me since stays off.
    prune();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Nothing is taken or fetched until its own width is known, as it's first laid out
    // (setWindow): sized by the whole screen first, a TV's shelves inside its margin fetched and
    // decoded every poster twice. Laid out already, it fills up as its width now allows.
    if (window > 0) topUp(window);
    final now = Scrollable.maybeOf(context)?.position;
    if (now != page) {
      page?.removeListener(onPage);
      page = now;
      page?.addListener(onPage);
    }
    // Hidden under another page (a title opened over Home): no longer moving on screen.
    final mode = TickerMode.getValuesNotifier(context);
    if (mode != tickerMode) {
      tickerMode?.removeListener(onTickerMode);
      tickerMode = mode..addListener(onTickerMode);
    }
    wake();
  }

  void onTickerMode() {
    if (!(tickerMode?.value.enabled ?? true)) pace(false);
  }

  // The page scrolled: a finger on the shelf was scrolling it, not holding the shelf.
  void onPage() {
    if (touched) {
      touched = false;
      finger = null;
    }
    wake();
  }

  // The shelf's own width, as it's laid out: inside a TV's margin, or a phone's notch held
  // sideways, rather than the whole screen's. Its cards are sized and placed by it.
  void setWindow(double width) {
    if (width == window || width <= 0) return;
    final first = window <= 0;
    final before = first ? null : _pixels;
    window = width;
    if (_pixels != before) {
      // Decoded at the cards' new size, as the cards themselves are; the first time, those of a
      // shelf brought back as it was.
      for (final slug in [...posters.watched]) {
        posters.forget(slug);
      }
      fetchedAhead = const {};
      for (final c in items) {
        watchPoster(c.movie, _pixels);
      }
      for (final (_, c) in lingering()) {
        watchPoster(c.movie, _pixels);
      }
    }
    // Its trail drawn again at the new width, also when the cards kept their size (the largest,
    // on a phone turned or a window widened): the old one, stretched, lay off its cards.
    stale = true;
    topUp(window);
    wake();
  }

  // The size [c] was last laid out at: read between frames too, when the shelf may be due to be
  // laid out again (a card came), which its element's own size won't allow.
  static Size? sizeOf(BuildContext? c) {
    final box = c?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size : null;
  }

  // Stops drawing until something wakes it.
  void halt() {
    ticker.stop();
    pace(false);
  }

  // Counted among the shelves moving on screen, or not.
  void pace(bool on) {
    if (on == pacing) return;
    pacing = on;
    _Pacing.set(this, on);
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

  int get _pixels => posterPixels(cardWidth(window), MediaQuery.devicePixelRatioOf(context));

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
      halt();
      return;
    }
    final visible = onScreen;
    if (visible == null) return;
    if (!visible) {
      // Scrolling it back into view starts it again (wake).
      halt();
      return;
    }
    // Moved first, then its trail drawn or slid to where the cards are now: slid first, it lay a
    // frame behind them (seen in a fling).
    if (!paused) advance(dt);
    trailFrame();
    // Out of sight, its trail drawn: coming back wakes it (wake).
    if (paused) halt();
  }

  // The trail, at the end of a frame: drawn when the cards changed, at most every
  // [_redrawEvery]; while a hand drags or flings it (each card passing would draw it again) only
  // once it has slid well along its band. About to slide past the band's room by the next frame,
  // at the pace it's going, it's drawn at once however lately it was: a fast fling outran it,
  // leaving the shelf's end bare.
  void trailFrame() {
    final w = cardWidth(window);
    final step = w + _gap;
    final at = SchedulerBinding.instance.currentFrameTimeStamp;
    final due = drewAt == null || at - drewAt! >= _redrawEvery || at < drewAt!;
    final calm = !held && fling == 0;
    final slid = (offset.value - drawnAt).abs();
    final moved = (offset.value - (tickedAt ?? offset.value)).abs();
    tickedAt = offset.value;
    final room = _trailRoom * step;
    final far = slid > room * 0.6, edge = slid > 0 && slid + moved > room * 0.95;
    if ((stale && due && (calm || far)) || edge) {
      drewAt = at;
      paintTrail(w, lead(window), sizeOf(context)?.height ?? 0);
    } else {
      widget.trail.slide(-widget.direction * (offset.value - drawnAt));
    }
  }

  // Moves the shelf along for one frame [dt] milliseconds long, as it's free to.
  void advance(double dt) {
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
      aim = move(by, floor: aimFloor) ? aim - by : 0;
      if (aim.abs() < 0.5) aim = 0;
      still = 0;
      easing = 0;
      pace(true);
      return;
    }
    if (fling != 0) {
      move(fling * dt / 1000);
      fling *= exp(-dt / 1000 / _flingFade);
      if (fling.abs() < 8) fling = 0;
      still = 0;
      easing = 0;
      pace(true);
      return;
    }
    final hand = handLast;
    if (hand != null && DateTime.now().difference(hand) < _handRest) {
      still = 0;
      easing = 0;
      return;
    }
    if (held || touched) return rest(dt);
    // Less motion, as the system asks: still by itself, still moved by hand. Once a hand's move
    // has settled there's nothing left to draw until the next one (and its trail is drawn).
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      if (!stale) halt();
      return;
    }
    if (hovering || focused) return rest(dt);
    // The first frame after a start has no time in it yet.
    if (dt == 0) return;
    // Back up to its own speed gently after standing still: smoothly from nothing, rather than
    // jumping to it.
    easing = min(1.0, easing + dt / 1000 / _easeIn);
    final speed = _speed * easing * easing * (3 - 2 * easing);
    if (!move(speed * dt / 1000)) return rest(dt);
    still = 0;
    pace(true);
  }

  // Held still: after a moment nothing is drawn until the shelf can move again (wake), once its
  // trail is drawn as the cards are.
  void rest(double dt) {
    easing = 0;
    still += dt / 1000;
    if (still > _settle && !stale) halt();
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
    final side = lead(window);
    final at = side + i * step - offset.value;
    // Back no further than the titles it has to go back to, and for the first of them, as far
    // as brings it out of the fade onto the margin: on Home's edge-to-edge shelves, which start a
    // card past the window's edge, the shelf's own start left it half under the fade.
    final floor = min(min(0.0, side), side - end);
    var by = 0.0;
    if (at < end + room) {
      by = max(at - end - room, -(offset.value - floor + past.length * step));
    } else if (at + w > window - end - room) {
      by = at + w - (window - end - room);
    }
    if (by.abs() < 0.5) return;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      move(by, floor: floor);
      return;
    }
    aim = by;
    aimFloor = floor;
    wake();
  }

  // Slides the shelf along, bringing titles in at whichever end needs them. False when it
  // couldn't move at all. Never back past where the shelf began, or [floor] (a focused first
  // card brought onto the margin, reveal); once past it, never further back than it is.
  bool move(double by, {double? floor}) {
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
      // The trail as drawn stays where it was on screen, though the cards' count moved on.
      drawnAt -= step;
      // Its poster stays in the trail while the trail reaches it (lingering).
      final gone = items.removeAt(0);
      past.add(gone);
      if (past.length > _pastKept) past.removeAt(0);
      items.add(fresh);
      watchPoster(fresh.movie, _pixels);
      changed = true;
    }
    while (at < side && past.isNotEmpty) {
      at += step;
      drawnAt += step;
      final back = items.removeLast();
      ahead.add(back);
      final earlier = past.removeLast();
      items.insert(0, earlier);
      watchPoster(earlier.movie, _pixels);
      changed = true;
    }
    // Never before where the shelf began: its first card's lead, which reaching out past the
    // window's edge (bleed) lies before 0. A card going out leaves the cards there, not at 0: held
    // at 0 they jumped on by the lead's width at every card.
    offset.value = max(min(floor ?? min(0.0, side), before), at);
    if (changed) {
      stale = true;
      fetchAhead();
      tidy();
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
    if (!held) return;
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

  // Draws the trail for the cards as they are now, those just gone off its ends whose trail still
  // reaches in too (lingering), over a band wider than the window on each side by the room it
  // slides along in ([_trailRoom] cards' steps) and the blur's reach past that.
  void paintTrail(double w, double side, double shelfHeight) {
    stale = false;
    drawnAt = offset.value;
    final room = _trailRoom * (w + _gap);
    final pad = room + _trailReach;
    final band = Size(window + 2 * pad, shelfHeight * trailTall);
    // Under the heading as it's laid out (two lines of it, or large text), else as it's meant to
    // be.
    final head = sizeOf(headKey.currentContext)?.height;
    final top =
        shelfHeight * trailAbove +
        (head ?? shelfHeadHeight(window, textScaleOf(context))) +
        Space.s2;
    final list = <(ui.Image, Rect)>[];
    for (final (i, card) in [...items.indexed, ...lingering()]) {
      final image = posters.images[card.movie.slug];
      if (image == null) continue;
      final x = xOf(i, window, side) - widget.direction * offset.value + pad;
      final width = w * _trailSmear;
      final left = widget.direction > 0 ? x : x + w - width;
      list.add((image, Rect.fromLTWH(left, top, width, w * 1.5)));
    }
    widget.trail.draw(band, list, direction: widget.direction, pad: pad, room: room);
  }

  // A finger down holds the shelf still, as the mouse resting on a poster does: it may be a tap
  // or the start of a sideways drag.
  void onDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch || finger != null) return;
    finger = e.pointer;
    fingerFrom = e.position;
    touched = true;
    upright = false;
  }

  // Off upright past the slop, it's scrolling the page: the shelf goes on at once, with no rest.
  void onMove(PointerMoveEvent e) {
    if (e.pointer != finger || !touched) return;
    final d = e.position - fingerFrom!;
    if (d.distance > kTouchSlop && d.dy.abs() > d.dx.abs()) {
      touched = false;
      upright = true;
      wake();
    }
  }

  // Lifted after a tap (or a sideways drag, whose end rests it too, onDragEnd): it carries on a
  // moment later. Taken by something else (cancelled), it carries on at once.
  void lift(PointerEvent e, {bool tapped = true}) {
    if (e.pointer != finger) return;
    finger = null;
    if (!touched) return;
    touched = false;
    if (tapped) handLast = DateTime.now();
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
    page?.removeListener(onPage);
    tickerMode?.removeListener(onTickerMode);
    pace(false);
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
          // It comes in already moving: no fade on top (Picture.fade).
          fade: false,
        ),
      ),
    );
    _built[card.id] = (w, soon, made);
    return made;
  }

  // The heading, measured for the trail to lie under it (paintTrail).
  final headKey = GlobalKey();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // Sized by its own box, not the screen: inside a TV's margin the last card isn't cut off.
      setWindow(box.hasBoundedWidth ? box.maxWidth : MediaQuery.sizeOf(context).width);
      return shelf(context, window);
    },
  );

  Widget shelf(BuildContext context, double width) {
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
    final g = shelfMargin(width, bleed: widget.bleed);
    final w = cardWidth(width);
    final side = lead(width);
    final fade = shelfFade(Size(width, 0), bleed: widget.bleed);
    final from = shelfFadeFrom(Size(width, 0), bleed: widget.bleed);
    // The Coming soon shelf's cards say when each comes out, under its name.
    final soon = widget.shelf.id == 'soon';
    final band = ClipRect(
      child: _Slide(
        offset: offset,
        direction: -widget.direction.toDouble(),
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
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          key: headKey,
          padding: EdgeInsets.only(left: g, right: g, bottom: shelfHeadGap(width)),
          child: ShelfHeading(title: widget.shelf.title, onTap: widget.onHead),
        ),
        Listener(
          // In the gaps between cards too: a sideways wheel there moves the shelf as well.
          behavior: HitTestBehavior.translucent,
          onPointerSignal: onWheel,
          // A finger down holds the shelf still while it may be a tap or a sideways drag, and
          // it carries on a moment after the finger lifts; scrolling the page lets it go at once.
          onPointerDown: onDown,
          onPointerMove: onMove,
          onPointerUp: lift,
          onPointerCancel: (e) => lift(e, tapped: false),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) {
              if (upright && finger != null) return;
              held = true;
              fling = 0;
            },
            onHorizontalDragUpdate: (e) {
              if (held) shift(e.delta.dx);
            },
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
                      // The cards fade out at the shelf's ends, the glow under them left as it is.
                      child: fade > from
                          ? ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (r) => LinearGradient(
                                colors: const [
                                  Color(0x00000000),
                                  Color(0x00000000),
                                  Color(0xFF000000),
                                  Color(0xFF000000),
                                  Color(0x00000000),
                                  Color(0x00000000),
                                ],
                                stops: [0, from, fade, 1 - fade, 1 - from, 1],
                              ).createShader(r),
                              child: band,
                            )
                          : band,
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

// The shelf's cards slid along by [offset] (times [direction]) as it changes: only drawn again,
// never built or laid out again, so a moving shelf costs a repaint at each frame and nothing more
// (no new semantics either, which with any accessibility service on was rebuilt every frame).
// Taps land where the cards are drawn.
class _Slide extends SingleChildRenderObjectWidget {
  const _Slide({required this.offset, required this.direction, super.child});

  final ValueListenable<double> offset;
  final double direction;

  @override
  _RenderSlide createRenderObject(BuildContext context) => _RenderSlide(offset, direction);

  @override
  void updateRenderObject(BuildContext context, _RenderSlide renderObject) => renderObject
    ..offset = offset
    ..direction = direction;
}

class _RenderSlide extends RenderProxyBox {
  _RenderSlide(this._offset, this._direction);

  ValueListenable<double> _offset;
  set offset(ValueListenable<double> value) {
    if (identical(value, _offset)) return;
    if (attached) {
      _offset.removeListener(_moved);
      value.addListener(_moved);
    }
    _offset = value;
    markNeedsPaint();
  }

  double _direction;
  set direction(double value) {
    if (value == _direction) return;
    _direction = value;
    markNeedsPaint();
  }

  Offset get _by => Offset(_direction * _offset.value, 0);

  // Moved: drawn again, and with a screen reader on, the cards' places told it again a few times
  // a second (every frame would rebuild the accessibility tree at 120 Hz; never left it reading
  // out the poster that used to be under a finger).
  DateTime _toldAt = DateTime(2000);
  void _moved() {
    markNeedsPaint();
    if (owner?.semanticsOwner == null) return;
    final now = DateTime.now();
    if (now.difference(_toldAt) < const Duration(milliseconds: 250)) return;
    _toldAt = now;
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _offset.addListener(_moved);
  }

  @override
  void detach() {
    _offset.removeListener(_moved);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child != null) context.paintChild(child, offset + _by);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(
      offset: _by,
      position: position,
      hitTest: (result, at) => child.hitTest(result, position: at),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final by = _by;
    transform.translateByDouble(by.dx, by.dy, 0, 1);
  }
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
        _trailReach +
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
          rect.top + height * trailAbove,
          w,
          w * 1.5,
        ),
      ));
    }
    trail.draw(Size(width + 2 * pad, height * trailTall), list, pad: pad, still: true);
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
