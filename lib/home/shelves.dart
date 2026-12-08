// Moving shelves under a heading, on Home and the list pages. The trails sit under everything,
// so neighbouring bands meet behind the page. Give it a new key when the page's kind or country
// changes: the shelves share one `seen` set, so a title never shows on two at once.
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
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
  // By shelf: its trail, its way of moving and its place on the page. A shelf keeps its own as
  // others come and go above it (Home's own shelves arriving once the catalogue is read), so it
  // never turns round or draws into another's trail.
  final trails = <String, Trail>{};
  final directions = <String, int>{};
  final keys = <String, GlobalKey>{};
  // Told whenever a part above or among the shelves changes height, for the trails to follow.
  final moved = ValueNotifier<int>(0);

  static String idOf(data.Shelf s) => s.id ?? s.href ?? s.title;

  // Each new shelf moves against the one above it, or the one below if it's the first.
  void place(List<String> ids) {
    for (final (i, id) in ids.indexed) {
      if (directions.containsKey(id)) continue;
      final above = i > 0 ? directions[ids[i - 1]] : null;
      final below = i + 1 < ids.length ? directions[ids[i + 1]] : null;
      directions[id] = -(above ?? below ?? -1);
    }
    for (final id in [...trails.keys]) {
      if (!ids.contains(id)) {
        trails.remove(id)!.dispose();
        keys.remove(id);
      }
    }
    for (final id in ids) {
      trails.putIfAbsent(id, Trail.new);
      keys.putIfAbsent(id, GlobalKey.new);
    }
  }

  @override
  void dispose() {
    for (final t in trails.values) {
      t.dispose();
    }
    moved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ids = [for (final s in widget.shelves) idOf(s)];
    place(ids);
    // A phone's pages, the same as Home's own spacing (phone held sideways too).
    final gap = phoneLayout(MediaQuery.sizeOf(context)) ? Space.s6 : Space.s24;
    // Its own layer, so scrolling the page moves it rather than drawing it all again.
    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _Trails(trails: [for (final id in ids) (trails[id]!, keys[id]!)], moved: moved),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Sized(
                moved: moved,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [widget.head, ...widget.between],
                ),
              ),
              for (final (i, s) in widget.shelves.indexed) ...[
                if (i > 0) SizedBox(height: gap),
                _Sized(
                  key: keys[ids[i]],
                  moved: moved,
                  child: Conveyor(
                    key: ValueKey(ids[i]),
                    shelf: s,
                    seen: seen,
                    hide: widget.hide,
                    direction: directions[ids[i]]!,
                    trail: trails[ids[i]]!,
                    onOpen: (m) => widget.router.go(data.hrefOf(m)),
                    onHead: s.href == null ? null : () => widget.router.go(s.href!),
                  ),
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

// Each trail behind its own shelf, wherever that shelf is laid out: a heading on two lines or a
// shelf with nothing to show moves the ones below, and their trails with them.
class _Trails extends StatefulWidget {
  const _Trails({required this.trails, required this.moved});

  final List<(Trail, GlobalKey)> trails;
  final ValueNotifier<int> moved;

  @override
  State<_Trails> createState() => _TrailsState();
}

class _TrailsState extends State<_Trails> {
  // Each shelf's top and height, below the stack's top.
  var places = <(double, double)>[];

  @override
  void initState() {
    super.initState();
    widget.moved.addListener(measure);
  }

  @override
  void dispose() {
    widget.moved.removeListener(measure);
    super.dispose();
  }

  void measure() {
    if (!mounted) return;
    final stack = context.findRenderObject();
    if (stack is! RenderBox || !stack.attached) return;
    final now = <(double, double)>[];
    for (final (_, key) in widget.trails) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) {
        now.add((0, 0));
        continue;
      }
      now.add((box.localToGlobal(Offset.zero, ancestor: stack).dy, box.size.height));
    }
    if (!listEquals(now, places)) setState(() => places = now);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => measure());
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final (i, (t, _)) in widget.trails.indexed)
              if (i < places.length && places[i].$2 > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  top: places[i].$1 - places[i].$2 * 0.8,
                  height: places[i].$2 * 2.6,
                  child: RepaintBoundary(child: TrailView(trail: t)),
                ),
          ],
        ),
      ),
    );
  }
}

// Says when its child's height changes, after the frame it was laid out in.
class _Sized extends SingleChildRenderObjectWidget {
  const _Sized({super.key, required this.moved, super.child});

  final ValueNotifier<int> moved;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSized(moved);

  @override
  void updateRenderObject(BuildContext context, _RenderSized renderObject) =>
      renderObject.moved = moved;
}

class _RenderSized extends RenderProxyBox {
  _RenderSized(this.moved);

  ValueNotifier<int> moved;
  double? last;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == last) return;
    last = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) => moved.value++);
  }
}
