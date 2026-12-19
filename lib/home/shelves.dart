// Moving shelves under a heading, on Home and the list pages: a sliver, each shelf built only as
// it scrolls near the window. The trails sit under everything, drawn together by the list on one
// layer, so neighbouring bands meet behind the page. Give it a new key when the page's kind or
// country changes: the shelves share one `seen` set, so a title never shows on two at once.
import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../data/catalogue.dart' as data;
import '../design/stars.dart';
import '../design/tokens.dart';
import '../shell/router.dart';
import 'conveyor.dart';
import 'widgets.dart' show conveyorFoot, shelfAfter, shelfGap;

class MovingShelves extends StatefulWidget {
  const MovingShelves({
    super.key,
    required this.head,
    required this.shelves,
    required this.router,
    this.between = const [],
    this.hide,
    this.stars = false,
    this.bleed = false,
    this.end,
    this.keepHead = false,
  });

  // The head is kept, not let go as it scrolls well out of sight, so it comes back as it was
  // left: a title page's, with More info open, its episodes' place, the focus, and a download
  // still looking for a copy.
  final bool keepHead;

  // The space under the last shelf, when there are no stars there; the page's gap between
  // shelves (shelfGap) when null.
  final double? end;

  // The shelves run the window's whole width, their headings on its edge margin (Home's).
  final bool bleed;

  // Stars in the black under the last shelf (Home, a title page, Browse).
  final bool stars;

  // Titles kept off the shelves (marked Not for me).
  final bool Function(String slug)? hide;

  final Widget head;
  final List<data.Shelf> shelves;
  final AppRouter router;
  // What sits between the head and the shelves, such as Continue watching, each built as it
  // comes near the window. A [Trailed] one has a trail of its own, laid with the shelves'.
  final List<Widget> between;

  @override
  State<MovingShelves> createState() => _MovingShelvesState();
}

class _MovingShelvesState extends State<MovingShelves> {
  final seen = <String>{};
  // By shelf: its trail, its way of moving and its place on the page. A shelf keeps its own as
  // others come and go above it (Home's own shelves arriving once the catalogue is read), so it
  // never turns round or draws into another's trail.
  final trails = <String, Trail>{};
  final directions = <String, int>{};
  // Shelves with nothing to show (every title of theirs on a shelf above): no place on the page,
  // so the ones either side of them count as neighbours. A shelf not built yet counts as shown.
  final blank = <String>{};

  static String idOf(data.Shelf s) => s.id ?? s.href ?? s.title;
  // A still part's, apart from any shelf's.
  static String stillId(Trailed t) => 'still:${t.id}';

  // Every shelf shown moves against the one above it, whatever came, went or moved among them.
  // Of the two ways to alternate, the one that turns the fewest shelves already moving round
  // (on a tie, the one that keeps the topmost's way), so a shelf arriving between two others
  // turns as few as it can. The first ever moves right. [still] are the parts between the head
  // and the shelves with trails of their own; they don't move, so they come into none of it.
  void place(List<String> ids, List<String> still) {
    final shown = [
      for (final id in ids)
        if (!blank.contains(id)) id,
    ];
    int turns(int first) {
      var n = 0;
      for (final (i, id) in shown.indexed) {
        final had = directions[id];
        if (had != null && had != (i.isEven ? first : -first)) n++;
      }
      return n;
    }

    final known = shown.indexed.where((e) => directions.containsKey(e.$2)).firstOrNull;
    final keep = known == null
        ? 1
        : (known.$1.isEven ? directions[known.$2]! : -directions[known.$2]!);
    final first = turns(-keep) < turns(keep) ? -keep : keep;
    for (final (i, id) in shown.indexed) {
      directions[id] = i.isEven ? first : -first;
    }
    for (final id in ids) {
      directions.putIfAbsent(id, () => first);
    }
    final all = {...still, ...ids};
    for (final id in [...trails.keys]) {
      if (!all.contains(id)) trails.remove(id)!.dispose();
    }
    for (final id in all) {
      trails.putIfAbsent(id, Trail.new);
    }
  }

  @override
  void dispose() {
    for (final t in trails.values) {
      t.dispose();
    }
    super.dispose();
  }

  // The list's parts: the head (with what's between it and the shelves), each shelf, and the end
  // of the page.
  late List<String> ids;

  // The list's own key for each of its parts, by which a part keeps its state as others come and
  // go: the head, each part between it and the shelves, each shelf, and the end of the page.
  static const _headKey = '#head', _footKey = '#foot';
  static String betweenKey(Widget b, int i) => b is Trailed
      ? stillId(b)
      : switch (b.key) {
          ValueKey<String>(:final value) => '#between:$value',
          _ => '#between#$i',
        };

  late List<String> keys;

  int? indexOfKey(Key key) {
    if (key is! ValueKey<String>) return null;
    final at = keys.indexOf(key.value);
    return at < 0 ? null : at;
  }

  @override
  Widget build(BuildContext context) {
    ids = [for (final s in widget.shelves) idOf(s)];
    // Titles of shelves coming back as they were left are theirs before any shelf takes one.
    claimKept(widget.shelves, seen);
    final still = [
      for (final b in widget.between)
        if (b is Trailed) stillId(b),
    ];
    place(ids, still);
    final parts = widget.between;
    keys = [_headKey, for (final (i, b) in parts.indexed) betweenKey(b, i), ...ids, _footKey];
    // A phone's pages, the same as Home's own spacing (phone held sideways too). On a computer
    // or a TV, [shelfAfter] from the foot of a shelf's captions, two lines of title kept for
    // under every shelf, to the next heading: the same under every shelf whatever its titles.
    final size = MediaQuery.sizeOf(context);
    final gap = shelfGap(size);
    final between = phoneLayout(size) ? gap : shelfAfter - conveyorFoot;
    // Each part on its own layer, so the trails moving under them draw none of them again; built
    // only as it comes near the window.
    Widget part(Widget b) => RepaintBoundary(
      child: b is Trailed
          ? _TrailSlot(trail: trails[stillId(b)], child: b.builder(trails[stillId(b)]))
          : b,
    );
    Widget shelf(int i) {
      final s = widget.shelves[i];
      final id = ids[i];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Between shelves shown: none above the first, nor for one with nothing.
          if (!blank.contains(id) && ids.take(i).any((id) => !blank.contains(id)))
            SizedBox(height: between),
          _TrailSlot(
            trail: trails[id],
            child: RepaintBoundary(
              child: Conveyor(
                key: ValueKey(id),
                shelf: s,
                seen: seen,
                hide: widget.hide,
                direction: directions[id]!,
                trail: trails[id]!,
                bleed: widget.bleed,
                onShown: (on) {
                  if (!mounted || on != blank.contains(id)) return;
                  setState(() => on ? blank.remove(id) : blank.add(id));
                },
                onOpen: (m) => widget.router.go(data.hrefOf(m)),
                onHead: s.href == null ? null : () => widget.router.go(s.href!),
              ),
            ),
          ),
        ],
      );
    }

    // Under the last shelf: the end of the page, with a few stars in its black (less of it on a
    // phone).
    Widget foot() => widget.stars
        ? SizedBox(
            height: max(
              gap,
              nearStars(size)
                  ? (size.height * 0.22).clamp(120.0, 200.0)
                  : (size.height * 0.3).clamp(160.0, 320.0),
            ),
            width: double.infinity,
            child: const StarField(),
          )
        : SizedBox(height: widget.end ?? gap);
    return _ShelfList(
      delegate: SliverChildBuilderDelegate(
        (context, i) {
          final key = ValueKey(keys[i]);
          if (i == 0) {
            final head = RepaintBoundary(child: widget.head);
            return KeyedSubtree(
              key: key,
              child: widget.keepHead ? _Kept(child: head) : head,
            );
          }
          if (i <= parts.length) return KeyedSubtree(key: key, child: part(parts[i - 1]));
          if (i == keys.length - 1) return KeyedSubtree(key: key, child: foot());
          return KeyedSubtree(key: key, child: shelf(i - 1 - parts.length));
        },
        childCount: keys.length,
        findChildIndexCallback: indexOfKey,
        // The parts wrap their own layers (above); the list's own would hold the trails' slots.
        addRepaintBoundaries: false,
        // Only a kept head asks to be kept ([keepHead]); nothing else is.
        addAutomaticKeepAlives: widget.keepHead,
      ),
    );
  }
}

// Asks the list to keep its child when it's out of sight.
class _Kept extends StatefulWidget {
  const _Kept({required this.child});

  final Widget child;

  @override
  State<_Kept> createState() => _KeptState();
}

class _KeptState extends State<_Kept> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

// A part between the head and the shelves with a trail of its own, as a shelf has (Continue
// watching, a still row): [builder] is given the trail to draw (StillTrail), which MovingShelves
// lays under the page where the part is, with the shelves' trails.
class Trailed extends StatelessWidget {
  const Trailed({super.key, required this.id, required this.builder});

  final String id;
  final Widget Function(Trail? trail) builder;

  // Outside MovingShelves it has nowhere to show a trail.
  @override
  Widget build(BuildContext context) => builder(null);
}

// Where a trail lies: behind its child, from [trailAbove] of the child's height above it,
// [trailTall] of it high (0.8 above to 1.8 below; less on a phone or a TV), across the list's
// whole width and [Trail.pad] past each side. The shelves' list draws it.
class _TrailSlot extends SingleChildRenderObjectWidget {
  const _TrailSlot({required this.trail, super.child});

  final Trail? trail;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTrailSlot(trail);

  @override
  void updateRenderObject(BuildContext context, _RenderTrailSlot renderObject) =>
      renderObject.trail = trail;
}

// Something drawn under everything the shelves' list holds, its trails too, where it's laid out
// (Home's glow behind the top of the page), on a layer of its own. Outside the list, drawn where
// it is as usual.
class UnderShelves extends StatelessWidget {
  const UnderShelves({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => _Under(child: RepaintBoundary(child: child));
}

class _Under extends SingleChildRenderObjectWidget {
  const _Under({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderUnder();
}

// Finds the shelves' list above it, and tells it it's there (and when it's laid out again, so the
// list draws it in its new place).
mixin _InList on RenderObject {
  _RenderShelfList? host;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    for (RenderObject? p = parent; p != null; p = p.parent) {
      if (p is _RenderShelfList) {
        host = p.._add(this);
        break;
      }
    }
  }

  @override
  void detach() {
    host?._remove(this);
    host = null;
    super.detach();
  }
}

class _RenderTrailSlot extends RenderProxyBox with _InList {
  _RenderTrailSlot(Trail? trail) : _trail = trail;

  Trail? _trail;
  Trail? get trail => _trail;
  set trail(Trail? value) {
    if (identical(value, _trail)) return;
    final h = host;
    h?._remove(this);
    _trail = value;
    h?._add(this);
    h?.markNeedsPaint();
  }

  @override
  void performLayout() {
    super.performLayout();
    host?.markNeedsPaint();
  }
}

class _RenderUnder extends RenderProxyBox with _InList {
  @override
  void performLayout() {
    super.performLayout();
    host?.markNeedsPaint();
  }

  // The list draws it, first of all.
  @override
  void paint(PaintingContext context, Offset offset) {
    if (host == null) super.paint(context, offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => false;
}

class _ShelfList extends SliverMultiBoxAdaptorWidget {
  const _ShelfList({required super.delegate});

  @override
  SliverMultiBoxAdaptorElement createElement() =>
      SliverMultiBoxAdaptorElement(this, replaceMovedChildren: true);

  @override
  RenderSliverMultiBoxAdaptor createRenderObject(BuildContext context) =>
      _RenderShelfList(childManager: context as SliverMultiBoxAdaptorElement);
}

// The shelves' list: under its parts, what's to go under them (UnderShelves), then every shelf's
// trail, all on the list's own layer; then the parts, each on its own. A trail sliding draws this
// layer again, a few pictures, and nothing of the parts.
class _RenderShelfList extends RenderSliverList {
  _RenderShelfList({required super.childManager});

  final _unders = <_RenderUnder>[];
  final _slots = <_RenderTrailSlot>[];

  @override
  bool get isRepaintBoundary => true;

  void _add(_InList r) {
    if (r is _RenderUnder) _unders.add(r);
    if (r is _RenderTrailSlot) {
      _slots.add(r);
      r.trail?.addListener(markNeedsPaint);
      r.trail?.shift.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  void _remove(_InList r) {
    if (r is _RenderUnder) _unders.remove(r);
    if (r is _RenderTrailSlot && _slots.remove(r)) {
      r.trail?.removeListener(markNeedsPaint);
      r.trail?.shift.removeListener(markNeedsPaint);
    }
    if (attached) markNeedsPaint();
  }

  // Where [r] is in the list's own space, or null while it isn't laid out there.
  Offset? _at(RenderBox r) {
    if (!r.attached || !r.hasSize) return null;
    for (RenderObject? p = r; p != this; p = p.parent) {
      if (p == null || (p is RenderBox && !p.hasSize)) return null;
      if (p.parentData case SliverMultiBoxAdaptorParentData(layoutOffset: null)) return null;
    }
    return MatrixUtils.getAsTranslation(r.getTransformTo(this));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (firstChild != null && geometry!.visible) {
      for (final u in _unders) {
        final at = _at(u);
        final child = u.child;
        if (at != null && child != null) context.paintChild(child, offset + at);
      }
      _paintTrails(context.canvas, offset);
    }
    super.paint(context, offset);
  }

  void _paintTrails(Canvas canvas, Offset offset) {
    final width = constraints.crossAxisExtent;
    final paint = Paint()..filterQuality = FilterQuality.low;
    final toScreen = getTransformTo(null);
    final placed = <(double, Trail, Rect)>[];
    for (final slot in _slots) {
      final trail = slot.trail;
      final at = _at(slot);
      if (trail == null || trail.gone || at == null) continue;
      final h = slot.size.height;
      if (h <= 0) continue;
      final band = Rect.fromLTWH(
        -trail.pad + trail.shift.value,
        at.dy - h * trailAbove,
        width + 2 * trail.pad,
        h * trailTall,
      );
      trail.laid = MatrixUtils.transformRect(toScreen, band.shift(offset));
      placed.add((at.dy, trail, band));
    }
    // Top to bottom, as they were always laid.
    placed.sort((a, b) => a.$1.compareTo(b.$1));
    // Only what reaches the part of the list on screen.
    final shown = Rect.fromLTWH(0, 0, width, geometry!.paintExtent);
    for (final (_, trail, band) in placed) {
      final image = trail.shown;
      if (image == null || !band.overlaps(shown)) continue;
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        band.shift(offset),
        paint,
      );
    }
  }
}
