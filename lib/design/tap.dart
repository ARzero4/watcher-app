// Anything pressable: mouse, keyboard and the focus ring the site draws with :focus-visible.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../android/host.dart';
import 'display_size.dart';
import 'tokens.dart';

// Touch: nothing hovers, so hover styling never shows and nothing waits for a pointer to rest.
// Phones and tablets always; a desktop while its touch screen is in use, until the mouse moves.
final touchDevice = ValueNotifier<bool>(Platform.isAndroid || Platform.isIOS);
// Phones make every target at least 48 points, as Android and iOS ask.
bool bigTargets = Platform.isAndroid || Platform.isIOS;
const touchTarget = 48.0;

bool get isTouch => touchDevice.value;

// The touch switch, for widgets that should change with it.
bool touchOf(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<TouchScope>()?.notifier?.value ?? isTouch;

class TouchScope extends InheritedNotifier<ValueNotifier<bool>> {
  TouchScope({super.key, required super.child}) : super(notifier: touchDevice);
}

// Wraps the app: a touch on a desktop's screen turns touch on, and the mouse turns it off.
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
      if (e.kind == PointerDeviceKind.mouse && !Platform.isAndroid && !Platform.isIOS) {
        touchDevice.value = false;
      }
    },
    child: TouchScope(child: child),
  );
}

// Whether the keyboard is typing into a text box, whose own keys come before any shortcut.
// The box's focus sits inside its EditableText, so that's looked for above it too.
bool typingInBox() {
  final focused = FocusManager.instance.primaryFocus?.context;
  return focused?.widget is EditableText ||
      focused?.findAncestorWidgetOfExactType<EditableText>() != null;
}

class Tap extends StatefulWidget {
  const Tap({
    super.key,
    required this.builder,
    required this.onTap,
    this.ring = 2,
    this.onHover,
    this.label,
  });

  final Widget Function(BuildContext context, bool hover) builder;
  final VoidCallback? onTap;
  // How far outside the widget the focus ring sits.
  final double ring;
  final ValueChanged<bool>? onHover;
  final String? label;

  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool hover = false, focus = false;

  @override
  Widget build(BuildContext context) {
    final onTap = widget.onTap;
    final touch = touchOf(context);
    final painted = CustomPaint(
      foregroundPainter: focus ? _Ring(widget.ring) : null,
      child: widget.builder(context, hover && !touch),
    );
    // A label stands for what's drawn, so a screen reader doesn't read the text inside as well.
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: widget.label,
      excludeSemantics: widget.label != null,
      child: FocusableActionDetector(
        enabled: onTap != null,
        mouseCursor: onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
        onShowHoverHighlight: (v) {
          // Under touch nothing starts hovering, but a hover that started still ends.
          if (v && isTouch) return;
          setState(() => hover = v);
          widget.onHover?.call(v);
        },
        onShowFocusHighlight: (v) => setState(() => focus = v),
        actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => onTap?.call())},
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: bigTargets && onTap != null ? MinTarget(child: painted) : painted,
        ),
      ),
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

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    (Offset.zero & size).inflate(gap),
    Paint()
      ..color = Tone.print
      ..style = PaintingStyle.stroke,
  );

  @override
  bool shouldRepaint(_Ring old) => old.gap != gap;
}

// .filter-button: a raised control with a visible edge.
class FilterButton extends StatelessWidget {
  const FilterButton({super.key, required this.label, required this.onTap, this.count = 0});

  final String label;
  final VoidCallback? onTap;
  final int count;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      height: 40,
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
          if (count > 0) ...[
            const SizedBox(width: Space.s2),
            Container(
              constraints: const BoxConstraints(minWidth: 20),
              padding: const EdgeInsets.symmetric(horizontal: Space.s1),
              decoration: BoxDecoration(color: Tone.print, borderRadius: BorderRadius.circular(2)),
              alignment: Alignment.center,
              height: 20,
              child: Text(
                '$count',
                style: textStyle(size: TypeSize.fs13, weight: 600, color: Tone.screen, height: 1.2),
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
