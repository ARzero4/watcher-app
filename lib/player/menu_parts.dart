// The parts of the player's settings menu, as src/components/PlayerMenu.jsx: rows that open
// another list, lists that show what's chosen with a check, and sliders.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../design/display_size.dart' show displayScale;
import '../design/tap.dart';
import '../design/tokens.dart';

const menuHover = Color.fromRGBO(255, 255, 255, 0.08);
const menuEdge = Tone.edgeSide;

// A row's least height: 48 on a TV, pointed at from across the room.
double get menuRowHeight => onTv ? 48 : 42;

class MenuHead extends StatelessWidget {
  const MenuHead({super.key, required this.title, this.onBack, this.onClose});

  final String title;
  final VoidCallback? onBack, onClose;

  static TextStyle get _titleStyle => textStyle(size: TypeSize.fs15, weight: 600, height: 1.2);

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 48),
    padding: EdgeInsets.only(left: onBack == null ? Space.s4 : Space.s1, right: Space.s2),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: menuEdge)),
    ),
    child: Row(
      children: [
        if (onBack != null)
          Tap(
            onTap: onBack,
            label: 'Back',
            ring: 0,
            builder: (_, hover) => Container(
              width: onTv ? 48 : 32,
              height: onTv ? 48 : 32,
              decoration: BoxDecoration(
                color: hover ? menuHover : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.chevron_left, size: 20, color: Tone.print),
            ),
          ),
        const SizedBox(width: Space.s1),
        // The title keeps to one line, with all the room before Close, cut short if it must (a
        // long one at a large text size).
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: _titleStyle,
          ),
        ),
        const SizedBox(width: Space.s3),
        // A button with an edge of its own, so it reads as one and not as a word in the heading.
        if (onClose != null)
          Tap(
            onTap: onClose,
            ring: 2,
            builder: (_, hover) => Container(
              constraints: BoxConstraints(minHeight: onTv ? 48 : 0),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
              decoration: BoxDecoration(
                color: hover ? menuHover : null,
                border: Border.all(color: hover ? Tone.print : Tone.ruleStrong),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text('Close', style: textStyle(size: TypeSize.fs13, weight: 600, height: 1)),
            ),
          ),
      ],
    ),
  );
}

class MenuRow extends StatelessWidget {
  const MenuRow({
    super.key,
    required this.label,
    required this.onTap,
    this.value,
    this.opens = true,
  });

  final String label;
  final String? value;
  final bool opens;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    ring: 0,
    builder: (_, hover) => Container(
      constraints: BoxConstraints(minHeight: menuRowHeight),
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
      color: hover ? menuHover : null,
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: textStyle(size: TypeSize.fs15, height: 1.3)),
          ),
          if (value != null) ...[
            const SizedBox(width: Space.s2),
            // Room for "Auto (4K Dolby Vision)" at a larger text size.
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 230),
              child: Text(
                value!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
              ),
            ),
          ],
          if (opens) ...[
            const SizedBox(width: Space.s2),
            const Icon(Icons.chevron_right, size: 16, color: Tone.silver),
          ],
        ],
      ),
    ),
  );
}

class MenuOption extends StatelessWidget {
  const MenuOption({
    super.key,
    required this.label,
    required this.chosen,
    required this.onTap,
    this.detail,
    this.tag,
  });

  final String label;
  final String? detail, tag;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    ring: 0,
    builder: (_, hover) => Container(
      constraints: BoxConstraints(minHeight: menuRowHeight),
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
      color: hover ? menuHover : null,
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: chosen ? const Icon(Icons.check, size: 16, color: Tone.print) : null,
          ),
          const SizedBox(width: Space.s2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    text: label,
                    style: textStyle(size: TypeSize.fs15, height: 1.3),
                    children: [
                      if (tag != null)
                        TextSpan(
                          text: '   $tag',
                          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
                        ),
                    ],
                  ),
                ),
                if (detail != null)
                  Text(
                    detail!,
                    style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class MenuChoice<T> extends StatelessWidget {
  const MenuChoice({
    super.key,
    required this.value,
    required this.options,
    required this.onChange,
    required this.show,
  });

  final T value;
  final List<T> options;
  final ValueChanged<T> onChange;
  final String Function(T) show;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final o in options)
        MenuOption(label: show(o), chosen: o == value, onTap: () => onChange(o)),
    ],
  );
}

// A slider in the menu. Left and Right move it; Up and Down leave it for the row above or below,
// as a remote's or a controller's arrows must (in Flutter's own way they'd move it too, and the
// remote would be stuck on it). The app's focus ring shows round it while it has the keyboard.
class MenuSlider extends StatefulWidget {
  const MenuSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChange,
    required this.show,
  });

  final String label;
  final double value, min, max, step;
  final ValueChanged<double> onChange;
  final String Function(double) show;

  @override
  State<MenuSlider> createState() => _MenuSliderState();
}

class _MenuSliderState extends State<MenuSlider> {
  bool focused = false;

  @override
  Widget build(BuildContext context) {
    final w = widget;
    final ring = focused && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(w.label, style: textStyle(size: TypeSize.fs15, height: 1.3)),
            ),
            Text(
              w.show(w.value),
              style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
            ),
          ],
        ),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (on) => setState(() => focused = on),
          child: CustomPaint(
            foregroundPainter: ring ? const _SliderRing() : null,
            child: SliderTheme(
              data: SliderThemeData(
                trackHeight: 2,
                activeTrackColor: Tone.print,
                inactiveTrackColor: Tone.ruleStrong,
                thumbColor: Tone.print,
                // The ring shows focus; no grey halo as well.
                overlayColor: const Color(0x00000000),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                // A finger's or a remote's target: 48 high with the thumb.
                padding: EdgeInsets.symmetric(vertical: onTv || touchOf(context) ? 17 : Space.s2),
              ),
              child: ArrowsLeave(
                // Directional: the slider itself takes only Left and Right.
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(navigationMode: NavigationMode.directional),
                  child: Slider(
                    value: w.value.clamp(w.min, w.max),
                    min: w.min,
                    max: w.max,
                    divisions: ((w.max - w.min) / w.step).round(),
                    onChanged: w.onChange,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// The app's focus ring (design/tap.dart's), a little outside the slider.
class _SliderRing extends CustomPainter {
  const _SliderRing();

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    (Offset.zero & size).inflate(2),
    Paint()
      ..color = Tone.print
      ..style = PaintingStyle.stroke,
  );

  @override
  bool shouldRepaint(_SliderRing old) => false;
}

// Two or three short choices side by side, for a setting with few values.
class MenuSegments<T> extends StatelessWidget {
  const MenuSegments({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChange,
    required this.show,
  });

  final String label;
  final T value;
  final List<T> options;
  final ValueChanged<T> onChange;
  final String Function(T) show;

  // Too little room for each choice's word on one line: they go one under another instead.
  static const _leastEach = 76.0;

  @override
  Widget build(BuildContext context) {
    // A finger's whole target on a touch screen, whatever the display size; a pointer's less.
    final tall = bigTargets ? touchTarget / min(1.0, displayScale) : 32.0;
    Widget choice(T o, {required bool row}) => Tap(
      onTap: () => onChange(o),
      label: show(o),
      toggled: o == value,
      ring: 0,
      builder: (_, hover) => Container(
        constraints: BoxConstraints(minHeight: tall),
        padding: const EdgeInsets.symmetric(vertical: Space.s1, horizontal: Space.s2),
        color: o == value ? Tone.print : null,
        alignment: row ? Alignment.center : Alignment.centerLeft,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            show(o),
            maxLines: 1,
            style: textStyle(
              size: TypeSize.fs13,
              weight: 500,
              height: 1.2,
              color: o == value
                  ? Tone.onSelected
                  : hover
                  ? Tone.print
                  : Tone.silver,
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: textStyle(size: TypeSize.fs15, height: 1.3)),
        const SizedBox(height: Space.s2),
        LayoutBuilder(
          builder: (context, box) {
            final row = box.maxWidth / options.length >= _leastEach;
            return Container(
              clipBehavior: Clip.antiAlias,
              // The choices inside the frame's line, not over it.
              padding: const EdgeInsets.all(1),
              decoration: BoxDecoration(
                border: Border.all(color: Tone.ruleStrong),
                borderRadius: BorderRadius.circular(6),
              ),
              child: row
                  ? Row(children: [for (final o in options) Expanded(child: choice(o, row: true))])
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [for (final o in options) choice(o, row: false)],
                    ),
            );
          },
        ),
      ],
    );
  }
}

class MenuFacts extends StatelessWidget {
  const MenuFacts({super.key, required this.facts});

  final List<(String, String)> facts;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.s4, Space.s1, Space.s4, Space.s3),
    child: Column(
      children: [
        for (final (term, value) in facts)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.s2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    term,
                    style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.3),
                  ),
                ),
                const SizedBox(width: Space.s4),
                Expanded(
                  child: Text(
                    value,
                    textAlign: TextAlign.right,
                    style: textStyle(size: TypeSize.fs15, height: 1.3),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

class MenuHelp extends StatelessWidget {
  const MenuHelp(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s1),
    child: Text(
      text,
      style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
    ),
  );
}

class MenuLink extends StatelessWidget {
  const MenuLink({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Tap(
      onTap: onTap,
      builder: (_, hover) => Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Text(
          label,
          style: textStyle(
            size: TypeSize.fs13,
            weight: 500,
            height: 1.3,
            color: hover ? Tone.print : Tone.silver,
          ).copyWith(decoration: TextDecoration.underline, decorationColor: Tone.silver),
        ),
      ),
    ),
  );
}

class MenuLine extends StatelessWidget {
  const MenuLine({super.key});

  @override
  Widget build(BuildContext context) => Container(
    height: 1,
    color: menuEdge,
    margin: const EdgeInsets.symmetric(vertical: Space.s1),
  );
}

class MenuButton extends StatelessWidget {
  const MenuButton({super.key, required this.label, required this.onTap, this.on = false});

  final String label;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    ring: 0,
    builder: (_, hover) => Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s2, horizontal: Space.s1),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on
            ? Tone.print
            : hover
            ? menuHover
            : null,
        border: Border.all(color: on ? Tone.print : Tone.ruleStrong),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: textStyle(
          size: TypeSize.fs13,
          weight: 500,
          height: 1.2,
          color: on ? Tone.onSelected : Tone.print,
        ),
      ),
    ),
  );
}

// A small on/off switch: filled and to the right when on.
class MenuSwitch extends StatelessWidget {
  const MenuSwitch({super.key, required this.on, required this.label, this.onChange});

  final bool on;
  final String label;
  final ValueChanged<bool>? onChange;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      toggled: on,
      child: Tap(
        onTap: onChange == null ? null : () => onChange!(!on),
        label: '$label ${on ? 'on' : 'off'}',
        ring: 2,
        builder: (_, hover) => AnimatedContainer(
          duration: still ? Duration.zero : const Duration(milliseconds: 140),
          width: 38,
          height: 22,
          padding: const EdgeInsets.all(3),
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          decoration: BoxDecoration(
            color: on ? Tone.print : (hover ? menuHover : null),
            border: Border.all(color: on ? Tone.print : Tone.ruleStrong),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: on ? const Color(0xFF000000) : Tone.silver,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }
}

// A square button with an icon, as high as the controls beside it, for a row or a toolbar with
// little room. Its name is what a screen reader says, and a tooltip where a pointer rests.
class IconBox extends StatelessWidget {
  const IconBox({super.key, required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final button = Tap(
      onTap: onTap,
      label: label,
      builder: (_, hover) => Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Container(
          width: controlHeight,
          height: controlHeight,
          decoration: BoxDecoration(
            color: Tone.control,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: hover && onTap != null ? Tone.print : Tone.controlEdge),
          ),
          child: Icon(icon, size: onTv ? 22 : 20, color: Tone.print),
        ),
      ),
    );
    if (onTv || touchOf(context)) return button;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 500),
      child: button,
    );
  }
}

// One thing a row's "⋯" can do.
class RowMenuItem {
  const RowMenuItem({required this.label, required this.icon, required this.onTap});

  final String label;
  final IconData icon;
  // Null while it can't be done (a check already running).
  final VoidCallback? onTap;
}

// A row's "⋯": what it keeps off the row, under the row's name. A sheet on a phone, a small box
// elsewhere, as Settings' lists are.
Future<void> showRowMenu(
  BuildContext context, {
  required String heading,
  required List<RowMenuItem> items,
}) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  Widget body(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(Space.s5, phone ? 0 : Space.s4, Space.s5, Space.s2),
        child: Text(heading, style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
      ),
      for (final (i, item) in items.indexed)
        Opacity(
          opacity: item.onTap == null ? 0.45 : 1,
          child: Tap(
            autofocus: i == 0 && !phone,
            label: item.label,
            ring: 0,
            onTap: item.onTap == null
                ? null
                : () {
                    Navigator.of(context).pop();
                    item.onTap!();
                  },
            builder: (_, hover) => Container(
              constraints: const BoxConstraints(minHeight: 52),
              color: hover ? Tone.surface3 : null,
              padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
              child: Row(
                children: [
                  Icon(item.icon, size: 22, color: Tone.print),
                  const SizedBox(width: Space.s4),
                  Expanded(
                    child: Text(item.label, style: textStyle(size: TypeSize.fs15, height: 1.3)),
                  ),
                ],
              ),
            ),
          ),
        ),
      const SizedBox(height: Space.s3),
    ],
  );
  if (phone) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(child: SingleChildScrollView(child: body(sheet))),
    );
  }
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: min(360, MediaQuery.sizeOf(dialog).width - 32),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(type: MaterialType.transparency, child: body(dialog)),
      ),
    ),
  );
}
