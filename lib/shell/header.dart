// The site's header (src/components/Header.jsx).
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart'
    show Icon, Icons, InputBorder, InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../app.dart';
import '../browse/dropdown.dart';
import '../browse/filter_sheet.dart';
import '../data/filters.dart';
import '../data/library.dart';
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
  static double heightFor(double width) {
    if (width > headerWraps) return 72;
    return (width > phoneWidth ? 134 : phoneBarHeight);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final phone = width <= phoneWidth;
    // A phone keeps one slim bar up here; its places are in the bar along the bottom.
    if (phone) return _PhoneBar(router: router, raised: raised, pointer: pointer);
    final mark = Padding(
      padding: const EdgeInsets.only(right: Space.s4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A computer gets a Back arrow once there's somewhere to go.
          if (router.canGoBack) ...[
            BackArrow(onTap: router.back),
            const SizedBox(width: Space.s2),
          ],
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
    if (!raised) return bar;
    return ClipRect(
      child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12), child: bar),
    );
  }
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

// The room a phone's bar takes at the top of the screen: the status bar, the bar, and on the
// search page the chips' row under the box.
double phoneBarSpace(BuildContext context, [String path = '']) =>
    MediaQuery.paddingOf(context).top + phoneBarHeight + (path == '/all' ? touchTarget : 0);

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

  // From Home a chip opens search with that type chosen. On the search page it swaps the type
  // in place, and the lit one takes it off again.
  void pick(String type) {
    final router = widget.router;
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
          Expanded(child: _Search(router: router, phone: true)),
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
          if (search)
            Padding(
              padding: EdgeInsets.only(left: left),
              child: SizedBox(
                height: touchTarget,
                child: _ChipRow(type: router.here.queryParameters['type'], onPick: pick),
              ),
            ),
        ],
      ),
    );
    // Over the page, the bar frosts what's beneath it, as the computer's header does.
    if (!widget.raised) return bar;
    return ClipRect(
      child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12), child: bar),
    );
  }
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
          Flexible(
            child: SizedBox(
              width: (width * 0.36).clamp(0, 300),
              child: _Search(router: router),
            ),
          ),
          const SizedBox(width: Space.s2),
          FilterButton(
            label: 'Filter',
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

class _Search extends StatefulWidget {
  const _Search({required this.router, this.phone = false});

  final AppRouter router;
  // A phone's box has a clear button, and its keyboard's Search key puts the keyboard away.
  final bool phone;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final focus = FocusNode();
  final text = TextEditingController();
  bool hover = false;

  @override
  void initState() {
    super.initState();
    focus.addListener(() => setState(() {}));
    widget.router.addListener(follow);
    follow();
    if (!widget.phone) return;
    text.addListener(() => setState(() {}));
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
    onInput('');
    focus.requestFocus();
  }

  // The box shows what the address says, so going back shows the earlier search.
  void follow() {
    final q = ListPlace(widget.router).params['q'] ?? '';
    if (q != text.text.trim()) text.text = q;
  }

  // Keeps whatever filters and sort are already chosen. Refining a list replaces its history
  // entry rather than stacking them.
  void onInput(String value) {
    final place = ListPlace(widget.router);
    final q = value.trim();
    final next = {...place.params};
    if (q.isEmpty) {
      next.remove('q');
    } else {
      next['q'] = q;
    }
    widget.router.go(
      Uri(path: '/${place.kind}', queryParameters: next.isEmpty ? null : next).toString(),
      replace: place.listing,
    );
  }

  @override
  void dispose() {
    widget.router.removeListener(follow);
    _searchAsked.removeListener(ask);
    focus.dispose();
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
