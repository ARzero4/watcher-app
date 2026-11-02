// The site's header (src/components/Header.jsx).
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart'
    show Icon, Icons, InputBorder, InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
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
  ('/downloads', 'Downloads'),
  ('/about', 'About'),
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
    return (width > phoneWidth ? 134 : 176);
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final phone = width <= phoneWidth;
    final mark = Padding(
      padding: const EdgeInsets.only(right: Space.s4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // A phone has its own Back; a computer gets one here once there's somewhere to go.
          if (!phone && router.canGoBack) ...[
            BackArrow(onTap: router.back),
            const SizedBox(width: Space.s2),
          ],
          Wordmark(
            size: phone ? TypeSize.fs28 : TypeSize.fs42,
            pointer: pointer,
            onTap: () => router.go('/'),
          ),
        ],
      ),
    );
    final nav = _Nav(router: router, gap: phone ? (width <= 400 ? Space.s3 : Space.s5) : Space.s6);
    final tools = _Tools(router: router, phone: phone);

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
    } else if (!phone) {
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
    } else {
      row = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          mark,
          const SizedBox(height: Space.s2),
          nav,
          const SizedBox(height: Space.s2),
          tools,
        ],
      );
    }

    final side = gutter(width);
    // The window's buttons sit in the corner, above a phone-width header's own rows.
    final padding = EdgeInsets.fromLTRB(
      max(side, macButtonsWidth),
      width > headerWraps ? 0 : Space.s3,
      phone ? side : max(side, buttonsWidth),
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

// Country, search and the filter menu.
class _Tools extends StatelessWidget {
  const _Tools({required this.router, required this.phone});

  final AppRouter router;
  final bool phone;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([app.library, app.store]),
    builder: (context, _) {
      final place = ListPlace(router);
      final rows = app.library.rows;
      final view = rows == null
          ? null
          : browse(place.kind, place.params, app.store, rows, app.library.version);
      final width = MediaQuery.sizeOf(context).width;
      final codes = app.catalogue.regions;
      return Row(
        mainAxisSize: phone ? MainAxisSize.max : MainAxisSize.min,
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
            fit: phone ? FlexFit.tight : FlexFit.loose,
            child: SizedBox(
              width: phone ? null : (width * 0.36).clamp(0, 300),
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
  const _Search({required this.router});

  final AppRouter router;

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
                padding: const EdgeInsets.only(left: 37, right: Space.s3),
                child: TextField(
                  controller: text,
                  onChanged: onInput,
                  focusNode: focus,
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
