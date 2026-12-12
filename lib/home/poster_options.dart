// A poster's own options, floating over it: a long press on a phone, a held OK on a remote or a
// right click on a computer. Never more than five, by what the card is:
//   out, with a source: Play or Resume, My list, Show on my Home (the film at the top of Home),
//   Details, and Not for me on Home's shelves;
//   a series not started: Details, My list, Show on my Home, and Not for me on Home's shelves;
//   not out yet: the day it comes out (to its page), Notify me (a series, where Watcher
//   notifies: an Android phone or tablet), My list;
//   no source: My list, Details;
//   in Continue watching: Resume or Play next, Details, Remove, and Mark as watched (a film);
//   a folder: Open, My list.
// Download, the trailer and the rest are on the title page. Nothing changes until one is
// picked, so a press held by mistake does nothing. The poster they're for stays lit above the
// dimming, a little larger and ringed, so it's clear which title they're for.
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show Release, comesOut, followedTitles, releaseOf;
import '../data/series_alerts.dart';
import '../data/store.dart';
import '../data/ui_memory.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/streams.dart' show watchHref;
import '../shell/header.dart' show phoneBarHeight, phoneNavHeight;
import '../shell/note.dart';
import '../shell/router.dart';
import '../shell/window_bar.dart' show buttonsHeight, buttonsWidth, fullscreen;
import '../title/title_page.dart' show upNext;

class PosterOption {
  const PosterOption(
    this.label,
    this.icon,
    this.onPick, {
    this.on = false,
    this.toggle,
    this.removes = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPick;
  // Lit, as My list is when the title is in it.
  final bool on;
  // A switch: what it is, read out with its state ("My list", on) rather than the words drawn
  // ("Remove from my list"). Null for a plain action.
  final String? toggle;
  // Picking it takes the card away (Continue watching, Not for me on Home): the keyboard's
  // focus goes to the card beside it first.
  final bool removes;
}

// Where a title plays from: the episode or place it was left at, else its start. Null for a
// series not started, which is chosen on its page.
String? playHrefOf(data.Title m, [Store? given]) {
  final store = given ?? app.store;
  if (!m.series) return '/watch/${m.slug}';
  final left = store.continueWatching.where((e) => e['slug'] == m.slug).firstOrNull;
  final ep = left?['ep'] as String?;
  return ep == null ? null : watchHref(m.slug, ep);
}

// Whether a card's title is out yet (coming.dart's releaseOf), from its full record and episodes.
// Only asked of a title from this year or later, or with no year: anything older is out. Null
// when it can't be read (no catalogue, as in some tests): then it counts as out.
Release? releaseFor(data.Title m) {
  if (m.year != null && m.year! < DateTime.now().year) return null;
  try {
    final full = m.record != null ? m : app.catalogue.title(m.slug);
    if (full == null) return null;
    return releaseOf(full, full.series ? app.catalogue.seasons(m.slug) : const []);
  } on Object {
    return null;
  }
}

// What a card on the Coming soon shelf says under its name: the day it comes out ("Comes out
// 14 Dec"), or the year with no day known; null once it's out (or can't be read), for the usual
// credit. Each title read once a day, not at every redraw of its card.
String? releaseCaption(data.Title m) {
  final day = DateTime.now().difference(DateTime(2000)).inDays;
  if (_captionsDay != day || _captions.length > 400) {
    _captions.clear();
    _captionsDay = day;
  }
  return _captions.putIfAbsent(m.slug, () {
    final r = releaseFor(m);
    if (r == null || r.out) return null;
    if (r.day == null && m.year != null) return 'Comes out in ${m.year}';
    return comesOut(r);
  });
}

final _captions = <String, String?>{};
int? _captionsDay;

// The options for one card. [inContinue]: the card is in Continue watching. [onHome]: it's on
// one of Home's shelves, where Not for me takes it off.
List<PosterOption> posterOptions(
  BuildContext context,
  data.Title m,
  AppRouter router, {
  bool inContinue = false,
  bool onHome = false,
  Store? given,
  UiMemory? memory,
}) {
  final store = given ?? app.store;
  // What the top of Home shows: the app's, or a test's (none: One film).
  final ui = memory ?? (given == null ? app.memory : null);
  final messenger = ScaffoldMessenger.maybeOf(context);
  // Each change says what it did, with Undo.
  void said(String text, VoidCallback undo) =>
      showNoteWith(messenger, text, action: 'Undo', onAction: undo);
  final listed = store.list.contains(m.slug);
  final myList = PosterOption(
    listed ? 'Remove from my list' : 'Add to my list',
    listed ? Icons.bookmark : Icons.bookmark_add_outlined,
    () {
      final at = store.list.indexOf(m.slug);
      store.toggleList(m.slug);
      listed
          ? said('Removed from my list.', () => store.putInList(m.slug, at))
          : said('Added to my list.', () {
              if (store.list.contains(m.slug)) store.toggleList(m.slug);
            });
    },
    on: listed,
    toggle: 'My list',
    // Gone from My list's own page as it's taken out.
    removes: listed,
  );
  final details = PosterOption('Details', Icons.info_outline, () => router.go('/title/${m.slug}'));
  if (m.folder) {
    return [
      PosterOption('Open', Icons.folder_open_outlined, () => router.go(data.hrefOf(m))),
      myList,
    ];
  }
  final release = releaseFor(m);
  final out = release?.out ?? true;
  // Where it was left: a place to resume, or the next episode waiting at its start.
  final left = store.continueWatching.where((e) => e['slug'] == m.slug).firstOrNull;
  final next = left != null && upNext(left);
  final play = out && !m.noSource ? playHrefOf(m, store) : null;
  PosterOption playing(String href) => PosterOption(
    next ? 'Play next' : (left != null || store.started(m.slug) ? 'Resume' : 'Play'),
    Icons.play_arrow,
    () => router.go(href),
  );
  if (inContinue) {
    return [
      if (play != null) playing(play),
      details,
      PosterOption('Remove from Continue watching', Icons.close, () {
        final before = store.placesOf(m.slug);
        store.forgetResume(m.slug);
        said('Removed from Continue watching.', () => store.putBack(before));
      }, removes: true),
      // A series is marked episode by episode, on its page.
      if (!m.series)
        PosterOption('Mark as watched', Icons.check_circle_outline, () {
          final before = store.watchedBefore([m.slug]);
          store.setWatched(m.slug, true);
          said('Marked as watched.', () => store.putBack(before));
        }, removes: true),
    ];
  }
  if (release != null && !release.out) {
    return [
      // The day, to the title's page: nothing to play yet.
      PosterOption(comesOut(release), Icons.event_outlined, () => router.go('/title/${m.slug}')),
      if (m.series && notifies)
        () {
          final on = followedTitles(store).contains(m.slug);
          return PosterOption(
            on ? 'Stop notifying me' : 'Notify me',
            on ? Icons.notifications_active : Icons.notifications_none,
            () {
              if (!on && store.rating(m.slug) < 0) store.setRating(m.slug, 0);
              SeriesAlerts.shared.follow(m.slug, !on);
            },
            on: on,
            toggle: 'Notify me',
          );
        }(),
      myList,
    ];
  }
  if (m.noSource) return [myList, details];
  final rating = store.rating(m.slug);
  final notForMe = PosterOption(
    'Not for me',
    rating < 0 ? Icons.thumb_down : Icons.thumb_down_outlined,
    () {
      store.setRating(m.slug, rating < 0 ? 0 : -1);
      if (rating >= 0) {
        said('You won’t see it on Home.', () => store.setRating(m.slug, rating));
      }
    },
    on: rating < 0,
    toggle: 'Not for me',
    removes: rating >= 0,
  );
  // The film at the top of Home (One film): lit once it is. Not a switch: it can't be turned
  // off, only another title put there, so it says what it is or does.
  final home = onMyHome(store, ui, m.slug);
  final onMyHomeOption = PosterOption(
    home ? 'On your Home' : 'Show on my Home',
    home ? Icons.star : Icons.star_outline,
    () => showOnMyHome(store, ui, m.slug, messenger),
    on: home,
  );
  // A series not started is chosen on its page.
  if (play == null) return [details, myList, onMyHomeOption, if (onHome) notForMe];
  return [playing(play), myList, onMyHomeOption, details, if (onHome) notForMe];
}

// Whether [slug] is what the top of Home shows now: the one film, with One film chosen.
bool onMyHome(Store store, UiMemory? memory, String slug) =>
    heroChoiceIn(memory) == HeroChoice.film && (store.homeFilm ?? defaultHomeFilm) == slug;

// "Show on my Home", on a poster or a title's page: the title becomes the one film and One film
// the choice (and it's no longer Not for me), with Undo putting back what there was. My list isn't
// touched. Already there, it only says so.
void showOnMyHome(Store store, UiMemory? memory, String slug, ScaffoldMessengerState? messenger) {
  if (onMyHome(store, memory, slug)) {
    showNoteWith(messenger, 'It’s already at the top of Home.');
    return;
  }
  final film = store.homeFilm;
  final choice = memory?.get<String>('hero');
  // Home never shows one marked Not for me: choosing it takes that off.
  final rating = store.rating(slug);
  if (rating < 0) store.setRating(slug, 0);
  store.setHomeFilm(slug);
  memory?.set('hero', HeroChoice.film.name);
  showNoteWith(
    messenger,
    'It’s now at the top of Home.',
    action: 'Undo',
    onAction: () {
      if (rating < 0) store.setRating(slug, rating);
      store.setHomeFilm(film);
      memory?.set('hero', choice);
    },
  );
}

// True while a poster's options are open: the moving shelf on Home stands still under them.
final posterOptionsOpen = ValueNotifier<bool>(false);

Future<void> showPosterOptions(
  BuildContext context,
  data.Title m, {
  bool inContinue = false,
  bool onHome = false,
  // The poster as the card draws it, shown again over the dimming where the card's is (the
  // card's top, 2 by 3, its width). None for a card that isn't a poster (a list row).
  Widget? poster,
  // In place of the card's own (tests).
  @visibleForTesting List<PosterOption>? given,
}) async {
  final router = RouterScope.of(context);
  final box = context.findRenderObject();
  if (router == null || box is! RenderBox || !box.hasSize) return;
  if (isTouch) HapticFeedback.mediumImpact();
  // The options outlive the card: a moving shelf can carry it away while they're open, so they
  // work from the app's own navigator, not the card.
  final navigator = Navigator.of(context, rootNavigator: true);
  // Measured where the dialog is laid out: the app's own space, which a smaller or larger display
  // size scales on screen (a phone's default draws everything smaller), not the screen's.
  final space = navigator.overlay?.context.findRenderObject();
  final card = MatrixUtils.transformRect(
    box.getTransformTo(space is RenderBox ? space : null),
    Offset.zero & box.size,
  );
  // The poster itself, without the name under it: 2 by 3, from the card's top, where it is on
  // screen now (a shelf's slide and the page's scroll counted). Asked again as the options open,
  // so the poster lit over the dimming stays on the card's own if the page moves under it.
  Rect? posterNow() {
    if (!box.attached || !box.hasSize) return null;
    final now = navigator.overlay?.context.findRenderObject();
    final w = box.size.width;
    return MatrixUtils.transformRect(
      box.getTransformTo(now is RenderBox ? now : null),
      Rect.fromLTWH(0, 0, w, min(box.size.height, w * 1.5)),
    );
  }

  final posterRect = posterNow()!;
  // Every scrollable the card is in (the page, a row that scrolls sideways).
  final scrolls = <ScrollPosition>[];
  for (var s = Scrollable.maybeOf(context); s != null; s = Scrollable.maybeOf(s.context)) {
    scrolls.add(s.position);
  }
  // On a TV the options keep to the card's own shelf, from a little above its poster to a little
  // under its names, so they never cover a shelf's heading.
  final band = onTv ? Rect.fromLTRB(0, card.top - Space.s6, 0, card.bottom + Space.s6) : null;
  // Opened by holding OK or Enter: the arrows start on the first option. A right click or a long
  // press doesn't light one.
  final byKey = okHeld;
  // The card the keyboard was on, to find its neighbour if an option takes it away.
  final focused = FocusManager.instance.primaryFocus;
  final cardFocus = focused != null && focused.context != null && byKey ? focused : null;
  final where = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
  final options =
      given ?? posterOptions(navigator.context, m, router, inContinue: inContinue, onHome: onHome);
  posterOptionsOpen.value = true;
  try {
    await showGeneralDialog<void>(
      context: navigator.context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: const Color(0x73000000),
      transitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (dialog, animation, _) => _Floating(
        poster: posterRect,
        track: posterNow,
        scrolls: scrolls,
        lifted: poster,
        band: band,
        options: options,
        title: m.title,
        animation: animation,
        byKey: byKey,
        onPick: (o) {
          Navigator.of(dialog).pop();
          if (o.removes && cardFocus != null) _focusNear(cardFocus, where);
          o.onPick();
        },
      ),
    );
  } finally {
    posterOptionsOpen.value = false;
  }
}

// The card the keyboard was on is going: once it has, the focus goes to whatever is nearest
// where it was, its own row first, rather than to the top of the page.
void _focusNear(FocusNode card, Rect was) {
  final scope = card.enclosingScope;
  var frames = 0;
  void look(Duration _) {
    if (card.context?.mounted ?? false) {
      if (++frames < 6) WidgetsBinding.instance.addPostFrameCallback(look);
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    if (scope == null || scope.context == null) return;
    FocusNode? best;
    var score = double.infinity;
    for (final n in scope.traversalDescendants) {
      if (n is FocusScopeNode || !n.canRequestFocus || n.context == null) continue;
      final r = n.rect;
      final s = (r.center.dy - was.center.dy).abs() * 3 + (r.center.dx - was.center.dx).abs();
      if (s < score) {
        score = s;
        best = n;
      }
    }
    best?.requestFocus();
  }

  WidgetsBinding.instance.addPostFrameCallback(look);
}

// Where the buttons go: a curve bulging out from the poster's right edge, or its left where the
// right has no room, its middle at the middle of the poster, each name beside its button on the
// outside. On a screen with room on neither side (a phone) the curve sits over the poster itself.
// Each button sits a whole row below the one above it, so no two buttons or names ever share a
// line; where the screen is too short for the curve they stand in a straight column, smaller if
// they must.
class ArcLayout {
  ArcLayout._({
    required this.origin,
    required this.centres,
    required this.labels,
    required this.right,
    required this.button,
  });

  // Where the buttons fly out from.
  final Offset origin;
  // Each button's middle, top to bottom.
  final List<Offset> centres;
  // Each name's box, beside its button.
  final List<Rect> labels;
  final bool right;
  // The buttons' size: [full], less on a very short screen.
  final double button;

  static const full = 56.0;
  // Between a button and its name.
  static const between = 8.0;
  static const margin = 12.0;
  // Half the curve, either side of level: about 50°.
  static const half = 50 * pi / 180;

  Offset at(int i, [double out = 1]) => origin + (centres[i] - origin) * out;

  Rect buttonAt(int i) => Rect.fromCenter(center: centres[i], width: button, height: button);

  // The button and its name together: the part that answers a tap.
  Rect rowAt(int i) => buttonAt(i).expandToInclude(labels[i]);

  // [names]: each name's measured size, padding included.
  // [band]: from its top to its bottom, where the options must stay (a TV's shelf), unless it's
  // too short for them even as a column of the smallest buttons.
  factory ArcLayout.around(
    Rect poster,
    Size screen,
    EdgeInsets padding,
    List<Size> names, {
    Rect? band,
  }) {
    final count = names.length;
    final tallest = names.fold(0.0, (a, s) => max(a, s.height));
    var top = padding.top + margin, bottom = screen.height - padding.bottom - margin;
    if (band != null) {
      final t = max(top, band.top), b = min(bottom, band.bottom);
      if (b - t >= count * 38) {
        top = t;
        bottom = b;
      }
    }
    final room = max(0.0, bottom - top);
    // A row's height, with a clear gap to the next.
    var button = full;
    var row = max(button, tallest) + 8;
    // The angles, evenly over the curve, and the radius that keeps rows a whole row apart where
    // they're closest (the ends).
    final span = count <= 1 ? 0.0 : min(2 * half, (count - 1) * 36 * pi / 180);
    final angles = [
      for (var i = 0; i < count; i++) count == 1 ? 0.0 : -span / 2 + span * i / (count - 1),
    ];
    var closest = double.infinity;
    for (var i = 1; i < count; i++) {
      closest = min(closest, sin(angles[i]) - sin(angles[i - 1]));
    }
    var radius = max(poster.height * 0.42, count < 2 ? 0.0 : row / closest);
    var straight = false;
    if (count > 1 && 2 * radius * sin(span / 2) + button > room) {
      // Too short for the curve: a column, the rows as close as they may be, the buttons
      // smaller if even that doesn't fit.
      straight = true;
      row = min(row, (room - button) / (count - 1));
      if (row < button + 2) {
        button = max(36.0, room / count - 2);
        row = max(button + 2, (room - button) / (count - 1));
      }
      radius = poster.width * 0.42;
    }
    final ys = [
      for (var i = 0; i < count; i++)
        straight ? (i - (count - 1) / 2) * row : radius * sin(angles[i]),
    ];
    final xs = [for (var i = 0; i < count; i++) straight ? radius : radius * cos(angles[i])];
    // How far the farthest name reaches from the curve's middle, and the nearest button.
    final reach = [for (var i = 0; i < count; i++) xs[i] + button / 2 + between + names[i].width];
    final most = reach.fold(0.0, max);
    final least = xs.fold(double.infinity, min) - button / 2;
    final inset = poster.width * 0.15;
    final bool right;
    final double x;
    if (screen.width - margin - (poster.right - inset) >= most) {
      right = true;
      x = poster.right - inset;
    } else if (poster.left + inset - margin >= most) {
      right = false;
      x = poster.left + inset;
    } else {
      // Neither side has room (a phone): over the poster, bulging to the side with more space,
      // the whole curve kept on screen with its names, as far toward the poster as that allows.
      right = screen.width - poster.center.dx >= poster.center.dx;
      if (right) {
        final lo = margin - least, hi = screen.width - margin - most;
        x = lo > hi ? lo : poster.center.dx.clamp(lo, hi);
      } else {
        final lo = margin + most, hi = screen.width - margin + least;
        x = lo > hi ? hi : poster.center.dx.clamp(lo, hi);
      }
    }
    // Kept on screen top and bottom: a lower poster near the edge pushes the curve up.
    final up = ys.first - button / 2, down = ys.last + button / 2;
    final y = top - up <= bottom - down
        ? poster.center.dy.clamp(top - up, bottom - down)
        : (top + bottom) / 2 - (up + down) / 2;
    final sign = right ? 1.0 : -1.0;
    final centres = [for (var i = 0; i < count; i++) Offset(x + sign * xs[i], y + ys[i])];
    final labels = [
      for (var i = 0; i < count; i++)
        () {
          final c = centres[i];
          // Never past the screen's edge: a name too long for what's left is cut short.
          final start = right ? c.dx + button / 2 + between : c.dx - button / 2 - between;
          var width = min(
            names[i].width,
            max(0.0, right ? screen.width - margin - start : start - margin),
          );
          // Too little room to read any of it: the button alone, its name read out.
          if (width < 48) width = 0;
          return Rect.fromLTWH(
            right ? start : start - width,
            c.dy - names[i].height / 2,
            width,
            names[i].height,
          );
        }(),
    ];
    return ArcLayout._(
      origin: Offset(x, y),
      centres: centres,
      labels: labels,
      right: right,
      button: button,
    );
  }
}

// What the options keep clear of: the system's bars, a phone's own bar at the top and its tabs
// along the bottom, and the window's own buttons along the top of a computer's window.
EdgeInsets optionsInsets(EdgeInsets padding, Size screen) {
  var top = padding.top, bottom = padding.bottom;
  if (phoneLayout(screen)) {
    top += phoneBarHeight;
    if (phoneNavShown) bottom += phoneNavHeight;
  }
  if (buttonsWidth > 0 && !fullscreen.value) top = max(top, buttonsHeight);
  return padding.copyWith(top: top, bottom: bottom);
}

// How an option's name is set, and the room around it. Its spacing is said outright: the
// Material around the options would otherwise lend it the theme's, wider than it was measured
// at, and cut the name short.
TextStyle _nameStyle(bool on) =>
    textStyle(size: TypeSize.fs13, weight: on ? 600 : 500, height: 1.2).copyWith(letterSpacing: 0);
const _namePadding = EdgeInsets.symmetric(horizontal: Space.s3, vertical: 5);

// The size each option's name takes at this text size.
List<Size> measureNames(List<PosterOption> options, TextScaler scale) => [
  for (final o in options)
    () {
      final p = TextPainter(
        text: TextSpan(text: o.label, style: _nameStyle(o.on)),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: scale,
      )..layout();
      final size = Size(p.width + _namePadding.horizontal + 1, p.height + _namePadding.vertical);
      p.dispose();
      return size;
    }(),
];

class _Floating extends StatefulWidget {
  const _Floating({
    required this.poster,
    required this.track,
    required this.scrolls,
    required this.lifted,
    required this.band,
    required this.options,
    required this.title,
    required this.animation,
    required this.byKey,
    required this.onPick,
  });

  final Rect poster;
  // Where the card's poster is now, while it's on screen.
  final Rect? Function() track;
  final List<ScrollPosition> scrolls;
  final Widget? lifted;
  final Rect? band;
  final List<PosterOption> options;
  final String title;
  final Animation<double> animation;
  final bool byKey;
  final ValueChanged<PosterOption> onPick;

  @override
  State<_Floating> createState() => _FloatingState();
}

class _FloatingState extends State<_Floating> with SingleTickerProviderStateMixin {
  final scope = FocusScopeNode(debugLabel: 'poster options');
  // Where the card's poster is: the lit copy and the options keep to it if the page under them
  // moves as they open (a glide of the wheel finishing, the page settling) or is scrolled.
  late Rect poster = widget.poster;
  late final Ticker settling;

  void follow([Duration? at]) {
    if (at != null && at > const Duration(seconds: 1)) settling.stop();
    final now = widget.track();
    if (!mounted || now == null) return;
    final moved = (now.topLeft - poster.topLeft).distance > 0.25 || now.size != poster.size;
    if (moved) setState(() => poster = now);
  }

  // OK went down since the options opened: until it has, the OK that opened them (still held,
  // repeating, then let go) picks nothing.
  bool fresh = false;

  @override
  void initState() {
    super.initState();
    // Watched every frame for a moment as they open, then whenever the page scrolls.
    settling = createTicker(follow)..start();
    for (final s in widget.scrolls) {
      s.addListener(follow);
    }
    // Opened with keys: the arrows are on the first option straight away.
    if (!widget.byKey) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      scope.requestFocus();
      scope.nextFocus();
    });
  }

  KeyEventResult guard(FocusNode _, KeyEvent e) {
    if (!okKeys.contains(e.logicalKey)) return KeyEventResult.ignored;
    if (e is KeyRepeatEvent) return KeyEventResult.handled;
    if (e is KeyDownEvent) {
      fresh = true;
      return KeyEventResult.ignored;
    }
    return fresh ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  @override
  void dispose() {
    for (final s in widget.scrolls) {
      s.removeListener(follow);
    }
    settling.dispose();
    scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options;
    final arc = ArcLayout.around(
      poster,
      MediaQuery.sizeOf(context),
      optionsInsets(MediaQuery.paddingOf(context), MediaQuery.sizeOf(context)),
      measureNames(options, MediaQuery.textScalerOf(context)),
      band: widget.band,
    );
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: '${widget.title}, options',
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: guard,
        child: FocusScope(
          node: scope,
          child: Material(
            type: MaterialType.transparency,
            child: AnimatedBuilder(
              animation: widget.animation,
              builder: (context, _) => Stack(
                children: [
                  if (widget.lifted case final lifted?)
                    Positioned.fromRect(
                      rect: poster,
                      child: LiftedPoster(
                        grow: reduced ? 1 : widget.animation.value.clamp(0.0, 1.0),
                        child: lifted,
                      ),
                    ),
                  for (final (i, o) in options.indexed)
                    () {
                      // Each button flies out from the poster along its spoke, a moment after the
                      // one above it.
                      final start = options.length < 2 ? 0.0 : 0.35 * i / (options.length - 1);
                      final t = reduced
                          ? 1.0
                          : Curves.easeOutBack.transform(
                              ((widget.animation.value - start) / (1 - start)).clamp(0.0, 1.0),
                            );
                      final shift = arc.at(i, 0.55 + 0.45 * t) - arc.centres[i];
                      final box = arc.rowAt(i).shift(shift);
                      return Positioned.fromRect(
                        rect: box,
                        child: Opacity(
                          opacity: t.clamp(0.0, 1.0),
                          child: _Option(
                            option: o,
                            right: arc.right,
                            button: arc.button,
                            name: arc.labels[i].width,
                            onTap: () => widget.onPick(o),
                          ),
                        ),
                      );
                    }(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// The poster held, over the dimming: 4% larger about its middle and ringed in 2 points of the
// page's white, as it [grow]s from the card's own size, in its own colours (the shadow goes
// under it, not over it). It takes no taps: one on it closes the options.
class LiftedPoster extends StatelessWidget {
  const LiftedPoster({super.key, required this.grow, required this.child});

  final double grow;
  final Widget child;

  static const scale = 1.04, ring = 2.0;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: Transform.scale(
        scale: 1 + (scale - 1) * grow,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            boxShadow: [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.6), blurRadius: 24)],
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: Tone.print, width: ring),
            ),
            child: child,
          ),
        ),
      ),
    ),
  );
}

// A round button, glowing softly so it stands off whatever is behind it, with its name beside it
// on the outside of the curve.
class _Option extends StatelessWidget {
  const _Option({
    required this.option,
    required this.right,
    required this.button,
    required this.name,
    required this.onTap,
  });

  final PosterOption option;
  final bool right;
  final double button, name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final b = button;
    return Tap(
      onTap: onTap,
      label: option.toggle ?? option.label,
      toggled: option.toggle == null ? null : option.on,
      ring: 3,
      builder: (_, hover) {
        final lit = hover || option.on;
        final circle = Container(
          width: b,
          height: b,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: option.on
                ? Tone.print
                : hover
                ? Tone.controlHover
                : const Color.fromRGBO(22, 22, 21, 0.94),
            border: Border.all(color: Tone.edgeTop),
            boxShadow: [
              // The glow: warm light, as the logo's eyes have, a little stronger on the one
              // the pointer is on.
              BoxShadow(
                color: Tone.logoGlow.withValues(alpha: lit ? 0.55 : 0.32),
                blurRadius: lit ? 30 : 22,
                spreadRadius: lit ? 3 : 1,
              ),
              const BoxShadow(
                color: Color.fromRGBO(0, 0, 0, 0.55),
                offset: Offset(0, 6),
                blurRadius: 14,
              ),
            ],
          ),
          child: Icon(option.icon, size: b * 26 / 56, color: option.on ? Tone.screen : Tone.print),
        );
        final label = SizedBox(
          width: name,
          child: Container(
            padding: _namePadding,
            decoration: BoxDecoration(
              color: const Color.fromRGBO(12, 12, 11, 0.96),
              borderRadius: BorderRadius.circular(12),
              boxShadow: const [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.5), blurRadius: 10)],
            ),
            child: Text(
              option.label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: _nameStyle(option.on),
            ),
          ),
        );
        if (name == 0) {
          return Align(
            alignment: right ? Alignment.centerLeft : Alignment.centerRight,
            child: circle,
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: right
              ? [circle, const SizedBox(width: ArcLayout.between), label]
              : [label, const SizedBox(width: ArcLayout.between), circle],
        );
      },
    );
  }
}
