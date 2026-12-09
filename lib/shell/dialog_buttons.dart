// A question's buttons, as dialogs on computers have them: side by side at the right, the way
// out first and the thing asked for last ("Cancel", "Sign out"), each as wide as its words and
// the one control height. A narrow phone with large text drops one under the other.
import 'package:flutter/widgets.dart';

import '../design/tap.dart';
import '../design/tokens.dart';

class DialogButtons extends StatelessWidget {
  const DialogButtons({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: Wrap(
      alignment: WrapAlignment.end,
      spacing: Space.s3,
      runSpacing: Space.s3,
      children: children,
    ),
  );
}

// One of them: a pill, filled for the thing asked for.
class DialogButton extends StatelessWidget {
  const DialogButton({super.key, required this.label, this.onTap, this.primary = false});

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: Container(
        height: controlHeight,
        padding: const EdgeInsets.symmetric(horizontal: Space.s5),
        decoration: BoxDecoration(
          color: primary ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(controlHeight / 2),
          border: primary ? null : Border.all(color: hover ? Tone.print : Tone.controlEdge),
        ),
        // As wide as the words: a box that only centres would stretch to the whole row.
        child: Center(
          widthFactor: 1,
          child: Text(
            label,
            style: textStyle(
              weight: 600,
              height: 1.2,
              color: primary ? Tone.onSelected : Tone.print,
            ),
          ),
        ),
      ),
    ),
  );
}
