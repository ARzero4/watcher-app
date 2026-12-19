// Chips in a row, as the lists' toolbars have them (Browse, search, Downloads, a person's and a
// title's rows): a chip to choose, with a count if it has one, a line between groups, and a row
// that scrolls sideways rather than running off the screen.
import 'package:flutter/widgets.dart';

import 'tap.dart';
import 'tokens.dart';

// A row of chips that never runs off the screen: the page's margins are inside it, so a chip
// scrolled to the edge is whole, and while more is out of sight at either end that end fades
// out (24 across). The lit chip is brought into view as it's chosen (not each time the page
// around it is built again, which would snap the row back from wherever a finger took it), and
// one reached with the keyboard or a remote as it's reached.
class ChipRow extends StatefulWidget {
  const ChipRow({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
    this.fadeInto = Tone.screen,
  });

  final List<Widget> children;
  final EdgeInsets padding;
  // The solid colour behind the row, which its ends fade into: painted over the chips there,
  // rather than masking them out of a layer of their own, a pass more at every frame on a phone.
  // Null over something that isn't one colour (a picture), where they're masked.
  final Color? fadeInto;

  @override
  State<ChipRow> createState() => _ChipRowState();
}

class _ChipRowState extends State<ChipRow> {
  final scroll = ScrollController();
  final rowKey = GlobalKey();
  final keys = <GlobalKey>[];
  // Around each chip, to find what in it takes the focus.
  final nodes = <FocusNode>[];
  bool before = false, after = false;
  // The chip that has the keyboard's focus, if one has.
  int? focused;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
  }

  @override
  void didUpdateWidget(ChipRow old) {
    super.didUpdateWidget(old);
    // A chip lit, or chips come or gone around the focused one: it stays in view. The focused
    // one itself gone (a chosen filter taken off, Clear now in its place): the focus goes to
    // the chip now where it was, not out of the row.
    final was = focused;
    if (was != null && old.children.length != widget.children.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Only when the focus is nowhere now, not when it went on somewhere else.
        final now = FocusManager.instance.primaryFocus;
        final lost = now == null || now is FocusScopeNode;
        if (lost && !nodes.any((n) => n.hasFocus) && widget.children.isNotEmpty) {
          final at = was.clamp(0, widget.children.length - 1);
          nodes[at].descendants
              .where((n) => n.canRequestFocus && !n.skipTraversal)
              .firstOrNull
              ?.requestFocus();
          focused = at;
        }
        reveal();
      });
    } else if (litIn(old.children) != litIn(widget.children)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    }
  }

  @override
  void dispose() {
    scroll.dispose();
    for (final n in nodes) {
      n.dispose();
    }
    super.dispose();
  }

  // The lit chip: where it is and what it says.
  static (int, String)? litIn(List<Widget> children) {
    for (final (i, c) in children.indexed) {
      if (c is ListChip && c.on) return (i, c.label);
    }
    return null;
  }

  // The focused chip whole on screen, or else the lit one, clear of the fade at either end.
  void reveal() {
    if (focused ?? litIn(widget.children)?.$1 case final i?) show(i);
  }

  // The chip at [i] whole on screen, clear of the fade at either end.
  void show(int i) {
    if (!mounted || i >= keys.length || !scroll.hasClients) return;
    final chip = keys[i].currentContext?.findRenderObject();
    final row = context.findRenderObject();
    if (chip is! RenderBox || row is! RenderBox || !chip.attached || !row.hasSize) return;
    final left = chip.localToGlobal(Offset.zero, ancestor: row).dx;
    final right = left + chip.size.width;
    final p = scroll.position;
    final room = row.size.width;
    const edge = 24.0;
    double? to;
    if (right > room - edge) to = p.pixels + right - room + edge + widget.padding.right;
    // One too wide to show whole between the fades starts at the left one, not past it.
    if (left < edge || right - left > room - 2 * edge) {
      to = p.pixels + left - edge - widget.padding.left;
    }
    if (to != null) scroll.jumpTo(to.clamp(p.minScrollExtent, p.maxScrollExtent));
  }

  bool measure(ScrollMetrics m) {
    final b = m.pixels > m.minScrollExtent + 1, a = m.pixels < m.maxScrollExtent - 1;
    if (b != before || a != after) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {
            before = b;
            after = a;
          });
        }
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    while (keys.length < widget.children.length) {
      keys.add(GlobalKey());
      nodes.add(FocusNode(canRequestFocus: false, skipTraversal: true));
    }
    // Kept by its key as the fades come and go around it, so it keeps its place.
    final row = SingleChildScrollView(
      key: rowKey,
      controller: scroll,
      scrollDirection: Axis.horizontal,
      padding: widget.padding,
      child: Row(
        children: [
          for (final (i, c) in widget.children.indexed) ...[
            if (i > 0) const SizedBox(width: Space.s2),
            KeyedSubtree(
              key: keys[i],
              // One reached with the keyboard or a remote comes whole into view, from either
              // end, once it's drawn with the focus.
              child: Focus(
                focusNode: nodes[i],
                onFocusChange: (on) {
                  if (on) {
                    focused = i;
                    WidgetsBinding.instance.addPostFrameCallback((_) => show(i));
                  } else if (focused == i) {
                    focused = null;
                  }
                },
                child: c,
              ),
            ),
          ],
        ],
      ),
    );
    final into = widget.fadeInto;
    final Widget faded;
    if (!before && !after) {
      // Nothing out of sight: nothing to fade.
      faded = row;
    } else if (into != null) {
      Widget end(bool left) => Positioned(
        top: 0,
        bottom: 0,
        left: left ? 0 : null,
        right: left ? null : 0,
        width: 24,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: left ? Alignment.centerLeft : Alignment.centerRight,
                end: left ? Alignment.centerRight : Alignment.centerLeft,
                colors: [into, into.withValues(alpha: 0)],
              ),
            ),
          ),
        ),
      );
      faded = Stack(children: [row, if (before) end(true), if (after) end(false)]);
    } else {
      faded = ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
          colors: [
            before ? const Color(0x00000000) : const Color(0xFF000000),
            const Color(0xFF000000),
            const Color(0xFF000000),
            after ? const Color(0x00000000) : const Color(0xFF000000),
          ],
          stops: [0, 24 / r.width, 1 - 24 / r.width, 1],
        ).createShader(r),
        child: row,
      );
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => n.depth == 0 && measure(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => n.depth == 0 && measure(n.metrics),
        child: faded,
      ),
    );
  }
}

// The line between two groups of chips in a toolbar (Browse's type chips and what's chosen).
class ChipDivider extends StatelessWidget {
  const ChipDivider({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: controlHeight - Space.s3,
    margin: const EdgeInsets.symmetric(horizontal: Space.s2),
    color: Tone.ruleStrong,
  );
}

class ListChip extends StatelessWidget {
  const ListChip({
    super.key,
    required this.label,
    required this.on,
    required this.onTap,
    this.count,
  });

  final String label;
  final bool on;
  final VoidCallback onTap;
  // How many it holds, after the label in a lighter weight ("Movies 31").
  final int? count;

  // Chosen, for a screen reader, outside the tap, whose label stands for what's inside it.
  @override
  Widget build(BuildContext context) => Semantics(
    selected: on,
    child: Tap(
      onTap: onTap,
      label: count == null ? label : '$label, $count',
      builder: (_, hover) => Container(
        height: controlHeight,
        padding: const EdgeInsets.symmetric(horizontal: Space.s4),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(controlHeight / 2),
          border: Border.all(color: on ? Tone.print : Tone.controlEdge),
        ),
        child: Text.rich(
          TextSpan(
            text: label,
            children: [
              if (count != null)
                TextSpan(
                  text: ' ${count!}',
                  style: textStyle(
                    size: TypeSize.fs15,
                    color: on ? Tone.onSelectedQuiet : Tone.silver,
                    height: 1.2,
                  ),
                ),
            ],
          ),
          maxLines: 1,
          softWrap: false,
          style: textStyle(
            size: TypeSize.fs15,
            weight: 600,
            color: on ? Tone.screen : Tone.print,
            height: 1.2,
          ),
        ),
      ),
    ),
  );
}
