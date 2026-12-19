// Anything pressable: mouse, keyboard and the focus ring the site draws with :focus-visible.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, KeyUpEvent, LogicalKeyboardKey, SystemChannels;
import 'package:flutter/widgets.dart';

import '../android/host.dart';

import 'display_size.dart';
import 'tokens.dart';

// Touch: nothing hovers, so hover styling never shows and nothing waits for a pointer to rest.
// Phones and tablets until a mouse moves (a tablet or a Chromebook with one plugged in); a
// desktop while its touch screen is in use, until the mouse moves. A TV never: it's a remote.
final touchDevice = ValueNotifier<bool>(Platform.isAndroid);
// Phones make every target at least 48 points, as Android and iOS ask; so does a computer while
// its touch screen is in use (a touch laptop's fingers are no smaller). Something sized by it
// is built again as touch comes and goes by depending on it through [touchOf].
bool get bigTargets => _bigTargets || (onComputer && touchDevice.value);
set bigTargets(bool on) => _bigTargets = on;
bool _bigTargets = Platform.isAndroid;
const touchTarget = 48.0;

// One height for the controls that stand side by side in a row (chips, dropdown fields, buttons
// such as Select, and the List and Posters switch), so their tops and bottoms line up: 44, 48 on
// a TV, seen from across the room, and 40 drawn on a phone or tablet, in a finger's 48
// (MinTarget).
double get controlHeight => onTv
    ? 48
    : handheld
    ? 40
    : 44;

bool get isTouch => touchDevice.value;

// The touch switch, for widgets that should change with it.
bool touchOf(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<TouchScope>()?.notifier?.value ?? isTouch;

class TouchScope extends InheritedNotifier<ValueNotifier<bool>> {
  TouchScope({super.key, required super.child}) : super(notifier: touchDevice);
}

// Wraps the app: a touch on a screen turns touch on, and the mouse turns it off (anywhere but a
// TV, whose remote may come as a pointer).
class TouchWatch extends StatelessWidget {
  const TouchWatch({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (e) {
      if (e.kind == PointerDeviceKind.touch) touchDevice.value = true;
    },
    onPointerHover: (e) {
      if (e.kind == PointerDeviceKind.mouse && !onTv) {
        touchDevice.value = false;
      }
    },
    child: TouchScope(child: child),
  );
}

// Whether the keyboard is typing into a text box, whose own keys come before any shortcut.
// The box's focus sits inside its EditableText, so that's looked for above it too.
// What pressing a thing is called in text: Tap on a phone or tablet, Select on a computer or TV.
String get pressWord => handheld ? 'Tap' : 'Select';

bool typingInBox() {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused?.widget is EditableText ||
      focused?.findAncestorWidgetOfExactType<EditableText>() != null;
}

// Something already pressable by pointer, made reachable with the keyboard, a remote or a
// controller too, with the same focus ring, and its size left exactly as drawn.
class KeyTap extends StatefulWidget {
  const KeyTap({super.key, required this.onTap, required this.child, this.ring = 2});

  final VoidCallback? onTap;
  final Widget child;
  final double ring;

  @override
  State<KeyTap> createState() => _KeyTapState();
}

class _KeyTapState extends State<KeyTap> {
  bool focus = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    enabled: widget.onTap != null,
    onShowFocusHighlight: (v) => setState(() => focus = v),
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => widget.onTap?.call()),
    },
    child: CustomPaint(foregroundPainter: focus ? _Ring(widget.ring) : null, child: widget.child),
  );
}

// Up and Down leave a one-line text box for whatever is above or below it, as a TV remote's
// arrows must: inside the box they'd only move the cursor to its start or end, and the remote
// would be stuck there.
class ArrowsLeave extends StatelessWidget {
  const ArrowsLeave({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(
        TraversalDirection.up,
        ignoreTextFields: false,
      ),
      SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(
        TraversalDirection.down,
        ignoreTextFields: false,
      ),
    },
    child: child,
  );
}

// A text box a remote can move past. A TV brings its full-screen keyboard up as soon as a box
// takes the focus, so passing over one on the way down a panel covered the screen. On a TV the
// box is read-only (no keyboard) until OK is pressed in it, and again once the focus leaves;
// elsewhere it's an ordinary box. `builder` gets the node to give the TextField and whether it's
// read-only now.
class OkToType extends StatefulWidget {
  const OkToType({super.key, this.focusNode, required this.builder});

  final FocusNode? focusNode;
  final Widget Function(FocusNode focus, bool readOnly) builder;

  @override
  State<OkToType> createState() => _OkToTypeState();
}

class _OkToTypeState extends State<OkToType> {
  FocusNode? _own;
  FocusNode get node => widget.focusNode ?? (_own ??= FocusNode());
  bool typing = false;

  @override
  void initState() {
    super.initState();
    node.addListener(left);
  }

  @override
  void didUpdateWidget(OkToType old) {
    super.didUpdateWidget(old);
    final was = old.focusNode ?? _own;
    if (was != node) {
      was?.removeListener(left);
      node.addListener(left);
    }
  }

  @override
  void dispose() {
    node.removeListener(left);
    _own?.dispose();
    super.dispose();
  }

  void left() {
    if (!node.hasFocus && typing) setState(() => typing = false);
  }

  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || !okKeys.contains(e.logicalKey)) return KeyEventResult.ignored;
    if (typing) {
      // The keyboard put away with Back while still in the box: OK brings it up again. The key
      // goes on, so a keyboard's Enter still sends what's typed.
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
      return KeyEventResult.ignored;
    }
    setState(() => typing = true);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!onTv) return widget.builder(node, false);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: onKey,
      child: widget.builder(node, !typing),
    );
  }
}

// The thing with the keyboard's or remote's focus is about to go (a "+12 more" chip that gives way
// to the chips it stood for, a person picked or taken out): once it has, the focus goes to
// whatever is nearest where it was, its own row first, rather than falling to the top of the
// panel for the next arrow to start again from (as poster_options.dart's _focusNear). Touch has
// no focus to keep, and moving it there could bring up a text box's keyboard.
void focusNearOnceGone() {
  if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) return;
  final gone = FocusManager.instance.primaryFocus;
  final scope = gone?.enclosingScope;
  if (gone == null || gone.context == null || scope == null) return;
  final was = gone.rect;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final now = FocusManager.instance.primaryFocus;
    // Still there, or the focus went on somewhere of its own (a dialog opened).
    if (identical(now, gone) && (gone.context?.mounted ?? false)) return;
    if (now != null && !identical(now, gone) && now is! FocusScopeNode) return;
    if (scope.context == null) return;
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
  });
}

// The keys that press a thing: OK on a remote, Enter, a controller's A.
final okKeys = {
  LogicalKeyboardKey.select,
  LogicalKeyboardKey.enter,
  LogicalKeyboardKey.numpadEnter,
  LogicalKeyboardKey.gameButtonA,
};

// Whether one of them is held down now, or a controller's Y (options, at once).
bool get okHeld => HardwareKeyboard.instance.logicalKeysPressed.any(
  (k) => okKeys.contains(k) || k == LogicalKeyboardKey.gameButtonY,
);

class Tap extends StatefulWidget {
  const Tap({
    super.key,
    required this.builder,
    required this.onTap,
    this.ring = 2,
    this.onHover,
    this.onFocus,
    this.label,
    this.onHold,
    this.autofocus = false,
    this.toggled,
    this.focusNode,
  });

  // Its focus, for a page that puts the focus back on it; its own when null.
  final FocusNode? focusNode;

  final Widget Function(BuildContext context, bool hover) builder;
  // Takes the keyboard's or remote's focus as it first shows (a TV title page's Play).
  final bool autofocus;
  final VoidCallback? onTap;
  // Holding OK (a remote), Enter or a controller's A, for a second thing to do, such as adding a
  // poster to My list. A short press still does [onTap], when the key comes up.
  final VoidCallback? onHold;
  // How far outside the widget the focus ring sits.
  final double ring;
  final ValueChanged<bool>? onHover;
  // Told when the keyboard's or a remote's focus comes and goes.
  final ValueChanged<bool>? onFocus;
  final String? label;
  // A switch's state, on or off, read out with its label ("My list", on). Null for a button.
  final bool? toggled;

  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool hover = false, focus = false;
  Timer? holding;
  bool held = false;
  // The pressable thing's own focus: keys only count while it holds it, not while something
  // inside it (an episode's Download button, say) is focused and its key bubbles up here.
  final _own = FocusNode(debugLabel: 'Tap');
  FocusNode get node => widget.focusNode ?? _own;

  static const _hold = Duration(milliseconds: 600);

  // OK goes down: held long enough, it's the second thing; up sooner, it's a press. A
  // controller's Y is the second thing at once (a poster's options).
  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.gameButtonY) {
      if (e is KeyDownEvent) widget.onHold?.call();
      return KeyEventResult.handled;
    }
    if (!okKeys.contains(e.logicalKey)) return KeyEventResult.ignored;
    if (e is KeyDownEvent) {
      held = false;
      holding?.cancel();
      holding = Timer(_hold, () {
        held = true;
        widget.onHold?.call();
      });
    } else if (e is KeyUpEvent) {
      final pressed = holding?.isActive ?? false;
      holding?.cancel();
      holding = null;
      if (pressed && !held) widget.onTap?.call();
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    holding?.cancel();
    _own.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final touch = touchOf(context);
    final painted = CustomPaint(
      foregroundPainter: focus ? _Ring(widget.ring) : null,
      child: widget.builder(context, hover && !touch),
    );
    // A label stands for what's drawn, so a screen reader doesn't read the text inside as well.
    final detector = FocusableActionDetector(
      focusNode: node,
      enabled: onTap != null,
      autofocus: widget.autofocus,
      mouseCursor: onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      onShowHoverHighlight: (v) {
        // Under touch nothing starts hovering, but a hover that started still ends.
        if (v && isTouch) return;
        setState(() => hover = v);
        widget.onHover?.call(v);
      },
      onShowFocusHighlight: (v) {
        setState(() => focus = v);
        widget.onFocus?.call(v);
      },
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => onTap?.call())},
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: widget.onHold,
        // A right click on a computer opens the same options.
        onSecondaryTap: widget.onHold,
        child: bigTargets && onTap != null ? MinTarget(child: painted) : painted,
      ),
    );
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: widget.label,
      toggled: widget.toggled,
      excludeSemantics: widget.label != null,
      child: widget.onHold == null || onTap == null
          ? detector
          : Focus(canRequestFocus: false, skipTraversal: true, onKeyEvent: onKey, child: detector),
    );
  }
}

// At least 48 points to press, centred on what's drawn, without changing how the drawn part is
// laid out: something bigger, or stretched by its parent, stays exactly as it was.
class MinTarget extends SingleChildRenderObjectWidget {
  const MinTarget({super.key, this.size = touchTarget, super.child});

  final double size;

  // Drawn smaller than designed, a target still takes the same room under a finger.
  double _least(BuildContext context) {
    MediaQuery.maybeDevicePixelRatioOf(context);
    return size / math.min(1, displayScale);
  }

  @override
  RenderObject createRenderObject(BuildContext context) => RenderMinTarget(_least(context));

  @override
  void updateRenderObject(BuildContext context, RenderMinTarget renderObject) =>
      renderObject.minSize = _least(context);
}

class RenderMinTarget extends RenderShiftedBox {
  RenderMinTarget(this._minSize) : super(null);

  double _minSize;
  set minSize(double value) {
    if (value == _minSize) return;
    _minSize = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.constrain(Size.square(_minSize));
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    size = constraints.constrain(
      Size(math.max(child.size.width, _minSize), math.max(child.size.height, _minSize)),
    );
    (child.parentData! as BoxParentData).offset = Offset(
      (size.width - child.size.width) / 2,
      (size.height - child.size.height) / 2,
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(super.computeMinIntrinsicWidth(height), _minSize);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(super.computeMaxIntrinsicWidth(height), _minSize);

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(super.computeMinIntrinsicHeight(width), _minSize);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(super.computeMaxIntrinsicHeight(width), _minSize);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = child?.getDryLayout(constraints) ?? Size.zero;
    return constraints.constrain(
      Size(math.max(inner.width, _minSize), math.max(inner.height, _minSize)),
    );
  }

  // The whole area counts, not just the drawn part.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    hitTestChildren(result, position: position);
    result.add(BoxHitTestEntry(this, position));
    return true;
  }
}

class _Ring extends CustomPainter {
  _Ring(this.gap);

  final double gap;

  // A hairline is lost from a sofa: a thick ring on a TV, a clear one elsewhere. The stroke is
  // drawn inside the gap, its outer edge where the gap ends, so a parent's clip doesn't shave it.
  static double get width => onTv ? 3.5 : 2;

  @override
  void paint(Canvas canvas, Size size) {
    final w = width;
    canvas.drawRect(
      (Offset.zero & size).inflate(gap - w / 2),
      Paint()
        ..color = Tone.print
        ..style = PaintingStyle.stroke
        ..strokeWidth = w,
    );
  }

  @override
  bool shouldRepaint(_Ring old) => old.gap != gap;
}

// .filter-button: a raised control with a visible edge.
class FilterButton extends StatelessWidget {
  const FilterButton({
    super.key,
    required this.label,
    required this.onTap,
    this.count = 0,
    this.keepRoom = false,
    this.height,
  });

  final String label;
  final VoidCallback? onTap;
  final int count;
  final bool keepRoom;
  // controlHeight unless given: the header's are 40, as its search box is.
  final double? height;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      height: height ?? controlHeight,
      padding: const EdgeInsets.symmetric(horizontal: Space.s4),
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: hover && onTap != null ? Tone.print : Tone.controlEdge),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: onTap == null ? 0.5 : 1,
            child: Text(label, style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.2)),
          ),
          // In the header the count's place is kept while there's none, so the button, and
          // everything beside it, stays put as filters are chosen.
          if (count > 0 || keepRoom) ...[
            const SizedBox(width: Space.s2),
            if (count == 0)
              const SizedBox(width: 20, height: 20)
            else
              Container(
                constraints: const BoxConstraints(minWidth: 20),
                padding: const EdgeInsets.symmetric(horizontal: Space.s1),
                decoration: BoxDecoration(
                  color: Tone.print,
                  borderRadius: BorderRadius.circular(2),
                ),
                alignment: Alignment.center,
                height: 20,
                child: Text(
                  '$count',
                  style: textStyle(
                    size: TypeSize.fs13,
                    weight: 600,
                    color: Tone.screen,
                    height: 1.2,
                  ),
                ),
              ),
          ],
        ],
      ),
    ),
  );
}

// Opens an address in the system's browser.
Future<void> openLink(String url) async {
  final address = Uri.parse(url);
  if (!address.isScheme('https')) return;
  if (Platform.isAndroid) {
    await AndroidHost.openLink('$address');
    return;
  }
  final (program, arguments) = Platform.isWindows
      ? ('rundll32', ['url.dll,FileProtocolHandler', '$address'])
      : Platform.isMacOS
      ? ('open', ['$address'])
      : ('xdg-open', ['$address']);
  await Process.start(program, arguments, mode: ProcessStartMode.detached);
}
