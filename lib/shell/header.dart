// The site's header (src/components/Header.jsx).
import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart'
    show Icon, Icons, InputBorder, InputDecoration, Material, MaterialType, TextField;

import '../data/catalogue.dart' as data;
import '../design/picture.dart' show Picture;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../app.dart';
import '../browse/dropdown.dart';
import '../browse/filter_sheet.dart';
import '../data/filters.dart';
import '../data/library.dart';
import '../data/recent_searches.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import 'router.dart';
import 'window_bar.dart';
import 'wordmark.dart';

const links = [
  ('/', 'Home'),
  ('/all', 'All'),
  ('/movies', 'Movies'),
  ('/series', 'Series'),
  ('/anime', 'Anime'),
  ('/list', 'My list'),
  ('/addons', 'Add-ons'),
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
    return size.width > headerWraps ? 72 : 134;
  }

  // Which of the three headers a screen this size gets, so each keeps its own measured height.
  static String layoutFor(Size size) => onTv
      ? 'tv'
      : phoneLayout(size)
      ? 'phone'
      : size.width > headerWraps
      ? 'one row'
      : 'two rows';

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (onTv) return _TvBar(router: router, raised: raised, pointer: pointer);
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    // A phone keeps one slim bar up here; its places are in the bar along the bottom.
    if (phone) return _PhoneBar(router: router, raised: raised, pointer: pointer);
    final mark = Padding(
      padding: const EdgeInsets.only(right: Space.s4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A computer gets a Back arrow once there's somewhere to go. Its place is kept on
          // Home too, so the wordmark and the links never shift from page to page.
          SizedBox(
            width: 40,
            height: 40,
            child: router.canGoBack ? BackArrow(onTap: router.back) : null,
          ),
          const SizedBox(width: Space.s2),
          Wordmark(size: TypeSize.fs42, pointer: pointer, onTap: () => router.go('/')),
        ],
      ),
    );
    final nav = _Nav(router: router, gap: Space.s6);
    final tools = _Tools(router: router);

    final Widget row;
    if (width > headerWraps) {
      row = Row(
        children: [
          mark,
          const SizedBox(width: Space.s10),
          nav,
          const SizedBox(width: Space.s6),
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: tools),
          ),
        ],
      );
    } else {
      row = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              mark,
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: tools),
              ),
            ],
          ),
          const SizedBox(height: Space.s2),
          nav,
        ],
      );
    }

    final side = gutter(width);
    // The window's buttons sit in the corner, above the header's own rows.
    final padding = EdgeInsets.fromLTRB(
      max(side, macButtonsWidth),
      width > headerWraps ? 0 : Space.s3,
      max(side, buttonsWidth),
      width > headerWraps ? 0 : Space.s3,
    );
    final bar = AnimatedContainer(
      duration: _duration,
      curve: ease,
      height: width > headerWraps ? 72 : null,
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: raised ? Tone.surface1Glass : const Color(0x00000000),
        boxShadow: raised
            ? const [BoxShadow(color: Tone.edgeSide, offset: Offset(0, 1))]
            : const [],
      ),
      // Empty parts of the header move the window.
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          const Positioned.fill(child: WindowDrag()),
          Padding(padding: padding, child: row),
        ],
      ),
    );
    return Frosted(raised: raised, child: bar);
  }
}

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
        decoration: BoxDecoration(
          color: raised ? Tone.surface1Glass : const Color(0x00000000),
          boxShadow: raised
              ? const [BoxShadow(color: Tone.edgeSide, offset: Offset(0, 1))]
              : const [],
        ),
        child: ListenableBuilder(
          listenable: Listenable.merge([app.library, app.store, _unfinished]),
          builder: (context, _) => Row(
            children: [
              SizedBox(
                width: 40,
                height: 40,
                child: router.canGoBack ? BackArrow(onTap: router.back) : null,
              ),
              const SizedBox(width: Space.s2),
              Wordmark(size: TypeSize.fs28, pointer: pointer, onTap: () => router.go('/')),
              const SizedBox(width: Space.s6),
              if (search) ...[
                Expanded(child: SearchBox(router: router)),
                const SizedBox(width: Space.s2),
                FilterButton(
                  label: 'Filter',
                  keepRoom: true,
                  count: _chosenFilters(router),
                  onTap: () => _openFilters(context, router),
                ),
              ] else ...[
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: _Nav(router: router, gap: Space.s5),
                  ),
                ),
                _IconTap(icon: Icons.search, label: 'Search', onTap: () => router.go('/all')),
              ],
              const SizedBox(width: Space.s2),
              _IconTap(
                icon: router.path == '/downloads' ? Icons.download : Icons.download_outlined,
                label: 'Downloads',
                count: _unfinished.value,
                onTap: () => router.go('/downloads'),
              ),
              _IconTap(
                icon: router.path == '/settings' ? Icons.settings : Icons.settings_outlined,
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
// took the cursor out of the box as the page scrolled.
class Frosted extends StatelessWidget {
  const Frosted({super.key, required this.raised, required this.child});

  final bool raised;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: BackdropFilter(
      enabled: raised,
      filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
      child: child,
    ),
  );
}

// Back to the previous page: just the arrow, a little dimmer until the pointer is on it.
class BackArrow extends StatelessWidget {
  const BackArrow({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: 'Back',
    builder: (_, hover) => SizedBox(
      width: 40,
      height: 40,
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
const phoneNavHeight = 60.0;

// Home and a title page open with a picture, which runs up under a phone's bar and the status
// bar. The bar is see-through over it until the page scrolls on.
bool pictureOnTop(String path) => path == '/' || path.startsWith('/title/');

// The room a phone's bar takes at the top of the screen: the status bar and the bar, the same
// on every page.
double phoneBarSpace(BuildContext context) => MediaQuery.paddingOf(context).top + phoneBarHeight;

// How many filters the search has chosen, for the Filter button's count. The chip lit under
// the box isn't counted: it shows already.
int _chosenFilters(AppRouter router) {
  final rows = app.library.rows;
  if (rows == null) return 0;
  final place = ListPlace(router);
  final view = browse(place.kind, place.params, app.store, rows, app.library.version);
  return view.chosen - (place.kind == 'all' ? view.active['type']!.length : 0);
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
// The last search, which the Search tab comes back to.
Uri? _lastSearch;

// A page's own button, put in a phone's bar by the page's heading, such as Downloads' settings.
final phoneBarAction = ValueNotifier<Widget?>(null);

// What a phone's bar calls a page, so the page needs no heading of its own.
const _barNames = {
  '/list': 'My list',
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
  @override
  void initState() {
    super.initState();
    widget.router.addListener(onRoute);
    phoneBarAction.addListener(refresh);
    onRoute();
  }

  @override
  void dispose() {
    widget.router.removeListener(onRoute);
    phoneBarAction.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  // Each search is remembered as it changes, for the Search tab to come back to.
  void onRoute() {
    if (widget.router.path == '/all') _lastSearch = widget.router.here;
  }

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
          Expanded(child: SearchBox(router: router, phone: true)),
          const SizedBox(width: Space.s1),
          ListenableBuilder(
            listenable: Listenable.merge([app.library, app.store]),
            builder: (context, _) => _IconTap(
              icon: Icons.tune,
              label: 'Filter',
              count: _chosenFilters(router),
              onTap: () => _openFilters(context, router),
            ),
          ),
          const WindowButtons(),
        ],
      );
    } else if (path == '/') {
      row = Row(
        children: [
          Wordmark(size: TypeSize.fs21, pointer: widget.pointer, onTap: () => router.go('/')),
          const SizedBox(width: Space.s4),
          Expanded(child: _ChipRow(type: null, onPick: pick)),
          const WindowButtons(),
        ],
      );
    } else if (pictureOnTop(path)) {
      row = Row(
        children: [
          over
              ? _RoundBack(onTap: router.back)
              : _IconTap(icon: Icons.arrow_back, label: 'Back', onTap: router.back),
          const Spacer(),
          const WindowButtons(),
        ],
      );
    } else {
      final name = _barNames[path];
      final action = phoneBarAction.value;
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
          if (action != null) ...[
            const SizedBox(width: Space.s2),
            action,
            const SizedBox(width: Space.s2),
          ],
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
          : BoxDecoration(color: widget.raised ? Tone.surface1Glass : Tone.screen),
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
  Widget build(BuildContext context) => SizedBox(
    height: touchTarget,
    child: _ChipRow(
      type: router.here.queryParameters['type'],
      onPick: (type) => pickType(router, type),
    ),
  );
}

// The three chips, scrolling sideways when large text needs more room than there is. The lit
// one is brought into view.
class _ChipRow extends StatefulWidget {
  const _ChipRow({required this.type, required this.onPick});

  // The type chosen, whose chip is lit.
  final String? type;
  final ValueChanged<String> onPick;

  @override
  State<_ChipRow> createState() => _ChipRowState();
}

class _ChipRowState extends State<_ChipRow> {
  final lit = GlobalKey();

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

  @override
  Widget build(BuildContext context) => ListView(
    scrollDirection: Axis.horizontal,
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

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (context, _) => Semantics(
      selected: current,
      child: Container(
        height: 34,
        // Tighter on a small phone, so all three fit beside the wordmark.
        padding: EdgeInsets.symmetric(
          horizontal: MediaQuery.sizeOf(context).width < 380 ? Space.s3 : Space.s4,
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
        ),
      ),
    ),
  );
}

// Below this width the header's row has no room for the country as well; it's in Settings.
const countryInHeaderFrom = 900.0;

// Country, search, the filter menu, then Downloads and Settings as icons.
class _Tools extends StatelessWidget {
  const _Tools({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.library, app.store, _unfinished]),
    builder: (context, _) {
      final place = ListPlace(router);
      final rows = app.library.rows;
      final view = rows == null
          ? null
          : browse(place.kind, place.params, app.store, rows, app.library.version);
      final width = MediaQuery.sizeOf(context).width;
      final codes = app.catalogue.regions;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (width >= countryInHeaderFrom) ...[
            Dropdown(
              label: 'Country',
              single: true,
              searchable: true,
              floating: true,
              noun: 'countries',
              fieldHeight: 40,
              fieldMaxWidth: 160,
              options: [for (final c in codes) Option(c, regionName(c), -1)],
              chosen: [app.store.region],
              onToggle: (code) {
                app.store.setRegion(code);
                app.library.rank(code);
              },
            ),
            const SizedBox(width: Space.s2),
          ],
          Flexible(
            child: SizedBox(
              width: (width * 0.36).clamp(0, 300),
              child: SearchBox(router: router),
            ),
          ),
          const SizedBox(width: Space.s2),
          FilterButton(
            label: 'Filter',
            keepRoom: true,
            count: view?.chosen ?? 0,
            onTap: () {
              app.library.load(app.store.region);
              showFilters(context, router);
            },
          ),
          const SizedBox(width: Space.s3),
          _IconTap(
            icon: router.path == '/downloads' ? Icons.download : Icons.download_outlined,
            label: 'Downloads',
            count: _unfinished.value,
            onTap: () => router.go('/downloads'),
          ),
          _IconTap(
            icon: router.path == '/settings' ? Icons.settings : Icons.settings_outlined,
            label: 'Settings',
            onTap: () => router.go('/settings'),
          ),
        ],
      );
    },
  );
}

// Two groups, so when one line isn't enough the second deck is My list and Add-ons together.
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
    children: [group(links.take(5)), group(links.skip(5))],
  );
}

class _NavLink extends StatelessWidget {
  const _NavLink({required this.label, required this.current, required this.onTap});

  final String label;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => Semantics(
      link: true,
      selected: current,
      child: CustomPaint(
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
      ),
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
bool _searchHadFocus = false;
// A search typed but not yet looked for, waiting for a pause in the typing.
Timer? _searchWait;
const searchPause = Duration(milliseconds: 150);

// Whether someone is typing a search, so nothing swaps the page out from under them.
bool get typingSearch => _searchFocus.hasFocus || (_searchWait?.isActive ?? false);

// The device's recent searches; a box shown on its own (in a test) keeps its own.
final _ownSearches = RecentSearches();
RecentSearches get _searches {
  try {
    return app.searches;
  } on Error {
    return _ownSearches;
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

  void showPanel() {
    final want =
        focus.hasFocus && (shownRecent.isNotEmpty || matches.isNotEmpty || genresFound.isNotEmpty);
    if (want && !panel.isShowing) panel.show();
    if (!want && panel.isShowing) panel.hide();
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
      final found = search(q, '', rows);
      final tiers = {for (final m in found.take(400)) m: searchTier(m, q)};
      matches =
          (tiers.keys.toList()..sort((a, b) {
                final t = tiers[a]!.compareTo(tiers[b]!);
                return t != 0 ? t : a.rank.compareTo(b.rank);
              }))
              .take(5)
              .toList();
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
    _searchWait?.cancel();
    focus.unfocus();
    widget.router.go(data.hrefOf(m));
  }

  void openGenre(String slug) {
    _searchWait?.cancel();
    focus.unfocus();
    widget.router.go('/all?genre=$slug');
  }

  void again(String words) {
    text.value = TextEditingValue(
      text: words,
      selection: TextSelection.collapsed(offset: words.length),
    );
    _searchWait?.cancel();
    look(words, widget.router);
    suggest(words);
  }

  void refresh() {
    if (mounted) setState(showPanel);
  }

  @override
  void initState() {
    super.initState();
    focus.addListener(refresh);
    _searches.addListener(refresh);
    widget.router.addListener(follow);
    follow();
    if (_searchHadFocus) {
      _searchHadFocus = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => ask());
    }
    if (!widget.phone) return;
    text.addListener(refresh);
    _searchAsked.addListener(ask);
    // Only the Search tab opening an empty search brings the keyboard up; coming back to
    // results leaves it down.
    if (_focusWhenShown) {
      _focusWhenShown = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => ask());
    }
  }

  void ask() {
    if (mounted) focus.requestFocus();
  }

  void clear() {
    text.clear();
    _searchWait?.cancel();
    look('', widget.router);
    focus.requestFocus();
  }

  // The box shows what the address says, so going back shows the earlier search. Not while a
  // search is waiting to be looked for: the address hasn't caught up with the box yet.
  void follow() {
    if (_searchWait?.isActive ?? false) return;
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
    _searchWait?.cancel();
    final router = widget.router;
    final from = router.here;
    _searchWait = Timer(searchPause, () {
      if (router.here == from) look(value, router);
      suggest(value);
    });
    if (value.trim().isEmpty) suggest('');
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
    focus.removeListener(refresh);
    _searches.removeListener(refresh);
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
      child: Align(
        alignment: Alignment.topLeft,
        child: _Suggestions(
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
    child: CompositedTransformTarget(link: link, child: box(context)),
  );

  Widget box(BuildContext context) {
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    return MouseRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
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
                padding: EdgeInsets.only(left: 37, right: widget.phone ? 40 : Space.s3),
                child: ArrowsLeave(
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
              if (widget.phone && text.text.isNotEmpty)
                Positioned(
                  right: 0,
                  child: Tap(
                    onTap: clear,
                    label: 'Clear search',
                    builder: (_, hover) => SizedBox(
                      width: 40,
                      height: 38,
                      child: Icon(Icons.close, size: 20, color: hover ? Tone.print : Tone.silver),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// The panel under the search box: recent searches, or titles and genres the words match.
class _Suggestions extends StatelessWidget {
  const _Suggestions({
    required this.recent,
    required this.titles,
    required this.genres,
    required this.onRecent,
    required this.onForget,
    required this.onClear,
    required this.onTitle,
    required this.onGenre,
  });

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
    Widget row({
      required Widget lead,
      required String text,
      String? note,
      required VoidCallback onTap,
      Widget? end,
    }) => Tap(
      onTap: onTap,
      ring: 0,
      label: text,
      builder: (_, hover) => Container(
        color: hover ? Tone.controlHover : null,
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
