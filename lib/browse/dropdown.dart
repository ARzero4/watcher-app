// The filter menu's dropdown, as src/components/Dropdown.jsx: a field that says the choice and
// opens a list in place, or over the page when `floating`. It picks one option, and closes on
// choosing, the focus back on the field.
import 'dart:async';

import 'package:material_ui/material_ui.dart' show Icon, Icons, showModalBottomSheet;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../android/back.dart';
import '../data/filters.dart' show Option;
import '../design/tap.dart';
import '../design/tokens.dart';

// A phone's rows are big enough for a finger.
double get _rowHeight => bigTargets ? touchTarget : 38.0;
const _listHeight = 260.0;
// Between the field and a floating list.
const _gap = 6.0;
const _shadow = BoxShadow(
  color: Color.fromRGBO(0, 0, 0, 0.6),
  offset: Offset(0, 24),
  blurRadius: 64,
);

String count(int n) {
  final text = '$n';
  return text.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
}

// How wide a dropdown's field is, for one [base] wide at the usual text size: wider with larger
// text (up to 1.6 times), so its choice ("Recently added", "Season 1") isn't cut, but never wider
// than the screen less its margins.
double dropdownWidth(BuildContext context, double base) {
  final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
  final width = MediaQuery.sizeOf(context).width;
  final room = width - 2 * gutter(width);
  return (base * scale.clamp(1.0, 1.6)).clamp(0.0, room < base ? base : room);
}

class Dropdown extends StatefulWidget {
  const Dropdown({
    super.key,
    required this.label,
    required this.options,
    required this.chosen,
    required this.onToggle,
    this.floating = false,
    this.panelWidth = 280,
    this.icon,
  });

  final String label;
  final List<Option> options;
  final List<String> chosen;
  final ValueChanged<String> onToggle;
  final bool floating;
  final double? panelWidth;
  // The field as just this, a square as high as the field (a phone's Sort beside a row of
  // chips); the label and the choice are read out.
  final IconData? icon;

  @override
  State<Dropdown> createState() => _DropdownState();
}

class _DropdownState extends State<Dropdown> {
  final portal = OverlayPortalController();
  final link = LayerLink();
  final list = ScrollController();
  final region = Object();
  // Hears the keys while the list is open; not a stop of its own, as the field is one.
  final keys = FocusNode(skipTraversal: true);
  bool open = false;
  int active = 0;
  // A floating list hangs from the field's right edge, or its left when that would leave the
  // screen, as on a phone where the field sits at the left.
  bool fromLeft = false;
  // A floating list opens upward when there's more room above the field than below (a season
  // picker low on a TV's page had its list open off the screen), and is no taller than the
  // room it has.
  bool upward = false;
  double room = _listHeight;
  // The list as a phone's sheet: a page of its own, which takes the focus while it's up.
  bool sheet = false;

  List<Option> get shown => widget.options;

  @override
  void initState() {
    super.initState();
    keys.addListener(left);
  }

  // The remote's Left or Right (or Tab) moved on from the field: the list closes rather than
  // being left hanging there.
  void left() {
    if (open && !sheet && !keys.hasFocus) set(false);
  }

  @override
  void dispose() {
    keys.removeListener(left);
    BackSteps.remove(closeOnBack);
    list.dispose();
    keys.dispose();
    super.dispose();
  }

  // Android's back closes the list before anything else.
  bool closeOnBack() {
    if (!open) return false;
    set(false);
    return true;
  }

  void toggle() {
    if (phoneLayout(MediaQuery.sizeOf(context))) {
      unawaited(openSheet());
    } else {
      set(!open);
    }
  }

  // A phone picks from a sheet along the bottom, as its own apps do, rather than from a list
  // hanging off the field. It's a page of its own, so Back closes it before the panel under it.
  Future<void> openSheet() async {
    if (open) return;
    sheet = true;
    setState(() => open = true);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Tone.surface2,
      barrierColor: Tone.veil,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (_) => _Sheet(
        label: widget.label,
        options: widget.options,
        chosen: widget.chosen,
        // The field's latest choice handler: the page under the sheet redraws as choices
        // are made, and an older one would forget the ones before.
        onToggle: (value) {
          if (mounted) widget.onToggle(value);
        },
      ),
    );
    sheet = false;
    if (mounted) setState(() => open = false);
  }

  void set(bool value) {
    if (value == open) return;
    value ? BackSteps.add(closeOnBack) : BackSteps.remove(closeOnBack);
    final box = context.findRenderObject() as RenderBox?;
    if (value && widget.floating && box != null && box.hasSize) {
      // In the overlay's space, where the list is laid out (the display size scales it on screen).
      final space = Overlay.maybeOf(context)?.context.findRenderObject();
      final ancestor = space is RenderBox ? space : null;
      final right = box.localToGlobal(Offset(box.size.width, 0), ancestor: ancestor).dx;
      fromLeft = right - (widget.panelWidth ?? 0) < 0;
      final top = box.localToGlobal(Offset.zero, ancestor: ancestor).dy;
      final height = ancestor?.size.height ?? MediaQuery.sizeOf(context).height;
      final below = height - top - box.size.height - _gap - Space.s2;
      final above = top - _gap - Space.s2;
      // The whole list, its padding and edge, as tall as it would be with room enough.
      final want = (shown.length * _rowHeight + 2 * Space.s1 + 2).clamp(0.0, _listHeight);
      upward = below < want && above > below;
      room = (upward ? above : below).clamp(_rowHeight * 2, _listHeight);
    }
    setState(() {
      open = value;
      final i = shown.indexWhere((o) => widget.chosen.contains(o.value));
      active = i > 0 ? i : 0;
    });
    if (widget.floating) value ? portal.show() : portal.hide();
    if (value) {
      keys.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    } else if (keys.hasPrimaryFocus) {
      // The keys went to the list while it was open: back to the field, ringed, so the next
      // arrow moves on from it rather than being spent finding it again.
      keys.descendants
          .where(
            (n) =>
                n.canRequestFocus &&
                !n.skipTraversal &&
                // Not the floating list's own, which hangs from the field.
                n.context?.findAncestorWidgetOfExactType<CompositedTransformFollower>() == null,
          )
          .firstOrNull
          ?.requestFocus();
    }
  }

  void reveal() {
    if (!list.hasClients) return;
    final top = active * _rowHeight, view = list.position.viewportDimension;
    if (top < list.offset) list.jumpTo(top);
    if (top + _rowHeight > list.offset + view) list.jumpTo(top + _rowHeight - view);
  }

  void choose(String value) {
    widget.onToggle(value);
    set(false);
  }

  // A remote's OK sends Select, a controller A; Enter on a keyboard, either one.
  static final _ok = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  void step(int by, int length) {
    setState(() => active = (active + by).clamp(0, length - 1 < 0 ? 0 : length - 1));
    reveal();
  }

  KeyEventResult onKey(FocusNode _, KeyEvent e) {
    if (!open || e is KeyUpEvent) return KeyEventResult.ignored;
    final options = shown;
    final key = e.logicalKey;
    // Escape, or a controller's B, closes the list.
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.gameButtonB) {
      set(false);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      step(1, options.length);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      step(-1, options.length);
    } else if ((_ok.contains(key) || key == LogicalKeyboardKey.space) && options.isNotEmpty) {
      // Space picks too, as on a web page's list. Held down, it picks once.
      if (e is KeyDownEvent) choose(options[active.clamp(0, options.length - 1)].value);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String get summary =>
      widget.options.where((o) => widget.chosen.contains(o.value)).firstOrNull?.label ?? '';

  Widget get field {
    final any = !widget.options.any((o) => widget.chosen.contains(o.value));
    if (widget.icon case final icon?) {
      final side = controlHeight;
      return Tap(
        onTap: toggle,
        label: summary.isEmpty ? widget.label : '${widget.label}, $summary',
        builder: (_, hover) => Container(
          width: side,
          height: side,
          decoration: BoxDecoration(
            color: hover ? Tone.controlHover : Tone.control,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: hover || open ? Tone.print : Tone.controlEdge),
          ),
          child: Icon(icon, size: 20, color: Tone.print),
        ),
      );
    }
    return Tap(
      onTap: toggle,
      label: widget.label,
      builder: (_, _) => Container(
        height: controlHeight,
        padding: EdgeInsets.only(left: widget.floating ? Space.s3 : Space.s4, right: Space.s3),
        decoration: BoxDecoration(
          color: Tone.control,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Tone.controlEdge),
          boxShadow: const [
            BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.45), offset: Offset(0, 2), blurRadius: 6),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                summary,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: textStyle(
                  size: TypeSize.fs15,
                  height: 1.2,
                  color: any ? Tone.silver : Tone.print,
                ),
              ),
            ),
            const SizedBox(width: Space.s2),
            AnimatedRotation(
              turns: open ? 0.5 : 0,
              duration: const Duration(milliseconds: 150),
              curve: ease,
              child: CustomPaint(size: const Size.square(16), painter: _Chevron()),
            ),
          ],
        ),
      ),
    );
  }

  Widget panel(StateSetter refresh) {
    final options = shown;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Tone.surface3,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Tone.controlEdge),
        boxShadow: const [_shadow],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.floating ? room : _listHeight),
            child: ListView.builder(
              controller: list,
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: Space.s1),
              itemExtent: _rowHeight,
              itemCount: options.length,
              itemBuilder: (_, i) => _Row(
                option: options[i],
                active: i == active,
                chosen: widget.chosen.contains(options[i].value),
                onEnter: () => refresh(() => active = i),
                onTap: () => choose(options[i].value),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = widget.floating
        ? OverlayPortal(
            controller: portal,
            overlayChildBuilder: (_) => Align(
              alignment: Alignment.topLeft,
              child: CompositedTransformFollower(
                link: link,
                showWhenUnlinked: false,
                targetAnchor: switch ((fromLeft, upward)) {
                  (true, false) => Alignment.bottomLeft,
                  (false, false) => Alignment.bottomRight,
                  (true, true) => Alignment.topLeft,
                  (false, true) => Alignment.topRight,
                },
                followerAnchor: switch ((fromLeft, upward)) {
                  (true, false) => Alignment.topLeft,
                  (false, false) => Alignment.topRight,
                  (true, true) => Alignment.bottomLeft,
                  (false, true) => Alignment.bottomRight,
                },
                offset: Offset(0, upward ? -_gap : _gap),
                child: TapRegion(
                  groupId: region,
                  child: Focus(
                    onKeyEvent: onKey,
                    child: SizedBox(
                      width: widget.panelWidth,
                      child: StatefulBuilder(builder: (_, refresh) => panel(refresh)),
                    ),
                  ),
                ),
              ),
            ),
            child: CompositedTransformTarget(link: link, child: field),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              field,
              if (open) ...[const SizedBox(height: Space.s2), panel(setState)],
            ],
          );
    return TapRegion(
      groupId: region,
      onTapOutside: (_) => set(false),
      child: Focus(focusNode: keys, onKeyEvent: onKey, child: body),
    );
  }
}

// The list as a sheet along a phone's bottom: a choice closes it.
class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.label,
    required this.options,
    required this.chosen,
    required this.onToggle,
  });

  final String label;
  final List<Option> options;
  final List<String> chosen;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    // Clear of the phone's own bar along the bottom (its three buttons take more room than the
    // gesture line): a sheet's safe area covers only its top, so the last choices sat under the
    // buttons.
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom + MediaQuery.paddingOf(context).bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.s6, Space.s5, Space.s6, Space.s3),
              child: Text(label, style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(Space.s3, 0, Space.s3, Space.s4),
                itemExtent: touchTarget,
                itemCount: options.length,
                itemBuilder: (_, i) => _Row(
                  option: options[i],
                  active: false,
                  chosen: chosen.contains(options[i].value),
                  onEnter: () {},
                  onTap: () {
                    onToggle(options[i].value);
                    Navigator.of(context).pop();
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.option,
    required this.active,
    required this.chosen,
    required this.onEnter,
    required this.onTap,
  });

  final Option option;
  final bool active, chosen;
  final VoidCallback onEnter, onTap;

  // A screen reader hears which option is chosen, one of a group.
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: chosen,
    inMutuallyExclusiveGroup: true,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onEnter(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          color: active ? Tone.controlHover : null,
          padding: const EdgeInsets.symmetric(horizontal: Space.s3),
          child: Row(
            children: [
              // The choice ticked, as the player's menus do.
              SizedBox(
                width: 16,
                child: chosen ? const Icon(Icons.check, size: 16, color: Tone.print) : null,
              ),
              const SizedBox(width: Space.s3),
              Expanded(
                child: Text(
                  option.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textStyle(size: TypeSize.fs15, height: 1.2),
                ),
              ),
              if (option.count >= 0)
                Text(
                  count(option.count),
                  style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.2),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

// lucide's ChevronDown.
class _Chevron extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    canvas.drawPath(
      Path()
        ..moveTo(6 * k, 9 * k)
        ..lineTo(12 * k, 15 * k)
        ..lineTo(18 * k, 9 * k),
      Paint()
        ..color = Tone.silver
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 * k
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Chevron old) => false;
}
