// What a list's filters have chosen, above its results: a chip for each choice, with an x to take
// it off, and Clear all. Search's type is lit in its own chips (a phone's at the top, a computer's
// kind chips with their counts), so it isn't shown again here, and Clear all keeps it.
import 'package:material_ui/material_ui.dart' show Icon, Icons;
import 'package:flutter/widgets.dart';

import '../data/filters.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';
import 'filter_sheet.dart' show keepFilters, rememberedAt;

class ChosenFilters extends StatelessWidget {
  const ChosenFilters({super.key, required this.router, required this.kind, required this.view});

  final AppRouter router;
  // The page's own kind, as in its address: "all" for search.
  final String kind;
  final Browsed view;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // The type is a lit chip already on search: a phone's in its bar, a computer's in the kind
    // chips above (KindChips).
    final chip = kind == 'all' && (phoneLayout(MediaQuery.sizeOf(context)) || view.q.isNotEmpty);
    final choices = choicesOf(view, withType: !chip);
    if (choices.isEmpty) return const SizedBox.shrink();
    keepFilters(router);
    final params = router.here.queryParameters;
    void go(FilterState state, String sort) =>
        router.go(filterHref(kind, params, state, sort), replace: true);
    final g = gutter(width);
    return Padding(
      padding: EdgeInsets.fromLTRB(g, 0, g, Space.s5),
      child: Wrap(
        spacing: Space.s2,
        runSpacing: Space.s2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          // Brought back from the last visit: said so, and Clear all takes them off.
          if (router.here == rememberedAt)
            Padding(
              padding: const EdgeInsets.only(right: Space.s2),
              child: Text(
                'Filters from last time:',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.2),
              ),
            ),
          for (final c in choices)
            _Chosen(
              choice: c,
              onRemove: () => go(without(view.state, c), c.key == 'sort' ? defaultSort : view.sort),
            ),
          _ClearAll(
            onTap: () =>
                go({...noFilters(), if (chip) 'type': view.state['type'] ?? const []}, defaultSort),
          ),
        ],
      ),
    );
  }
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
      label: 'Remove ${c.left ? 'not ' : ''}${c.label}',
      builder: (_, hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        curve: ease,
        height: controlHeight,
        padding: const EdgeInsets.only(left: Space.s3, right: Space.s2),
        decoration: BoxDecoration(
          color: hover ? Tone.controlHover : Tone.control,
          borderRadius: BorderRadius.circular(controlHeight / 2),
          border: Border.all(color: c.left || hover ? Tone.print : Tone.controlEdge),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              c.label,
              style: textStyle(size: TypeSize.fs15, weight: 600, height: 1).copyWith(
                decoration: c.left ? TextDecoration.lineThrough : TextDecoration.none,
                decorationColor: Tone.print,
              ),
            ),
            const SizedBox(width: Space.s1),
            Icon(Icons.close, size: 16, color: hover ? Tone.print : Tone.silver),
          ],
        ),
      ),
    );
  }
}

class _ClearAll extends StatelessWidget {
  const _ClearAll({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.s2, vertical: Space.s2),
      child: Text(
        'Clear all',
        style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.2).copyWith(
          decoration: TextDecoration.underline,
          decorationColor: hover ? Tone.print : Tone.ruleStrong,
        ),
      ),
    ),
  );
}
