// The site's header (src/components/Header.jsx).
import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart'
    show Icon, Icons, InputBorder, InputDecoration, Material, MaterialType, TextField;

import '../data/catalogue.dart' as data;
import '../design/picture.dart' show Picture;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyUpEvent, LogicalKeyboardKey, TextInputAction;
import 'package:flutter/widgets.dart';

import '../android/back.dart';
import '../app.dart';
import '../browse/filter_sheet.dart';
import '../data/filters.dart';
import '../data/library.dart';
import '../data/people.dart' show creditHits;
import '../data/recent_searches.dart';
import '../data/themes.dart' show themeIndex;
import '../design/display_size.dart' show displayScale;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../input/moves.dart' show SkipFirstMove;
import 'router.dart';
import 'settings_page.dart' show SettingsSection;
import 'window_bar.dart';
import 'wordmark.dart';

// Search (/all) is the box beside them, and Add-ons and the country are in Settings.
const links = [
  ('/', 'Home'),
  ('/movies', 'Movies'),
  ('/series', 'Series'),
  ('/anime', 'Anime'),
  ('/list', 'My list'),
];

const _duration = Duration(milliseconds: 150);

// Tells the page how tall the header really is, since its links can take two lines.
class HeightReport extends SingleChildRenderObjectWidget {
  const HeightReport({super.key, required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, RenderHeight renderObject) =>
      renderObject.onHeight = onHeight;
}

class RenderHeight extends RenderProxyBox {
  RenderHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? last;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == last) return;
    last = size.height;
    final height = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}

class Header extends StatelessWidget {
  const Header({super.key, required this.router, required this.raised, required this.pointer});

  final AppRouter router;
  final bool raised;
  final ValueListenable<Offset?> pointer;

  // How much of the window the header takes, for the page to start beneath it.
  // A TV is asked first: its screen can be small in points, but it never gets a phone's bar.
  static double heightFor(Size size) {
    if (onTv) return tvHeaderHeight;
    if (phoneLayout(size)) return phoneBarHeight;
    final room = buttonsRoom;
    final band = room > 0 ? room + _bandWithButtons : _band;
    return fitsOneRow(size.width)
        ? band
        : band + _scaler.scale(TypeSize.fs15) * _linkHeight + _belowLinks;
  }

  // Which of the header's layouts a screen this size gets, so each keeps its own measured
  // height. The window's buttons hidden in fullscreen take their room away with them.
  static String layoutFor(Size size) => onTv
      ? 'tv'
      : phoneLayout(size)
      ? 'phone'
      : '${fitsOneRow(size.width) ? 'one row' : 'two rows'}'
            '${buttonsWidth > 0 && buttonsRoom == 0 ? ', fullscreen' : ''}';

  // The text size the header was last drawn at (the window's, held to the bars' most), for the
  // page to work out the header's layout before it's drawn.
  static TextScaler _scaler = TextScaler.noScaling;

  // Whether the header fits on one row in a window this wide: the wordmark, the links and the
  // tools side by side, with the search box at its least. Measured from the words themselves at
  // the text size in use, and with Filter's room kept on every page, so the header keeps one
  // shape from page to page. Otherwise the links go to a second row.
  static bool fitsOneRow(double width, [TextScaler? scaler]) {
    final s = scaler ?? _scaler;
    final side = edge(width);
    // Up to the wordmark: the window's margin, with the Back arrow in it or in the row.
    final lead = _inline(side) ? max(side, macButtonsWidth) + backArrowWidth + backArrowGap : side;
    final link = textStyle(size: TypeSize.fs15, weight: 500);
    final widths = [for (final (_, label) in links) _widthOf(label, link, s)];
    final nav = widths.fold(0.0, (a, b) => a + b) + _linkGap * (widths.length - 1);
    final filter =
        Space.s4 * 2 +
        2 +
        _widthOf('Filter', textStyle(size: TypeSize.fs15, weight: 500, height: 1.2), s) +
        Space.s2 +
        20;
    final tools = _searchLeast + Space.s2 + filter + Space.s3 + 44 * 2;
    final need =
        lead +
        Wordmark.sizeAt(TypeSize.fs42).width +
        Space.s4 +
        Space.s10 +
        nav +
        Space.s6 +
        tools +
        max(0.0, side - iconInset);
    return need <= width;
  }

  static double _widthOf(String text, TextStyle style, TextScaler scaler) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  // The search box at its narrowest on one row; the links' gap, their line's height (in em) and
  // the room under them on a second row.
  static const _searchLeast = 200.0, _linkGap = Space.s6, _linkHeight = 1.6;
  static const _belowLinks = Space.s2;

  // Whether a margin [side] wide has no room for the Back arrow, which then sits in the row.
  // A few points short is let go: the glyph still sits clear of the window's edge.
  static bool _inline(double side) {
    const slot = backArrowWidth + backArrowGap;
    return macButtonsWidth > 0 ? side - slot < macButtonsWidth : side - slot < -4;
  }

  // The window's own buttons (Windows and Linux) keep the top right corner, above the header's
  // rows rather than beside them, so the header's controls can reach the page's right edge
  // without running under them. None in fullscreen, where the buttons are hidden.
  static double get buttonsRoom => buttonsWidth > 0 && !fullscreen.value ? _roomAbove : 0;

  // One row: 72 high; with the buttons above it, a little less of its own, so the header grows by
  // only 16 while its controls (44 high, centred) start below the buttons (32).
  static const _band = 72.0, _bandWithButtons = 64.0, _roomAbove = 24.0;

  // The first arrow press with nothing chosen lands on the page, not up here (input/moves.dart).
  @override
  Widget build(BuildContext context) => SkipFirstMove(child: _build(context));

  Widget _build(BuildContext context) {
    if (onTv) return _TvBar(router: router, raised: raised, pointer: pointer);
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    // A phone keeps one slim bar up here; its places are in the bar along the bottom.
    if (phone) return _PhoneBar(router: router, raised: raised, pointer: pointer);
    return ValueListenableBuilder<bool>(
      valueListenable: fullscreen,
      builder: (context, _, _) => bar(context),
    );
  }

  // Where the header's parts sit in a computer's window this wide: on the window's edge margin
  // (edge(), as Home's shelves), not the page's 1600 column, so it sits the same on every page
  // however wide the window. The wordmark starts at that left edge, with the Back arrow ([arrow]
  // wide, then [gap]) hanging in the margin before it, about 24 clear of it to the eye. A margin
  // with no room for that ([inline]: a narrower window, or a Mac's own buttons in the corner) has
  // the arrow in the row instead, on the edge, the same gap before the wordmark, and only where
  // there's somewhere to go back to. The last icon, Settings, ends at the right edge: its glyph,
  // not the empty part of its target. [top] is the room above the rows, for the window's buttons.
  static ({double left, double arrow, double gap, double right, double top, bool inline}) edgesFor(
    double width,
  ) {
    final side = edge(width);
    const slot = backArrowWidth + backArrowGap;
    final inline = _inline(side);
    final left = inline ? max(side, macButtonsWidth) : max(0.0, side - slot);
    return (
      left: left,
      arrow: backArrowWidth,
      gap: inline ? backArrowGap : side - left - backArrowWidth,
      right: max(0.0, side - iconInset),
      // Two rows start as one does, the links' row under the first.
      top: buttonsRoom,
      inline: inline,
    );
  }

  // How far a header icon's glyph sits inside its 44 wide target.
  static const iconInset = (44.0 - 24.0) / 2;

  Widget bar(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // Kept for the page, which works out the header's height before it's drawn (heightFor).
    _scaler = MediaQuery.textScalerOf(context);
    final oneRow = fitsOneRow(width, _scaler);
    final (:left, :arrow, :gap, :right, :top, :inline) = edgesFor(width);
    final mark = Padding(
      padding: const EdgeInsets.only(right: Space.s4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A computer gets a Back arrow once there's somewhere to go. In the margin its place
          // is kept on Home too, so the wordmark and the links never shift from page to page.
          if (!inline || router.canGoBack) ...[
            SizedBox(
              width: arrow,
              height: backArrowWidth,
              child: router.canGoBack
                  ? BackArrow(onTap: router.back, round: pictureOnTop(router.path))
                  : null,
            ),
            SizedBox(width: gap),
          ],
          Wordmark(size: TypeSize.fs42, pointer: pointer, onTap: () => router.go('/')),
        ],
      ),
    );
    final nav = _Nav(router: router, gap: _linkGap);
    final tools = _Tools(router: router);
    // The first row: as tall as one row alone, its controls clear of the window's buttons.
    final band = top > 0 ? _bandWithButtons : _band;

    final Widget rows;
    if (oneRow) {
      rows = Padding(
        padding: EdgeInsets.fromLTRB(left, top, right, 0),
        child: SizedBox(
          height: band,
          // On a big screen the wordmark, the links and the icons sit together in the middle,
          // easy to find from across a room; on a smaller one they spread to both edges.
          // The links in the very middle, the wordmark against them on the left and the tools on
          // the right: whatever a page adds (a Filter button, the Back arrow) grows away from them,
          // so nothing moves between pages. (Centred as one group, a page's Filter button moved
          // the wordmark and links about 55 points.)
          child: width >= centredFrom
              ? Row(
                  children: [
                    Expanded(
                      child: Align(alignment: Alignment.centerRight, child: mark),
                    ),
                    const SizedBox(width: Space.s10),
                    nav,
                    const SizedBox(width: Space.s10),
                    Expanded(
                      child: Align(alignment: Alignment.centerLeft, child: tools),
                    ),
                  ],
                )
              : Row(
                  children: [
                    mark,
                    const SizedBox(width: Space.s10),
                    nav,
                    const SizedBox(width: Space.s6),
                    Expanded(
                      child: Align(alignment: Alignment.centerRight, child: tools),
                    ),
                  ],
                ),
        ),
      );
    } else {
      // Too narrow for one: the links go to a short second row, starting on the page's left
      // edge (where the wordmark starts, or the arrow in the row), not in the margin.
      final indent = max(0.0, edge(width) - left);
      rows = Padding(
        padding: EdgeInsets.fromLTRB(left, top, right, _belowLinks),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: band,
              child: Row(
                children: [
                  mark,
                  Expanded(
                    child: Align(alignment: Alignment.centerRight, child: tools),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.only(left: indent),
              child: nav,
            ),
          ],
        ),
      );
    }
    final bar = AnimatedContainer(
      duration: _duration,
      curve: ease,
      // No line along its foot: over a picture it showed as a pale stripe across the screen.
      decoration: BoxDecoration(color: raised ? barGlass : const Color(0x00000000)),
      // Empty parts of the header move the window.
      child: Stack(
        children: [
          const Positioned.fill(child: WindowDrag()),
          rows,
        ],
      ),
    );
    return Frosted(raised: raised, child: bar);
  }
}

// The Back arrow's target, and the gap after it to the wordmark: its glyph sits 10 inside the
// target, so the two look about 24 apart.
const backArrowWidth = 44.0, backArrowGap = 14.0;

// A TV's header is one row, so it takes little of a screen seen from across the room: Back,
// the wordmark and the links, then Search, Downloads and Settings as icons. On the search page
// the box takes the links' place. Every part is reached with the remote's arrows.
const tvHeaderHeight = 72.0;

class _TvBar extends StatelessWidget {
  const _TvBar({required this.router, required this.raised, required this.pointer});

  final AppRouter router;
  final bool raised;
  final ValueListenable<Offset?> pointer;

  @override
  Widget build(BuildContext context) {
    final search = router.path == '/all';
    return Frosted(
      raised: raised,
      child: AnimatedContainer(
        duration: _duration,
        curve: ease,
        height: tvHeaderHeight,
        decoration: BoxDecoration(color: raised ? barGlass : const Color(0x00000000)),
        child: ListenableBuilder(
          listenable: Listenable.merge([app.library, app.store, _unfinished, filtersOnPage]),
          // The wordmark, the links and the icons together in the middle of the screen, while
          // the search box isn't open across it.
          builder: (context, _) => Row(
            mainAxisAlignment: search ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              SizedBox(
                width: backArrowWidth,
                height: backArrowWidth,
                child: router.canGoBack
                    ? BackArrow(onTap: router.back, round: pictureOnTop(router.path))
                    : null,
              ),
              const SizedBox(width: backArrowGap),
              Wordmark(size: TypeSize.fs28, pointer: pointer, onTap: () => router.go('/')),
              const SizedBox(width: Space.s6),
              if (search) ...[
                // Its filters are an icon inside the box (SearchBox).
                Expanded(child: SearchBox(router: router)),
              ] else ...[
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: _Nav(router: router, gap: Space.s5),
                  ),
                ),
                const SizedBox(width: Space.s6),
                // To the box, with the last search kept, as on a phone.
                _IconTap(icon: Icons.search, label: 'Search', onTap: () => focusSearch(router)),
              ],
              const SizedBox(width: Space.s2),
              _IconTap(
                icon: router.path == '/downloads' ? Icons.download : Icons.download_outlined,
                label: 'Downloads',
                count: _unfinished.value,
                onTap: () => router.go('/downloads'),
              ),
              _IconTap(
                icon: router.place == '/settings' ? Icons.settings : Icons.settings_outlined,
                label: 'Settings',
                onTap: () => router.go('/settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Over the page, the bar frosts what's beneath it. The wrapper is always there, only switched
// on and off: swapping it in and out would build the whole bar anew, search box and all, which
// took the cursor out of the box as the page scrolled. On a phone, a TV or a box short of memory
// there's no frosting: the blur is worked out again at every frame anything under the bar moves
// (Home's shelves, always), and the bar is all but solid there instead ([barGlass]).
class Frosted extends StatelessWidget {
  const Frosted({super.key, required this.raised, required this.child});

  final bool raised;
  final Widget child;

  @override
  Widget build(BuildContext context) => lowPower
      ? child
      : ClipRect(
          child: BackdropFilter(
            enabled: raised,
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: child,
          ),
        );
}

// The bar's colour over the page: see-through to the frosting, or nearly solid where there's no
// frosting (Frosted).
Color get barGlass => lowPower ? Tone.surface1.withValues(alpha: 0.94) : Tone.surface1Glass;

// Back to the previous page: just the arrow, a little dimmer until the pointer is on it.
class BackArrow extends StatelessWidget {
  const BackArrow({super.key, required this.onTap, this.round = false});

  final VoidCallback onTap;
  // Over a picture (Home's, a title's): the arrow in its dark circle, which shows on anything.
  final bool round;

  @override
  Widget build(BuildContext context) => round
      ? _RoundBack(onTap: onTap)
      : Tap(
          onTap: onTap,
          label: 'Back',
          builder: (_, hover) => SizedBox(
            width: backArrowWidth,
            height: backArrowWidth,
            child: Icon(
              Icons.arrow_back,
              size: 24,
              color: hover ? Tone.print : Tone.print.withValues(alpha: 0.8),
            ),
          ),
        );
}

// A phone's top bar is one row: the bar along the bottom holds its places.
const phoneBarHeight = 56.0;
// The tabs along the bottom: 60 high with their names; 44 on a phone held sideways, where height
// is short and the tabs are icons only (their names still read out).
double get phoneNavHeight => phoneSideways ? 44 : 60;

bool get phoneSideways {
  if (!handheld) return false;
  final view = PlatformDispatcher.instance.views.firstOrNull;
  if (view == null) return false;
  return view.physicalSize.width > view.physicalSize.height;
}

// Home and a title page open with a picture, which runs up under a phone's bar and the status
// bar. The bar is see-through over it until the page scrolls on.
bool pictureOnTop(String path) =>
    path == '/' || path.startsWith('/title/') || path.startsWith('/franchise/');

// The room a phone's bar takes at the top of the screen: the status bar and the bar, the same
// on every page.
double phoneBarSpace(BuildContext context) => MediaQuery.paddingOf(context).top + phoneBarHeight;

// How many filters the search has chosen, for the Filter button's count. On a phone the chip
// lit under the box isn't counted: it shows already. A TV has no chips ([chips] false), so its
// count has every one.
int _chosenFilters(AppRouter router, {bool chips = true}) {
  final rows = app.library.rows;
  if (rows == null) return 0;
  final place = ListPlace(router);
  final view = browse(place.kind, place.params, app.store, rows, app.library.version);
  return view.chosen - (chips && place.kind == 'all' ? view.active['type']!.length : 0);
}

void _openFilters(BuildContext context, AppRouter router) {
  app.library.load(app.store.region);
  showFilters(context, router);
}

// Downloads still to finish, for the badge on the Downloads icon. The downloads change several
// times a second while one runs; this changes only with the number, so the header redraws then.
ValueNotifier<int> get _unfinished => _count ??= _countUnfinished();
ValueNotifier<int>? _count;

ValueNotifier<int> _countUnfinished() {
  final count = ValueNotifier<int>(0);
  void update() => count.value = app.downloads.active.length + app.downloads.waiting.length;
  app.downloads.addListener(update);
  update();
  return count;
}

// The Search tab asking the box for the keyboard: at once when the box is there, or as soon as
// it is, when the tab opened an empty search.
final _searchAsked = ValueNotifier<int>(0);
bool _focusWhenShown = false;

// "/" from anywhere: the cursor in the search box, opening search first where the box is only
// there (a TV, a phone). The words typed before stay.
void focusSearch(AppRouter router) {
  if (_searchFocus.context != null) {
    _searchAsked.value++;
    return;
  }
  _focusWhenShown = true;
  router.go(_lastSearch?.toString() ?? '/all');
}

// The Menu key, on a page with a list: its filters.
void openFiltersFor(BuildContext context, AppRouter router) => _openFilters(context, router);
// The last search, which the Search tab (or a TV's Search button) comes back to.
Uri? _lastSearch;

// Each search is remembered as it changes (the shell tells it of every page shown).
void noteSearch(AppRouter router) {
  if (router.path == '/all') _lastSearch = router.here;
}

// Signed out: the next account starts with no search of the last one's, in the box or kept.
void forgetSearch() {
  _lastSearch = null;
  _stopSearchWait();
  _searchText.clear();
}

// What a phone's bar calls a page, so the page needs no heading of its own.
const _barNames = {
  '/list': 'My list',
  '/continue': 'Continue watching',
  '/downloads': 'Downloads',
  '/settings': 'Settings',
  '/addons': 'Add-ons',
  '/franchises': 'Franchises',
  '/controls': 'Controls',
};
// The tabs' own pages. Back from one goes Home, so they need no Back arrow.
const _tabPages = {'/', '/list', '/downloads', '/settings'};

// On a phone, Movies, Series and Anime are chips that filter search, as Netflix's Shows and
// Movies chips do. They sit beside the wordmark on Home and under the box on the search page.
const _chips = [('movie', 'Movies'), ('series', 'Series'), ('anime', 'Anime')];

// A phone's top bar. Home has the wordmark and the chips; search has its box, the Filter
// button and the chips; a title page has just Back, over its picture; the other pages say
// their name.
class _PhoneBar extends StatefulWidget {
  const _PhoneBar({required this.router, required this.raised, required this.pointer});

  final AppRouter router;
  final bool raised;
  final ValueListenable<Offset?> pointer;

  @override
  State<_PhoneBar> createState() => _PhoneBarState();
}

class _PhoneBarState extends State<_PhoneBar> {
  // Out of search to where it was opened from.
  void closeSearch() {
    final router = widget.router;
    FocusManager.instance.primaryFocus?.unfocus();
    router.canGoBack ? router.back() : router.go('/');
  }

  void pick(String type) => pickType(widget.router, type);

  @override
  Widget build(BuildContext context) {
    final router = widget.router;
    final path = router.path;
    final width = MediaQuery.sizeOf(context).width;
    final side = gutter(width);
    // A narrow computer window keeps clear of a Mac's three buttons on the left; its own
    // buttons sit at the end of the row.
    final left = max(side, macButtonsWidth);
    final right = buttonsWidth > 0 ? 0.0 : side - Space.s2;
    final search = path == '/all';
    final over = pictureOnTop(path) && !widget.raised;
    final Widget row;
    if (search) {
      row = Row(
        children: [
          _IconTap(icon: Icons.arrow_back, label: 'Close search', onTap: closeSearch),
          const SizedBox(width: Space.s1),
          // Its filters are an icon inside the box (SearchBox).
          Expanded(child: SearchBox(router: router, phone: true)),
          const SizedBox(width: Space.s1),
          const WindowButtons(),
        ],
      );
    } else if (path == '/') {
      row = Row(
        children: [
          Wordmark(size: TypeSize.fs21, pointer: widget.pointer, onTap: () => router.go('/')),
          const SizedBox(width: Space.s4),
          Expanded(
            child: _ChipRow(
              type: null,
              onPick: pick,
              // Over Home's picture nothing behind it is one colour; scrolled, a frosted bar
              // isn't either, but the solid one of a phone is. A phone or TV fades the end over
              // the picture into near black, painted over the chips: a mask of their own is a
              // layer drawn every frame while the shelves move under the bar.
              solid: over
                  ? (lowPower ? const Color(0xD9000000) : null)
                  : !widget.raised
                  ? Tone.screen
                  : lowPower
                  ? Tone.surface1
                  : null,
            ),
          ),
          const WindowButtons(),
        ],
      );
    } else if (pictureOnTop(path)) {
      row = Row(
        children: [
          // Always the round one over a picture, scrolled or not.
          _RoundBack(onTap: router.back),
          const Spacer(),
          const WindowButtons(),
        ],
      );
    } else {
      final name = _barNames[path] ?? SettingsSection.at(path)?.title;
      row = Row(
        children: [
          // A tab's own page has no Back arrow: Back from it goes Home, as the Home tab does.
          if (!_tabPages.contains(path) && router.canGoBack) ...[
            _IconTap(icon: Icons.arrow_back, label: 'Back', onTap: router.back),
            const SizedBox(width: Space.s1),
          ],
          Expanded(
            child: name == null
                ? const SizedBox.shrink()
                : Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                  ),
          ),
          const WindowButtons(),
        ],
      );
    }
    final bar = AnimatedContainer(
      duration: _duration,
      curve: ease,
      // The bar's colour runs up under the status bar. Over a picture it's a soft shade, just
      // enough for the status bar and the wordmark to read.
      decoration: over
          ? const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x99000000), Color(0x00000000)],
              ),
            )
          : BoxDecoration(color: widget.raised ? barGlass : Tone.screen),
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              const Positioned.fill(child: WindowDrag()),
              Padding(
                padding: EdgeInsets.only(left: left, right: right),
                child: SizedBox(height: phoneBarHeight, child: row),
              ),
            ],
          ),
        ],
      ),
    );
    // Over the page, the bar frosts what's beneath it, as the computer's header does.
    return Frosted(raised: widget.raised, child: bar);
  }
}

// From Home a chip opens search with that type chosen. On the search page it swaps the type
// in place, and the lit one takes it off again.
void pickType(AppRouter router, String type) {
  if (router.path != '/all') return router.go('/all?type=$type');
  final next = {...router.here.queryParameters};
  if (next['type'] == type) {
    next.remove('type');
  } else {
    next['type'] = type;
  }
  router.go(
    Uri(path: '/all', queryParameters: next.isEmpty ? null : next).toString(),
    replace: true,
  );
}

// The chips at the top of a phone's search page, under its bar, so the bar itself is the one
// height on every page.
class SearchChips extends StatelessWidget {
  const SearchChips({super.key, required this.router});

  final AppRouter router;

  @override
  // A finger's 48 on screen, whatever the display size draws it at.
  Widget build(BuildContext context) => SizedBox(
    height: touchTarget / min(1, displayScale),
    child: _ChipRow(
      type: router.here.queryParameters['type'],
      onPick: (type) => pickType(router, type),
      solid: Tone.screen,
    ),
  );
}

// The three chips, scrolling sideways when large text needs more room than there is. The lit
// one is brought into view.
class _ChipRow extends StatefulWidget {
  const _ChipRow({required this.type, required this.onPick, this.solid});

  // The one colour behind the row, if it's one (or a shade over a picture), which its end fades
  // into, painted over the chips there rather than masking them out of a layer of their own.
  final Color? solid;

  // The type chosen, whose chip is lit.
  final String? type;
  final ValueChanged<String> onPick;

  @override
  State<_ChipRow> createState() => _ChipRowState();
}

class _ChipRowState extends State<_ChipRow> {
  final lit = GlobalKey();
  final list = GlobalKey();
  // The chips run past the row's end (large text): only then does its end fade.
  bool more = false;

  bool measure(ScrollMetricsNotification n) {
    final now = n.metrics.maxScrollExtent > 0;
    if (now != more) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => more = now);
      });
    }
    return false;
  }

  void reveal() {
    final chip = lit.currentContext;
    if (chip != null && chip.mounted) {
      Scrollable.ensureVisible(
        chip,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
  }

  @override
  void didUpdateWidget(_ChipRow old) {
    super.didUpdateWidget(old);
    if (old.type != widget.type) WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
  }

  // The last chip clear of the row's end, and the row fading out there, so a chip cut short by
  // large text reads as more to scroll to rather than a word cut off. Only when the chips run
  // past it: with room for them all, nothing is faded.
  @override
  Widget build(BuildContext context) {
    final chips = NotificationListener<ScrollMetricsNotification>(
      onNotification: measure,
      child: chipList(),
    );
    if (!more) return chips;
    final solid = widget.solid;
    if (solid != null) {
      return Stack(
        children: [
          chips,
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: Space.s5,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [solid.withValues(alpha: 0), solid]),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => LinearGradient(
        colors: const [Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
        stops: [0, r.width <= 0 ? 1 : max(0.0, 1 - Space.s5 / r.width), 1],
      ).createShader(r),
      child: chips,
    );
  }

  Widget chipList() => ListView(
    key: list,
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.only(right: Space.s5),
    children: [
      for (final (type, label) in _chips) ...[
        Center(
          child: _Chip(
            key: type == widget.type ? lit : null,
            label: label,
            current: type == widget.type,
            onTap: () => widget.onPick(type),
          ),
        ),
        const SizedBox(width: Space.s2),
      ],
    ],
  );
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.label, required this.current, required this.onTap});

  final String label;
  final bool current;
  final VoidCallback onTap;

  // Its state outside the tap, whose label stands for everything inside it.
  @override
  Widget build(BuildContext context) => Semantics(
    selected: current,
    checked: current,
    child: Tap(
      onTap: onTap,
      label: label,
      builder: (context, _) => Container(
        height: 34,
        // Tighter on a small phone, so all three fit beside the wordmark.
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width < 400 ? Space.s3 : Space.s4,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          // A little shade behind each, for the label to read over a picture.
          color: current ? Tone.print : const Color(0x33000000),
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: current ? Tone.print : Tone.controlEdge),
        ),
        child: Text(
          label,
          style: textStyle(
            size: TypeSize.fs13,
            weight: 600,
            color: current ? Tone.onSelected : Tone.print,
            height: 1,
          ),
        ),
      ),
    ),
  );
}

// Back over a picture: the arrow in a small dark circle, which shows on anything.
class _RoundBack extends StatelessWidget {
  const _RoundBack({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: 'Back',
    builder: (_, hover) => SizedBox(
      width: 44,
      height: 44,
      child: Center(
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: hover ? const Color(0xCC000000) : const Color(0x8C000000),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.arrow_back, size: 22, color: Tone.print),
        ),
      ),
    ),
  );
}

// A plain icon to tap, with a number in the corner when there is one.
class _IconTap extends StatelessWidget {
  const _IconTap({required this.icon, required this.label, required this.onTap, this.count = 0});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int count;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: count > 0 ? '$label, $count' : label,
    builder: (_, hover) => SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(icon, size: 24, color: hover ? Tone.print : Tone.print.withValues(alpha: 0.85)),
          if (count > 0) Positioned(top: 6, right: 4, child: _Badge(count)),
        ],
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.count);

  final int count;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
    decoration: BoxDecoration(color: Tone.print, borderRadius: BorderRadius.circular(8)),
    alignment: Alignment.center,
    child: Text(
      '$count',
      style: textStyle(size: 10, weight: 700, color: Tone.onSelected, height: 1),
    ),
  );
}

// A phone's tabs along the bottom, within reach of a thumb, as in the big streaming apps. The
// lit tab is the place this page belongs to, so a title opened from My list keeps My list lit.
class PhoneNav extends StatelessWidget {
  const PhoneNav({super.key, required this.router, required this.onTop});

  final AppRouter router;
  // Takes the page back to its top, for a tap on the tab already showing.
  final VoidCallback onTop;

  void open(String href) => router.path == href ? onTop() : router.go(href);

  // The Search tab comes back to the last search. An empty one brings the keyboard up, and so
  // does a tap while search is already showing.
  void openSearch() {
    if (router.path == '/all') {
      onTop();
      _searchAsked.value++;
      return;
    }
    final to = _lastSearch ?? Uri(path: '/all');
    _focusWhenShown = (to.queryParameters['q'] ?? '').isEmpty;
    router.go(to.toString());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _unfinished,
    builder: (context, _) {
      final tab = router.path == '/addons' ? '/settings' : router.place;
      // The bar's colour runs on under the gesture bar.
      final under = MediaQuery.paddingOf(context).bottom;
      return Container(
        height: phoneNavHeight + under,
        padding: EdgeInsets.only(bottom: under),
        decoration: const BoxDecoration(
          color: Tone.surface1,
          border: Border(top: BorderSide(color: Tone.rule)),
        ),
        child: Row(
          // Home sits in the middle, under the thumb.
          children: [
            _NavItem(
              label: 'My list',
              icon: tab == '/list' ? Icons.bookmark : Icons.bookmark_border,
              current: tab == '/list',
              onTap: () => open('/list'),
            ),
            _NavItem(
              label: 'Search',
              icon: Icons.search,
              current: browsePaths.contains(tab),
              onTap: openSearch,
            ),
            _NavItem(
              label: 'Home',
              icon: tab == '/' ? Icons.home : Icons.home_outlined,
              current: tab == '/',
              onTap: () => open('/'),
            ),
            _NavItem(
              label: 'Settings',
              icon: tab == '/settings' ? Icons.settings : Icons.settings_outlined,
              current: tab == '/settings',
              onTap: () => open('/settings'),
            ),
            _NavItem(
              label: 'Downloads',
              icon: tab == '/downloads' ? Icons.download : Icons.download_outlined,
              current: tab == '/downloads',
              count: _unfinished.value,
              onTap: () => open('/downloads'),
            ),
          ],
        ),
      );
    },
  );
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.current,
    required this.onTap,
    this.count = 0,
  });

  final String label;
  final IconData icon;
  final bool current;
  final VoidCallback onTap;
  final int count;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Tap(
      onTap: onTap,
      label: label,
      ring: 0,
      builder: (_, _) => Semantics(
        selected: current,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(icon, size: 24, color: current ? Tone.print : Tone.silver),
                if (count > 0) Positioned(top: -4, right: -10, child: _Badge(count)),
              ],
            ),
            if (!phoneSideways) ...[
              const SizedBox(height: 3),
              // A narrow phone or large text shrinks the label to fit rather than cutting it.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: textStyle(
                      size: 11,
                      weight: current ? 600 : 500,
                      color: current ? Tone.print : Tone.silver,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

// Search, the filter menu on a page with a list, then Downloads and Settings as icons. The
// country is chosen in Settings.
class _Tools extends StatelessWidget {
  const _Tools({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _unfinished,
    builder: (context, _) {
      final width = MediaQuery.sizeOf(context).width;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SizedBox(
              width: (width * 0.36).clamp(0, 300),
              child: SearchBox(router: router),
            ),
          ),
          // The filters are an icon inside the box (SearchBox); Ctrl+F and the Menu key still
          // open them.
          const SizedBox(width: Space.s3),
          _IconTap(
            icon: router.path == '/downloads' ? Icons.download : Icons.download_outlined,
            label: 'Downloads',
            count: _unfinished.value,
            onTap: () => router.go('/downloads'),
          ),
          _IconTap(
            icon: router.place == '/settings' ? Icons.settings : Icons.settings_outlined,
            label: 'Settings',
            onTap: () => router.go('/settings'),
          ),
        ],
      );
    },
  );
}

// Two groups, so when one line isn't enough My list goes to the second deck on its own.
class _Nav extends StatelessWidget {
  const _Nav({required this.router, required this.gap});

  final AppRouter router;
  final double gap;

  Widget group(Iterable<(String, String)> items) => Wrap(
    spacing: gap,
    runSpacing: Space.s1,
    children: [
      for (final (href, label) in items)
        _NavLink(label: label, current: router.path == href, onTap: () => router.go(href)),
    ],
  );

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: gap,
    runSpacing: Space.s1,
    children: [group(links.take(4)), group(links.skip(4))],
  );
}

class _NavLink extends StatelessWidget {
  const _NavLink({required this.label, required this.current, required this.onTap});

  final String label;
  final bool current;
  final VoidCallback onTap;

  // On a TV each is at least 48 across and high, for the remote's ring to sit around.
  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) {
      final drawn = Semantics(link: true, selected: current, child: link(hover));
      return onTv ? MinTarget(child: drawn) : drawn;
    },
  );

  Widget link(bool hover) => CustomPaint(
    foregroundPainter: current ? _Underline() : null,
    child: AnimatedDefaultTextStyle(
      duration: _duration,
      curve: ease,
      style: textStyle(
        size: TypeSize.fs15,
        weight: 500,
        color: hover || current ? Tone.print : Tone.silver,
      ),
      child: Text(label, softWrap: false),
    ),
  );
}

// The site's underline: 1px, set 0.22em below the text.
class _Underline extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height * 0.5 + TypeSize.fs15 * 0.5 + TypeSize.fs15 * 0.22;
    canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), Paint()..color = Tone.print);
  }

  @override
  bool shouldRepaint(_Underline old) => false;
}

class SearchBox extends StatefulWidget {
  const SearchBox({super.key, required this.router, this.phone = false});

  final AppRouter router;
  // A phone's box has a clear button, and its keyboard's Search key puts the keyboard away.
  final bool phone;

  @override
  State<SearchBox> createState() => _SearchBoxState();
}

// The box's text and focus outlive the box: when the bar is built anew (the window crossing to a
// phone's width, or the phone's bar changing), the new box carries on with the same words, the
// cursor where it was, and the keyboard up if it was.
final _searchFocus = FocusNode(debugLabel: 'search');
final _searchText = TextEditingController();

// A recent search chosen on the page itself (a TV's search page, where the box's own list is
// out of the remote's way): its words go in the box and the search runs.
void searchAgain(String words, AppRouter router) {
  _searchText.value = TextEditingValue(
    text: words,
    selection: TextSelection.collapsed(offset: words.length),
  );
  _stopSearchWait();
  // Its themes too ("time travel"): the index is started, if the box never had the cursor.
  themeIndex();
  _SearchBoxState.look(words, router);
  _searches.add(words);
}

bool _searchHadFocus = false;
// A search typed but not yet looked for, waiting for a pause in the typing.
Timer? _searchWait;
Timer? _creditsAhead;
// At least a quarter second, so a phone's or TV's search isn't worked out between every key.
const searchPause = Duration(milliseconds: 250);
// The search typed last, worked out ahead before it's shown (filters.dart's searchAhead): one
// typed after it takes over.
var _searchTurn = 0;
bool _searchingAhead = false;

// A search waiting to be looked for, or worked out ahead, isn't any more.
void _stopSearchWait() {
  _searchWait?.cancel();
  _searchTurn++;
  _searchingAhead = false;
}

// Whether someone is typing a search, so nothing swaps the page out from under them.
bool get typingSearch =>
    _searchFocus.hasFocus || (_searchWait?.isActive ?? false) || _searchingAhead;

// The device's recent searches; a box shown on its own (in a test) keeps its own.
final _ownSearches = RecentSearches();
RecentSearches get _searches {
  try {
    return app.searches;
  } on Error {
    return _ownSearches;
  }
}

// What changes the filters' count: the catalogue and the store. None for a box shown on its own
// (in a test), with no app around it, where nothing is chosen.
List<Listenable> get _filterNews {
  try {
    return [app.library, app.store];
  } on Error {
    return const [];
  }
}

int _filtersChosen(AppRouter router) {
  try {
    return _chosenFilters(router, chips: false);
  } on Error {
    return 0;
  }
}

class _SearchBoxState extends State<SearchBox> {
  FocusNode get focus => _searchFocus;
  TextEditingController get text => _searchText;
  bool hover = false;
  // Under the box while it has the cursor: recent searches when it's empty, and on a computer
  // or TV the titles and genres the words match as they're typed. A phone's results already
  // fill the page below, so it gets only the recent searches.
  final panel = OverlayPortalController();
  final link = LayerLink();
  List<data.Title> matches = const [];
  List<(String, String)> genresFound = const [];
  Timer? remember;

  // The suggestion the arrows are on (-1: none), and the panel put away with Escape until the
  // words change.
  int active = -1;
  bool dismissed = false;

  // Every suggestion in the order shown, as what choosing it does.
  List<VoidCallback> get choices => [
    for (final w in shownRecent) () => again(w),
    for (final m in matches) () => openTitle(m),
    for (final (slug, _) in genresFound) () => openGenre(slug),
  ];

  // With the panel up, the arrows move through it and the box keeps the cursor; Enter opens
  // the one reached. Escape puts the panel away, then empties the box.
  KeyEventResult onBoxKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final key = e.logicalKey;
    final list = panel.isShowing ? choices : const <VoidCallback>[];
    if (key == LogicalKeyboardKey.arrowDown && list.isNotEmpty) {
      // A remote has no other way out of the box: Down past the last suggestion goes on to
      // what's below. A keyboard stays on the last one, as the mouse is there to leave.
      if (onTv && active >= list.length - 1) {
        setState(() => active = -1);
        return KeyEventResult.ignored;
      }
      setState(() => active = min(active + 1, list.length - 1));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && active >= 0) {
      setState(() => active--);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.gameButtonA) &&
        active >= 0 &&
        active < list.length) {
      final choose = list[active];
      active = -1;
      choose();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonB && e is KeyDownEvent && panel.isShowing) {
      // A controller's B puts the suggestions away; with none showing it's Back.
      setState(() {
        dismissed = true;
        active = -1;
        showPanel();
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && e is KeyDownEvent) {
      if (panel.isShowing) {
        setState(() {
          dismissed = true;
          active = -1;
          showPanel();
        });
        return KeyEventResult.handled;
      }
      if (text.text.isNotEmpty) {
        clear();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void showPanel() {
    final want =
        focus.hasFocus &&
        !dismissed &&
        (shownRecent.isNotEmpty || matches.isNotEmpty || genresFound.isNotEmpty);
    if (want && !panel.isShowing) {
      panel.show();
      // A remote's Back puts the suggestions away before it leaves the page. A phone's
      // panel is only its recent searches, which Back needn't stop at.
      if (!widget.phone) BackSteps.add(closeOnBack);
    }
    if (!want && panel.isShowing) {
      panel.hide();
      BackSteps.remove(closeOnBack);
    }
  }

  bool closeOnBack() {
    if (!mounted || !panel.isShowing) return false;
    setState(() {
      dismissed = true;
      active = -1;
      showPanel();
    });
    return true;
  }

  List<String> get shownRecent => text.text.trim().isEmpty ? _searches.words : const [];

  // What the words match, worked out with the search itself, once the typing pauses.
  void suggest(String value) {
    final q = value.trim();
    List<data.Title>? rows;
    try {
      rows = app.library.rows;
    } on Error {
      // A box shown on its own (in a test): no catalogue to suggest from.
    }
    if (widget.phone || q.length < 2 || rows == null) {
      matches = const [];
      genresFound = const [];
    } else {
      // The best five of every match, not of the first few in the catalogue's order.
      matches = bestMatches(q, rows, 5);
      final f = fold(q);
      genresFound = [
        for (final g in app.catalogue.genres)
          if (fold(genreLabel(g)).startsWith(f)) (slugOf(g), genreLabel(g)),
      ].take(3).toList();
    }
    // Rested on long enough to count as a search done.
    remember?.cancel();
    if (q.length >= 2) remember = Timer(const Duration(seconds: 2), () => _searches.add(q));
    if (mounted) setState(showPanel);
  }

  void openTitle(data.Title m) {
    _searches.add(text.text);
    _stopSearchWait();
    focus.unfocus();
    widget.router.go(data.hrefOf(m));
  }

  void openGenre(String slug) {
    _stopSearchWait();
    focus.unfocus();
    widget.router.go('/all?genre=$slug');
  }

  void again(String words) {
    text.value = TextEditingValue(
      text: words,
      selection: TextSelection.collapsed(offset: words.length),
    );
    _stopSearchWait();
    look(words, widget.router);
    suggest(words);
  }

  void refresh() {
    if (mounted) setState(showPanel);
  }

  @override
  void initState() {
    super.initState();
    focus.addListener(focused);
    _searches.addListener(refresh);
    widget.router.addListener(follow);
    follow();
    if (_searchHadFocus) {
      _searchHadFocus = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => ask());
    }
    // Asked for the cursor: "/", the Search tab, a TV's search button.
    _searchAsked.addListener(ask);
    // Only the Search tab (or a TV's search button) opening a search brings the keyboard up;
    // coming back to results leaves it down.
    if (_focusWhenShown) {
      _focusWhenShown = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => ask());
    }
    if (!widget.phone) return;
    text.addListener(refresh);
  }

  // Back in the box, the suggestions put away with Escape come back.
  void focused() {
    if (focus.hasFocus) {
      dismissed = false;
      active = -1;
      // The index of themes ("time travel") is read, or made the first time, away from the
      // screen, from the moment a search may start: not at the app's start, where a phone has
      // enough to do.
      themeIndex();
    }
    refresh();
  }

  void ask() {
    if (mounted) focus.requestFocus();
  }

  void clear() {
    text.clear();
    _stopSearchWait();
    look('', widget.router);
    focus.requestFocus();
  }

  // The box shows what the address says, so going back shows the earlier search. Not while a
  // search is waiting to be looked for: the address hasn't caught up with the box yet.
  void follow() {
    if ((_searchWait?.isActive ?? false) || _searchingAhead) return;
    final q = ListPlace(widget.router).params['q'] ?? '';
    if (q == text.text.trim()) return;
    text.value = TextEditingValue(
      text: q,
      selection: TextSelection.collapsed(offset: q.length),
    );
  }

  // The search runs once the typing pauses, not on every key, so a long catalogue on a slow
  // phone or TV keeps up with the fingers. A title or page opened in that pause (a result
  // tapped) isn't taken away again by the search coming after.
  void onInput(String value) {
    _stopSearchWait();
    dismissed = false;
    active = -1;
    final router = widget.router;
    final from = router.here;
    final turn = _searchTurn;
    _searchWait = Timer(searchPause, () {
      void show() {
        if (turn != _searchTurn) return;
        _searchingAhead = false;
        if (router.here == from) look(value, router);
        suggest(value);
      }

      // A long catalogue is searched a piece at a time first, the screen still drawn, and the
      // page and suggestions then take the answer kept (filters.dart's searchAhead).
      final ahead = _lookAhead(value, router);
      if (ahead == null) return show();
      _searchingAhead = true;
      unawaited(ahead.then((_) => show(), onError: (Object _) => show()));
    });
    // The titles found through people are looked for, away from the screen, once the typing
    // pauses as the search itself does: a thread for each key held up a slow phone or TV.
    _creditsAhead?.cancel();
    _creditsAhead = Timer(searchPause, () => creditHits(value));
    if (value.trim().isEmpty) suggest('');
  }

  static Future<void>? _lookAhead(String value, AppRouter router) {
    List<data.Title>? rows;
    try {
      rows = app.library.rows;
    } on Error {
      // A box shown on its own (in a test): nothing to search.
    }
    if (rows == null || value.trim().isEmpty) return null;
    return searchAhead(value, rows, ListPlace(router).kind);
  }

  // Keeps whatever filters and sort are already chosen. Refining a list replaces its history
  // entry rather than stacking them.
  static void look(String value, AppRouter router) {
    final place = ListPlace(router);
    final q = value.trim();
    final next = {...place.params};
    if (q.isEmpty) {
      next.remove('q');
    } else {
      next['q'] = q;
    }
    router.go(
      Uri(path: '/${place.kind}', queryParameters: next.isEmpty ? null : next).toString(),
      replace: place.listing,
    );
  }

  @override
  void dispose() {
    widget.router.removeListener(follow);
    _searchAsked.removeListener(ask);
    focus.removeListener(focused);
    _searches.removeListener(refresh);
    BackSteps.remove(closeOnBack);
    remember?.cancel();
    text.removeListener(refresh);
    // The next box takes the focus back, as this one goes only because the bar is built anew.
    _searchHadFocus = focus.hasFocus;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: panel,
    overlayChildBuilder: (_) => CompositedTransformFollower(
      link: link,
      targetAnchor: Alignment.bottomLeft,
      offset: const Offset(0, 6),
      // Part of the box's own taps (TextFieldTapRegion): pressing a suggestion doesn't count as
      // pressing outside the box, which on a computer took the cursor away and closed the list
      // before the click arrived, so a recent search often did nothing.
      child: Align(
        alignment: Alignment.topLeft,
        child: TextFieldTapRegion(
          // Never a stop for the focus: the arrows move through it from the box. A remote's Down
          // out of the box went into the list, which closed as the box lost the focus, and the
          // focus fell back into the box.
          child: ExcludeFocus(
            child: _Suggestions(
              active: active,
              recent: shownRecent,
              titles: matches,
              genres: genresFound,
              onRecent: again,
              onForget: _searches.remove,
              onClear: _searches.clear,
              onTitle: openTitle,
              onGenre: openGenre,
            ),
          ),
        ),
      ),
    ),
    child: CompositedTransformTarget(link: link, child: box(context)),
  );

  Widget box(BuildContext context) {
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    // A press anywhere in the box puts the cursor in it: the words take only a line in its middle,
    // and a press on the magnifier, or above or below the words, did nothing.
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: TextFieldTapRegion(
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapDown: (_) {
            if (!focus.hasFocus) focus.requestFocus();
          },
          child: AnimatedContainer(
            duration: _duration,
            curve: ease,
            height: 40,
            decoration: BoxDecoration(
              color: focus.hasFocus ? Tone.controlHover : Tone.control,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: focus.hasFocus
                    ? Tone.print
                    : hover
                    ? Tone.silver
                    : Tone.controlEdge,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  const Positioned(left: 11, child: _SearchIcon()),
                  Padding(
                    padding: EdgeInsets.only(
                      left: 37,
                      right:
                          _filterWidth +
                          (widget.phone || text.text.isNotEmpty ? _clearWidth : Space.s1),
                    ),
                    child: ArrowsLeave(
                      child: Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        onKeyEvent: onBoxKey,
                        child: TextField(
                          controller: text,
                          onChanged: onInput,
                          focusNode: focus,
                          textInputAction: widget.phone ? TextInputAction.search : null,
                          onSubmitted: widget.phone ? (_) => focus.unfocus() : null,
                          style: style,
                          cursorColor: Tone.print,
                          cursorWidth: 1,
                          decoration: InputDecoration(
                            isCollapsed: true,
                            border: InputBorder.none,
                            hintText: 'Search titles',
                            hintStyle: style.copyWith(color: Tone.silver),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // The filters, as a small icon at the box's end (no button of their own beside
                  // it), lit with a dot while any is chosen. Not while the list's own toolbar has
                  // a Filter (filter_sheet.dart's filtersOnPage).
                  Positioned(
                    right: text.text.isNotEmpty ? _clearWidth : 0,
                    child: ListenableBuilder(
                      listenable: Listenable.merge([..._filterNews, filtersOnPage]),
                      builder: (context, _) => filtersOnPage.value > 0
                          ? const SizedBox(width: _filterWidth)
                          : _FilterIcon(
                              chosen: _filtersChosen(widget.router),
                              onTap: () => _openFilters(context, widget.router),
                            ),
                    ),
                  ),
                  // An × to empty the box, on every screen.
                  if (text.text.isNotEmpty)
                    Positioned(
                      right: 0,
                      child: Tap(
                        onTap: clear,
                        label: 'Clear search',
                        builder: (_, hover) => SizedBox(
                          width: _clearWidth,
                          height: 38,
                          child: Icon(
                            Icons.close,
                            size: 20,
                            color: hover ? Tone.print : Tone.silver,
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
    );
  }
}

// The search box's ×, as wide as a finger's target on a touch screen, so it never grows over
// the end of the words.
double get _clearWidth => bigTargets ? touchTarget : 40;

// The filter icon inside the search box, and its room.
const _filterWidth = 36.0;

class _FilterIcon extends StatelessWidget {
  const _FilterIcon({required this.chosen, required this.onTap});

  final int chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: chosen > 0 ? 'Filter, $chosen chosen' : 'Filter',
    builder: (_, hover) => SizedBox(
      width: _filterWidth,
      height: 38,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(Icons.tune, size: 18, color: hover || chosen > 0 ? Tone.print : Tone.silver),
          if (chosen > 0)
            const Positioned(
              top: 9,
              right: 7,
              child: SizedBox.square(
                dimension: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Tone.print, shape: BoxShape.circle),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

// The panel under the search box: recent searches, or titles and genres the words match.
class _Suggestions extends StatelessWidget {
  const _Suggestions({
    this.active = -1,
    required this.recent,
    required this.titles,
    required this.genres,
    required this.onRecent,
    required this.onForget,
    required this.onClear,
    required this.onTitle,
    required this.onGenre,
  });

  // The one the arrows are on, counted through all of them in order.
  final int active;
  final List<String> recent;
  final List<data.Title> titles;
  final List<(String, String)> genres;
  final ValueChanged<String> onRecent, onForget;
  final VoidCallback onClear;
  final ValueChanged<data.Title> onTitle;
  final ValueChanged<String> onGenre;

  @override
  Widget build(BuildContext context) {
    final head = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4);
    var at = 0;
    Widget row({
      required Widget lead,
      required String text,
      String? note,
      required VoidCallback onTap,
      Widget? end,
      // What [end] does, for a screen reader, which hears the row as one: an action of its own.
      (String, VoidCallback)? also,
    }) {
      final reached = at++ == active;
      final tap = Tap(
        onTap: onTap,
        ring: 0,
        label: text,
        builder: (_, hover) => Container(
          color: hover || reached ? Tone.controlHover : null,
          padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
          child: Row(
            children: [
              lead,
              const SizedBox(width: Space.s3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.3),
                    ),
                    if (note != null && note.isNotEmpty)
                      Text(
                        note,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
                      ),
                  ],
                ),
              ),
              ?end,
            ],
          ),
        ),
      );
      if (also case (final label, final act)) {
        return Semantics(
          customSemanticsActions: {CustomSemanticsAction(label: label): act},
          child: tap,
        );
      }
      return tap;
    }

    return Material(
      type: MaterialType.transparency,
      child: Container(
        // As wide as the box allows, and never past a phone's edge.
        width: min(340, MediaQuery.sizeOf(context).width - 72),
        constraints: const BoxConstraints(maxHeight: 420),
        padding: const EdgeInsets.symmetric(vertical: Space.s2),
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tone.edgeTop),
          boxShadow: const [
            BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.55), offset: Offset(0, 12), blurRadius: 32),
          ],
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (recent.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.s3, Space.s1, Space.s2, Space.s1),
                  child: Row(
                    children: [
                      Expanded(child: Text('Recent searches', style: head)),
                      Tap(
                        onTap: onClear,
                        label: 'Clear recent searches',
                        builder: (_, hover) => Padding(
                          padding: const EdgeInsets.all(Space.s1),
                          child: Text(
                            'Clear',
                            style: head.copyWith(color: hover ? Tone.print : Tone.silver),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                for (final w in recent)
                  row(
                    lead: const Icon(Icons.history, size: 18, color: Tone.silver),
                    text: w,
                    onTap: () => onRecent(w),
                    also: ('Forget $w', () => onForget(w)),
                    end: Tap(
                      onTap: () => onForget(w),
                      label: 'Forget $w',
                      builder: (_, hover) =>
                          Icon(Icons.close, size: 16, color: hover ? Tone.print : Tone.silver),
                    ),
                  ),
              ],
              for (final m in titles)
                row(
                  lead: SizedBox(
                    width: 28,
                    child: m.poster != null
                        ? Picture(url: data.posterUrl(m.poster!, 92), aspect: 2 / 3)
                        : const AspectRatio(
                            aspectRatio: 2 / 3,
                            child: ColoredBox(color: Tone.rule),
                          ),
                  ),
                  text: m.title,
                  note: [
                    if (m.year != null) '${m.year}',
                    if (m.type != 'movie') kindName(m.type),
                  ].join(', '),
                  onTap: () => onTitle(m),
                ),
              for (final (slug, label) in genres)
                row(
                  lead: const Icon(Icons.category_outlined, size: 18, color: Tone.silver),
                  text: label,
                  note: 'Genre',
                  onTap: () => onGenre(slug),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String kindName(String type) => switch (type) {
  'series' => 'Series',
  'anime' => 'Anime',
  _ => 'Film',
};

// lucide's Search, as the site uses, at 16px.
class _SearchIcon extends StatelessWidget {
  const _SearchIcon();

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size.square(16), painter: _SearchPainter());
}

class _SearchPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final pen = Paint()
      ..color = Tone.silver
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(Offset(11 * k, 11 * k), 8 * k, pen);
    canvas.drawLine(Offset(21 * k, 21 * k), Offset(16.7 * k, 16.7 * k), pen);
  }

  @override
  bool shouldRepaint(_SearchPainter old) => false;
}
