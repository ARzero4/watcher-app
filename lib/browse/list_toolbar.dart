// A list's toolbar, the one shape every list's controls take (Browse, search, My list, a
// franchise folder): a quiet summary line above it, then one row with chips at the left and the
// list's tools at the right, Filter, Sort, the view and Select.
import 'package:material_ui/material_ui.dart';

import '../data/filters.dart' show Option;
import '../data/view_choice.dart';
import '../design/chip_row.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import 'dropdown.dart';
import 'results_view.dart';

// A list's toolbar, one row as high as the chips in it (and their focus rings), under the page's summary line: chips
// first, in groups with a line between, scrolling sideways when there are more than fit, then the
// list's tools at the right (Filter, Sort, the view, Select), which stay put. It keeps the page's
// margins itself: on a phone the left one is inside the chips' scroller, so a chip scrolled to the
// edge is whole and the row never stacks onto a second line, and the tools are icons.
class ListToolbar extends StatelessWidget {
  const ListToolbar({super.key, this.chips = const [], this.tools = const []});

  final List<Widget> chips, tools;

  // Room above and below the chips for the focus ring, which the row would cut.
  static const ring = 3.0;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final g = gutter(size.width);
    final phone = phoneLayout(size);
    final gap = phone ? Space.s2 : Space.s3;
    return SizedBox(
      height: controlHeight + 2 * ring,
      child: Row(
        children: [
          if (!phone) SizedBox(width: g),
          Expanded(
            child: chips.isEmpty
                ? const SizedBox.shrink()
                // One group, so the keyboard goes through every chip, those scrolled out of
                // sight too, before the tools.
                : FocusTraversalGroup(
                    child: ChipRow(
                      padding: EdgeInsets.fromLTRB(phone ? g : 0, ring, phone ? Space.s2 : 0, ring),
                      children: chips,
                    ),
                  ),
          ),
          for (final (i, t) in tools.indexed) ...[
            SizedBox(width: i == 0 && !phone ? Space.s4 : gap),
            t,
          ],
          SizedBox(width: g),
        ],
      ),
    );
  }
}

// A button in a list's toolbar, as high as the chips beside it: its name (after its icon, with
// [withIcon]), or just its icon on a phone, the name still read out. Lit while what it turns on
// is on (Select, a folder in My list), and with a count beside it when it has one (Filter's
// chosen filters).
class ToolButton extends StatelessWidget {
  const ToolButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.iconOnly = false,
    this.withIcon = false,
    this.on = false,
    this.count = 0,
    this.focusNode,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool iconOnly, withIcon, on;
  final int count;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final ink = on ? Tone.screen : Tone.print;
    return Semantics(
      selected: on,
      child: Tap(
        onTap: onTap,
        focusNode: focusNode,
        label: count > 0 ? '$label, $count' : label,
        builder: (_, hover) => AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: ease,
          height: controlHeight,
          constraints: BoxConstraints(minWidth: controlHeight),
          padding: EdgeInsets.symmetric(horizontal: iconOnly ? Space.s2 : Space.s4),
          decoration: BoxDecoration(
            color: on ? Tone.print : (hover ? Tone.controlHover : Tone.control),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: on || hover ? Tone.print : Tone.controlEdge),
          ),
          // An icon alone keeps its square: its count sits on its corner.
          child: icon != null && iconOnly
              ? Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Icon(icon, size: 20, color: ink),
                    if (count > 0)
                      Positioned(
                        top: -Space.s1,
                        right: -Space.s2,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 16),
                          height: 16,
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: on ? Tone.screen : Tone.print,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '$count',
                            style: textStyle(
                              size: 11,
                              weight: 700,
                              color: on ? Tone.print : Tone.screen,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (icon != null && (iconOnly || withIcon)) Icon(icon, size: 20, color: ink),
                    if (icon != null && withIcon && !iconOnly) const SizedBox(width: Space.s2),
                    if (icon == null || !iconOnly)
                      Text(
                        label,
                        maxLines: 1,
                        softWrap: false,
                        style: textStyle(size: TypeSize.fs15, weight: 500, color: ink, height: 1.2),
                      ),
                    if (count > 0) ...[
                      const SizedBox(width: Space.s2),
                      Container(
                        constraints: const BoxConstraints(minWidth: 20),
                        height: 20,
                        padding: const EdgeInsets.symmetric(horizontal: Space.s1),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? Tone.screen : Tone.print,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        child: Text(
                          '$count',
                          style: textStyle(
                            size: TypeSize.fs13,
                            weight: 600,
                            color: on ? Tone.print : Tone.screen,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

// A list's Sort, in its toolbar: the field with its choice, or on a phone an icon that opens the
// choices from the bottom, so it's never cut to "Recently add…".
Widget sortTool(
  BuildContext context, {
  required List<Option> options,
  required String chosen,
  required ValueChanged<String> onChoose,
  double base = 200,
}) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  final box = Dropdown(
    label: 'Sort by',
    floating: true,
    icon: phone ? Icons.sort : null,
    panelWidth: dropdownWidth(context, 230),
    options: options,
    chosen: [chosen],
    onToggle: onChoose,
  );
  return phone ? box : SizedBox(width: dropdownWidth(context, base), child: box);
}

// List | Posters in a toolbar: its icons only on a phone or a narrower window, named on a wide one.
// The device's remembered choice, or [choice] (a test's).
Widget viewTool(BuildContext context, {ViewChoice? choice}) {
  final width = MediaQuery.sizeOf(context).width;
  return phoneLayout(MediaQuery.sizeOf(context))
      ? ViewToggle(choice: choice)
      : ViewSwitch(choice: choice, compact: width < 1500);
}
