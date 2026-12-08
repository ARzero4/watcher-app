// Moving shelves under a heading, on Home and the list pages. The trails sit under everything,
// so neighbouring bands meet behind the page. Give it a new key when the page's kind or country
// changes: the shelves share one `seen` set, so a title never shows on two at once.
import 'package:material_ui/material_ui.dart';

import '../data/catalogue.dart' as data;
import '../design/tokens.dart';
import '../shell/router.dart';
import 'conveyor.dart';

class MovingShelves extends StatefulWidget {
  const MovingShelves({
    super.key,
    required this.head,
    required this.shelves,
    required this.router,
    this.between = const [],
    this.hide,
  });

  // Titles kept off the shelves (a thumbs down).
  final bool Function(String slug)? hide;

  final Widget head;
  final List<data.Shelf> shelves;
  final AppRouter router;
  // What sits between the head and the shelves, such as Continue watching.
  final List<Widget> between;

  @override
  State<MovingShelves> createState() => _MovingShelvesState();
}

class _MovingShelvesState extends State<MovingShelves> {
  final seen = <String>{};
  final trails = <Trail>[];
  final startKey = GlobalKey();

  @override
  void dispose() {
    for (final t in trails) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    while (trails.length < widget.shelves.length) {
      trails.add(Trail());
    }
    final gap = width <= phoneWidth ? Space.s8 : Space.s24;
    final w = cardWidth(width);
    final text = textScaleOf(context);
    final shelfHeight = shelfHeadHeight(width, text) + conveyorHeight(w, text);
    // Its own layer, so scrolling the page moves it rather than drawing it all again.
    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _Trails(trails: trails, shelfHeight: shelfHeight, gap: gap, startKey: startKey),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              KeyedSubtree(
                key: startKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [widget.head, ...widget.between],
                ),
              ),
              for (final (i, s) in widget.shelves.indexed) ...[
                if (i > 0) SizedBox(height: gap),
                Conveyor(
                  key: ValueKey(s.id ?? s.href ?? s.title),
                  shelf: s,
                  seen: seen,
                  hide: widget.hide,
                  direction: i.isOdd ? -1 : 1,
                  trail: trails[i],
                  onOpen: (m) => widget.router.go(data.hrefOf(m)),
                  onHead: s.href == null ? null : () => widget.router.go(s.href!),
                ),
              ],
              SizedBox(height: gap),
            ],
          ),
        ],
      ),
    );
  }
}

class _Trails extends StatefulWidget {
  const _Trails({
    required this.trails,
    required this.shelfHeight,
    required this.gap,
    required this.startKey,
  });

  final List<Trail> trails;
  final double shelfHeight, gap;
  final GlobalKey startKey;

  @override
  State<_Trails> createState() => _TrailsState();
}

class _TrailsState extends State<_Trails> {
  double start = 0;

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final height = widget.startKey.currentContext?.size?.height ?? 0;
      if (mounted && height != start) setState(() => start = height);
    });
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final (i, t) in widget.trails.indexed)
              Positioned(
                left: 0,
                right: 0,
                top: start + i * (widget.shelfHeight + widget.gap) - widget.shelfHeight * 0.8,
                height: widget.shelfHeight * 2.6,
                child: RepaintBoundary(child: TrailView(trail: t)),
              ),
          ],
        ),
      ),
    );
  }
}
