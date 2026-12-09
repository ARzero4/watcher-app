// A page or a part of one with nothing in it yet: an icon, one line saying so, perhaps something
// to do about it, with a few stars in the black around them (stars.dart; never behind the words,
// none on phones).
import 'package:flutter/widgets.dart';

import 'stars.dart';
import 'tap.dart';
import 'tokens.dart';

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.text,
    this.action,
    this.onAction,
    this.seed = 11,
    this.minHeight = 320,
  });

  final IconData icon;
  // One line: what isn't here, in the page's own words.
  final String text;
  // A button under it ("Browse films"), shown when both are given.
  final String? action;
  final VoidCallback? onAction;
  // Which stars, so the same page keeps the same sky.
  final int seed;
  // The least it stands, the stars filling it.
  final double minHeight;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: minHeight),
    child: StarField(
      seed: seed,
      twinkle: true,
      child: Padding(
        padding: const EdgeInsets.all(Space.s6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: Tone.silver),
              const SizedBox(height: Space.s4),
              Text(
                text,
                textAlign: TextAlign.center,
                style: textStyle(color: Tone.silver, height: 1.4),
              ),
              if (action != null && onAction != null) ...[
                const SizedBox(height: Space.s5),
                FilterButton(label: action!, onTap: onAction),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
