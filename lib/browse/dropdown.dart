// The filter menu's dropdown, as src/components/Dropdown.jsx: a field that summarises the choice
// and opens a list in place, or over the page when `floating`. It picks several options, or one
// with `single`, which closes on choosing. `searchable` adds a box that narrows the list.
import 'dart:async';

import 'package:material_ui/material_ui.dart'
    show
        Icon,
        Icons,
        InputBorder,
        InputDecoration,
        Material,
        MaterialType,
        TextField,
        showModalBottomSheet;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../android/back.dart';
import '../data/filters.dart' show Option;
import '../design/tap.dart';
import '../design/tokens.dart';

// A phone's rows are big enough for a finger.
double get _rowHeight => bigTargets ? touchTarget : 38.0;
const _listHeight = 260.0;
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
    this.any = '',
    this.noun = '',
    this.searchable = false,
    this.single = false,
    this.floating = false,
    this.fieldHeight,
    this.fieldMaxWidth,
    this.panelWidth = 280,
  });

  final String label, any, noun;
  final List<Option> options;
  final List<String> chosen;
  final ValueChanged<String> onToggle;
  final bool searchable, single, floating;
  // controlHeight unless given (tap.dart), to line up with the controls beside it.
  final double? fieldHeight;
  final double? fieldMaxWidth, panelWidth;

  @override
  State<Dropdown> createState() => _DropdownState();
}

class _DropdownState extends State<Dropdown> {
  final portal = OverlayPortalController();
  final link = LayerLink();
  final query = TextEditingController();
  final list = ScrollController();
  final region = Object();
  final keys = FocusNode();
  bool open = false;
  int active = 0;
  // A floating list hangs from the field's right edge, or its left when that would leave the
  // screen, as on a phone where the field sits at the left.
  bool fromLeft = false;

  List<Option> get shown {
    final q = query.text.trim().toLowerCase();
    if (q.isEmpty) return widget.options;
    return widget.options.where((o) => o.label.toLowerCase().contains(q)).toList();
  }

  @override
  void dispose() {
    BackSteps.remove(closeOnBack);
    query.dispose();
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
        noun: widget.noun,
        options: widget.options,
        chosen: widget.chosen,
        single: widget.single,
        searchable: widget.searchable,
        // The field's latest choice handler: the page under the sheet redraws as choices
        // are made, and an older one would forget the ones before.
        onToggle: (value) {
          if (mounted) widget.onToggle(value);
        },
      ),
    );
    if (mounted) setState(() => open = false);
  }

  void set(bool value) {
    if (value == open) return;
    value ? BackSteps.add(closeOnBack) : BackSteps.remove(closeOnBack);
    final box = context.findRenderObject() as RenderBox?;
    if (value && widget.floating && box != null && box.hasSize) {
      // In the overlay's space, where the list is laid out (the display size scales it on screen).
      final space = Overlay.maybeOf(context)?.context.findRenderObject();
      final right = box
          .localToGlobal(Offset(box.size.width, 0), ancestor: space is RenderBox ? space : null)
          .dx;
      fromLeft = right - (widget.panelWidth ?? 0) < 0;
    }
    setState(() {
      open = value;
      query.clear();
      final i = shown.indexWhere((o) => widget.chosen.contains(o.value));
      active = widget.single && i > 0 ? i : 0;
    });
    if (widget.floating) value ? portal.show() : portal.hide();
    if (value) {
      keys.requestFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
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
    if (widget.single) set(false);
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
    } else if ((_ok.contains(key) || (key == LogicalKeyboardKey.space && !typingInBox())) &&
        options.isNotEmpty) {
      // Space picks too, as on a web page's list, but types in the search box. Held down, it
      // picks once.
      if (e is KeyDownEvent) choose(options[active.clamp(0, options.length - 1)].value);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String get summary {
    final picked = widget.options.where((o) => widget.chosen.contains(o.value)).toList();
    if (picked.isEmpty) return widget.any;
    if (widget.single) return picked.first.label;
    if (picked.length <= 2) return picked.map((o) => o.label).join(', ');
    return '${picked.length} ${widget.noun}';
  }

  Widget get field {
    final any = !widget.options.any((o) => widget.chosen.contains(o.value));
    return Tap(
      onTap: toggle,
      label: widget.label,
      builder: (_, _) => Container(
        height: widget.fieldHeight ?? controlHeight,
        constraints: BoxConstraints(maxWidth: widget.fieldMaxWidth ?? double.infinity),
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
          mainAxisSize: widget.fieldMaxWidth == null ? MainAxisSize.max : MainAxisSize.min,
          children: [
            Flexible(
              fit: widget.fieldMaxWidth == null ? FlexFit.tight : FlexFit.loose,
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
          if (widget.searchable)
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: Space.s3),
              alignment: Alignment.centerLeft,
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Tone.rule)),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: TextField(
                  controller: query,
                  autofocus: true,
                  cursorColor: Tone.print,
                  cursorWidth: 1,
                  style: textStyle(size: TypeSize.fs15, height: 1.2),
                  onChanged: (_) => refresh(() => active = 0),
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: 'Search ${widget.noun}',
                    hintStyle: textStyle(size: TypeSize.fs15, height: 1.2, color: Tone.silver),
                  ),
                ),
              ),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: _listHeight),
            child: options.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(Space.s3),
                    child: Text(
                      'Nothing matches "${query.text}"',
                      style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                    ),
                  )
                : ListView.builder(
                    controller: list,
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: Space.s1),
                    itemExtent: _rowHeight,
                    itemCount: options.length,
                    itemBuilder: (_, i) => _Row(
                      option: options[i],
                      active: i == active,
                      chosen: widget.chosen.contains(options[i].value),
                      round: widget.single,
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
                targetAnchor: fromLeft ? Alignment.bottomLeft : Alignment.bottomRight,
                followerAnchor: fromLeft ? Alignment.topLeft : Alignment.topRight,
                offset: const Offset(0, 6),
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

// The list as a sheet along a phone's bottom. One choice closes it; several are ticked as
// they're made. A box to narrow a long list waits to be tapped rather than raising the keyboard
// over the list straight away.
class _Sheet extends StatefulWidget {
  const _Sheet({
    required this.label,
    required this.noun,
    required this.options,
    required this.chosen,
    required this.single,
    required this.searchable,
    required this.onToggle,
  });

  final String label, noun;
  final List<Option> options;
  final List<String> chosen;
  final bool single, searchable;
  final ValueChanged<String> onToggle;

  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  late final chosen = {...widget.chosen};
  final query = TextEditingController();

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  void pick(String value) {
    widget.onToggle(value);
    if (widget.single) return Navigator.of(context).pop();
    setState(() => chosen.contains(value) ? chosen.remove(value) : chosen.add(value));
  }

  @override
  Widget build(BuildContext context) {
    final q = query.text.trim().toLowerCase();
    final options = q.isEmpty
        ? widget.options
        : widget.options.where((o) => o.label.toLowerCase().contains(q)).toList();
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    // Clear of the keyboard while it's up, and always of the phone's own bar along the bottom (its
    // three buttons take more room than the gesture line): a sheet's safe area covers only its
    // top, so the last choices sat under the buttons.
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
              child: Text(
                widget.label,
                style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
              ),
            ),
            if (widget.searchable)
              Container(
                height: touchTarget,
                margin: const EdgeInsets.fromLTRB(Space.s6, 0, Space.s6, Space.s2),
                padding: const EdgeInsets.symmetric(horizontal: Space.s3),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: Tone.control,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: Tone.controlEdge),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: TextField(
                    controller: query,
                    cursorColor: Tone.print,
                    cursorWidth: 1,
                    style: style,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: 'Search ${widget.noun}',
                      hintStyle: style.copyWith(color: Tone.silver),
                    ),
                  ),
                ),
              ),
            Flexible(
              child: options.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(Space.s6, Space.s3, Space.s6, Space.s6),
                      child: Text(
                        'Nothing matches "${query.text}"',
                        style: style.copyWith(color: Tone.silver),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(Space.s3, 0, Space.s3, Space.s4),
                      itemExtent: touchTarget,
                      itemCount: options.length,
                      itemBuilder: (_, i) => _Row(
                        option: options[i],
                        active: false,
                        chosen: chosen.contains(options[i].value),
                        round: widget.single,
                        onEnter: () {},
                        onTap: () => pick(options[i].value),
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
    required this.round,
    required this.onEnter,
    required this.onTap,
  });

  final Option option;
  final bool active, chosen, round;
  final VoidCallback onEnter, onTap;

  // A screen reader hears which options are chosen: one ticked in a list that takes one, or
  // each box checked in a list that takes several.
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: chosen,
    checked: round ? null : chosen,
    inMutuallyExclusiveGroup: round,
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
              // A list that takes one choice ticks it, as the player's menus do; one that takes
              // several keeps a box for each.
              if (round)
                SizedBox(
                  width: 16,
                  child: chosen ? const Icon(Icons.check, size: 16, color: Tone.print) : null,
                )
              else
                Container(
                  width: 14,
                  height: 14,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    border: Border.all(color: chosen ? Tone.print : Tone.ruleStrong),
                  ),
                  child: chosen
                      ? const DecoratedBox(decoration: BoxDecoration(color: Tone.print))
                      : null,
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
