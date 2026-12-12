// What a list's filters have chosen, as chips in its toolbar: one for each choice, with an x to
// take it off, and Clear after them. On All the type is lit in the toolbar's own type chips, so
// it isn't shown again here (unless more than one type is chosen), and Clear keeps it. The sort
// has its own place in the toolbar, so it isn't a chip either; Clear puts it back too, and says so.
import 'package:material_ui/material_ui.dart' show Icon, Icons;
import 'package:flutter/widgets.dart';

import '../data/filters.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';

// Whether the type chips light the type chosen: on All, with just one type.
bool typeLit(String kind, Browsed view) {
  final type = view.active['type'] ?? const <String>[];
  return kind == 'all' && type.length == 1;
}

// The choices shown as chips, for the toolbar and for Filter's count.
List<Choice> chosenOf(String kind, Browsed view) => [
  for (final c in choicesOf(view, withType: !typeLit(kind, view)))
    if (c.key != 'sort') c,
];

// The chips, then Clear; none when nothing is chosen. [kind] is the page's own, as in its
// address: "all" for search.
List<Widget> chosenChips({required AppRouter router, required String kind, required Browsed view}) {
  final choices = chosenOf(kind, view);
  if (choices.isEmpty) return const [];
  final params = router.here.queryParameters;
  void go(FilterState state, String sort) =>
      router.go(filterHref(kind, params, state, sort), replace: true);
  final keepType = typeLit(kind, view);
  return [
    for (final c in choices)
      _Chosen(choice: c, onRemove: () => go(without(view.state, c), view.sort)),
    _Clear(
      onTap: () =>
          go({...noFilters(), if (keepType) 'type': view.state['type'] ?? const []}, defaultSort),
      sorted: view.sort != defaultSort,
    ),
  ];
}

class _Chosen extends StatelessWidget {
  const _Chosen({required this.choice, required this.onRemove});

  final Choice choice;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = choice;
    return Tap(
      onTap: onRemove,
      label: 'Remove ${c.label}',
      builder: (_, hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: ease,
        height: controlHeight,
        padding: const EdgeInsets.only(left: Space.s4, right: Space.s3),
        decoration: BoxDecoration(
          color: hover ? Tone.controlHover : Tone.control,
          borderRadius: BorderRadius.circular(controlHeight / 2),
          border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              c.label,
              maxLines: 1,
              softWrap: false,
              style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.2),
            ),
            const SizedBox(width: Space.s1),
            Icon(Icons.close, size: 16, color: hover ? Tone.print : Tone.silver),
          ],
        ),
      ),
    );
  }
}

class _Clear extends StatelessWidget {
  const _Clear({required this.onTap, this.sorted = false});

  final VoidCallback onTap;
  // A sort other than the list's own is chosen, which Clear puts back as well.
  final bool sorted;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: sorted ? 'Clear filters and sort' : 'Clear filters',
    builder: (_, hover) => Container(
      height: controlHeight,
      padding: const EdgeInsets.symmetric(horizontal: Space.s2),
      alignment: Alignment.center,
      child: Text(
        'Clear',
        maxLines: 1,
        softWrap: false,
        style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.2).copyWith(
          decoration: TextDecoration.underline,
          decorationColor: hover ? Tone.print : Tone.ruleStrong,
        ),
      ),
    ),
  );
}
