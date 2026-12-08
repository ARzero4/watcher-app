// Moving the focus with arrows, from a keyboard, a remote or a controller, anywhere in the app:
// Flutter's own move, told to the controller (a tick, or a bump at an edge), with two additions.
// From the pages as a whole (nothing on them chosen yet) the first press goes to the first thing
// on them, rather than somewhere in the middle. And Up or Down with nothing that way scrolls the
// page instead, so a page with little or nothing to choose (the year in review) still reads to
// its end with a remote.
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'controller.dart';

// Around the whole app, under its navigator: the arrows' moves (FocusMoves), and a controller's
// B as Escape, so a dialog, a sheet or a poster's options close with it. The pages take B as Back
// before it gets here, and the player has its own.
class MovesScope extends StatelessWidget {
  const MovesScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Actions(
    actions: {DirectionalFocusIntent: FocusMoves()},
    child: Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.gameButtonB): DismissIntent()},
      child: child,
    ),
  );
}

// Set by the pages while they show: scrolls them a step that way, and says whether they moved.
bool Function(TraversalDirection way)? scrollInstead;

class FocusMoves extends Action<DirectionalFocusIntent> {
  @override
  void invoke(DirectionalFocusIntent intent) {
    final node = FocusManager.instance.primaryFocus;
    if (node == null) return;
    var moved = holdsChoices(node) ? node.nextFocus() : node.focusInDirection(intent.direction);
    final way = intent.direction;
    if (!moved && (way == TraversalDirection.up || way == TraversalDirection.down)) {
      moved = scrollInstead?.call(way) ?? false;
    }
    Controllers.shared.moved(moved);
  }
}

// A focus that is a whole area with things to choose inside it, rather than one of them.
bool holdsChoices(FocusNode node) =>
    node is! FocusScopeNode &&
    node.traversalDescendants.any((n) => n is! FocusScopeNode && n.canRequestFocus);

// The thing to choose nearest [anchor] (in the window), among those wholly inside [area]: where
// the focus goes after the page jumped (a page down, back to the top, the right stick). Rows
// count three times as much as columns, so it stays on the same line of the screen.
FocusNode? nearestIn(
  FocusScopeNode scope,
  Rect area,
  Offset anchor, {
  bool Function(FocusNode node)? skip,
}) {
  FocusNode? best;
  var score = double.infinity;
  for (final n in scope.traversalDescendants) {
    if (n is FocusScopeNode || !n.canRequestFocus || n.context == null) continue;
    if (skip?.call(n) ?? false) continue;
    final r = n.rect;
    if (r.isEmpty || r.top < area.top - 1 || r.bottom > area.bottom + 1) continue;
    final s = (r.center.dy - anchor.dy).abs() * 3 + (r.center.dx - anchor.dx).abs();
    if (s < score) {
      score = s;
      best = n;
    }
  }
  return best;
}
