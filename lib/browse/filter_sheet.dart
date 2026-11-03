// The filter panel, as src/components/FilterMenu.jsx: a side sheet on a PC, a bottom sheet on a
// phone. Choices apply as they're made; the footer button just closes the panel.
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../app.dart';
import '../data/filters.dart';
import '../data/library.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';
import 'dropdown.dart';

// On Movies, Series or Anime, search and filters work on that kind; anywhere else they open All.
class ListPlace {
  ListPlace(AppRouter router)
    : listing = browsePaths.contains(router.path),
      kind = browsePaths.contains(router.path) ? router.path.substring(1) : 'all',
      params = browsePaths.contains(router.path) ? router.here.queryParameters : const {};

  final bool listing;
  final String kind;
  final Map<String, String> params;
}

Future<void> showFilters(BuildContext context, AppRouter router) => showGeneralDialog(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Close',
  barrierColor: const Color(0x00000000),
  transitionDuration: const Duration(milliseconds: 220),
  // A phone keeps the sheet clear of the status bar and the gesture bar, and of the keyboard
  // while a box in the panel has it.
  pageBuilder: (context, _, _) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SafeArea(
        left: bigTargets,
        top: bigTargets,
        right: bigTargets,
        bottom: bigTargets && keyboard == 0,
        child: _Sheet(router: router),
      ),
    );
  },
  transitionBuilder: (context, animation, _, child) {
    final phone = MediaQuery.sizeOf(context).width <= phoneWidth;
    final curved = CurvedAnimation(parent: animation, curve: ease);
    return AnimatedBuilder(
      animation: curved,
      builder: (_, sheet) => Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 4 * curved.value, sigmaY: 4 * curved.value),
                child: ColoredBox(color: Tone.veil.withValues(alpha: 0.6 * curved.value)),
              ),
            ),
          ),
          FractionalTranslation(
            translation: phone ? Offset(0, 1 - curved.value) : Offset(1 - curved.value, 0),
            child: sheet,
          ),
        ],
      ),
      child: child,
    );
  },
);

class _Sheet extends StatelessWidget {
  const _Sheet({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = size.width <= phoneWidth;
    // The height left above the keyboard, when it's up.
    final room = size.height - MediaQuery.viewInsetsOf(context).bottom;
    // Large text makes the panel longer, so it takes the whole height rather than leaving a
    // strip of dimmed page above it.
    final large = MediaQuery.textScalerOf(context).scale(10) > 10.5;
    return Align(
      alignment: phone ? Alignment.bottomCenter : Alignment.centerRight,
      child: Container(
        width: phone ? size.width : (size.width < 420 ? size.width : 420),
        height: phone ? null : room,
        constraints: BoxConstraints(maxHeight: phone && !large ? room * 0.85 : room),
        decoration: BoxDecoration(
          color: Tone.surface2,
          border: phone
              ? const Border(top: BorderSide(color: Tone.edgeTop))
              : const Border(left: BorderSide(color: Tone.edgeTop)),
          boxShadow: const [
            BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.6), offset: Offset(0, 24), blurRadius: 64),
          ],
        ),
        child: ListenableBuilder(
          listenable: Listenable.merge([router, app.library, app.store]),
          builder: (context, _) => _Panel(router: router, phone: phone),
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.router, required this.phone});

  final AppRouter router;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final place = ListPlace(router);
    final kind = place.kind, params = place.params;
    final rows = app.library.rows;
    final view = rows == null ? null : browse(kind, params, app.store, rows, app.library.version);
    final state = view?.state ?? readFilters(params);
    final sort = view?.sort ?? defaultSort;
    final found = view?.found;
    final facetList = found == null ? const <Facet>[] : facets(kind, state, found, app.store);
    final sorts = found == null ? const <Sort>[] : sortsFor(kind, state);
    void close() => Navigator.of(context).pop();
    void change(FilterState next, String nextSort) =>
        router.go(filterHref(kind, params, next, nextSort), replace: place.listing);
    void toggle(Facet f, String value) {
      final current = state[f.group.key]!;
      final next = f.group.single
          ? (value.isEmpty ? const <String>[] : [value])
          : current.contains(value)
          ? current.where((v) => v != value).toList()
          : [...current, value];
      change({...state, f.group.key: next}, sort);
    }

    final sections = <Widget>[
      if (found == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.s5),
          child: Text('Loading the catalogue…', style: textStyle(color: Tone.silver)),
        ),
      if (sorts.length > 1)
        _Setting(
          label: 'Sort by',
          child: Dropdown(
            label: 'Sort by',
            single: true,
            options: [
              for (final s in sorts)
                Option(
                  s.value,
                  s.value == 'popular' ? 'Popular in ${regionName(app.store.region)}' : s.label,
                  -1,
                ),
            ],
            chosen: [sort],
            onToggle: (value) => change(state, value),
          ),
        ),
      for (final f in facetList)
        if (f.group.key == 'decade' || f.group.key == 'country')
          _Setting(
            label: f.group.label,
            child: Dropdown(
              label: f.group.label,
              any: f.group.key == 'decade' ? 'Any decade' : 'Any country',
              noun: f.group.key == 'decade' ? 'decades' : 'countries',
              searchable: f.group.key == 'country',
              options: _ordered(f),
              chosen: f.chosen,
              onToggle: (v) => toggle(f, v),
            ),
          )
        else
          _Group(
            label: f.group.label,
            child: _Chips(facet: f, onToggle: (v) => toggle(f, v)),
          ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: phone ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Container(
          color: Tone.surface3,
          padding: const EdgeInsets.symmetric(horizontal: Space.s6, vertical: Space.s4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Filter and sort',
                style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
              ),
              _Plain(label: 'Close', onTap: close),
            ],
          ),
        ),
        Flexible(
          fit: phone ? FlexFit.loose : FlexFit.tight,
          child: ShaderMask(
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Color(0x00000000),
                Color(0xFF000000),
                Color(0xFF000000),
                Color(0x00000000),
              ],
              stops: [0, 20 / r.height, 1 - 20 / r.height, 1],
            ).createShader(r),
            blendMode: BlendMode.dstIn,
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(Space.s6, 0, Space.s6, Space.s6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, s) in sections.indexed)
                    if (i == 0) s else ...[Container(height: 1, color: Tone.rule), s],
                ],
              ),
            ),
          ),
        ),
        Container(
          color: Tone.surface3,
          padding: const EdgeInsets.symmetric(horizontal: Space.s6, vertical: Space.s4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _Plain(
                label: 'Clear all',
                onTap: (view?.chosen ?? 0) == 0 && sort == defaultSort
                    ? null
                    : () => router.go(
                        filterHref(kind, params, noFilters(), defaultSort),
                        replace: place.listing,
                      ),
              ),
              Tap(
                onTap: close,
                builder: (_, _) => Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: Space.s6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Tone.print,
                    borderRadius: BorderRadius.circular(2),
                  ),
                  child: Text(
                    view == null
                        ? 'Loading…'
                        : view.results.isEmpty
                        ? 'Nothing matches'
                        : 'Show ${count(view.results.length)} title${view.results.length == 1 ? '' : 's'}',
                    style: textStyle(weight: 600, color: Tone.screen, height: 1.2),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Decades newest first; countries chosen first, then most common.
  List<Option> _ordered(Facet f) {
    if (f.group.key == 'decade') return f.options.reversed.toList();
    return [...f.options]..sort((a, b) {
      final chosen = (f.chosen.contains(b.value) ? 1 : 0) - (f.chosen.contains(a.value) ? 1 : 0);
      return chosen != 0 ? chosen : b.count - a.count;
    });
  }
}

class _Plain extends StatelessWidget {
  const _Plain({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.s2),
      child: Text(
        label,
        style: textStyle(weight: 500, height: 1.2, color: onTap == null ? Tone.silver : Tone.print)
            .copyWith(
              decoration: onTap == null ? TextDecoration.none : TextDecoration.underline,
              decorationColor: hover ? Tone.print : Tone.ruleStrong,
            ),
      ),
    ),
  );
}

class _Setting extends StatelessWidget {
  const _Setting({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.s5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 92,
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(label, style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.2)),
          ),
        ),
        const SizedBox(width: Space.s4),
        Expanded(child: child),
      ],
    ),
  );
}

class _Group extends StatelessWidget {
  const _Group({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.s5),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: textStyle(weight: 600, height: 1.2)),
        const SizedBox(height: Space.s3),
        child,
      ],
    ),
  );
}

// Raised buttons, biggest first; chosen ones always show, the rest after "more".
class _Chips extends StatefulWidget {
  const _Chips({required this.facet, required this.onToggle});

  final Facet facet;
  final ValueChanged<String> onToggle;

  @override
  State<_Chips> createState() => _ChipsState();
}

class _ChipsState extends State<_Chips> {
  bool all = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.facet;
    final genre = f.group.key == 'genre';
    final options = genre ? ([...f.options]..sort((a, b) => b.count - a.count)) : f.options;
    final shown = all || !genre
        ? options
        : [
            for (final (i, o) in options.indexed)
              if (i < 8 || f.chosen.contains(o.value)) o,
          ];
    final hidden = options.length - shown.length;
    return Wrap(
      spacing: Space.s2,
      runSpacing: Space.s2,
      children: [
        if (f.group.single)
          _Chip(label: 'Anything', on: f.chosen.isEmpty, onTap: () => widget.onToggle('')),
        for (final o in shown)
          _Chip(
            label: o.label,
            number: o.count,
            on: f.chosen.contains(o.value),
            onTap: () => widget.onToggle(o.value),
          ),
        if (hidden > 0)
          _Chip(
            label: '+$hidden more',
            on: false,
            quiet: true,
            onTap: () => setState(() => all = true),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.on,
    required this.onTap,
    this.number,
    this.quiet = false,
  });

  final String label;
  final int? number;
  final bool on, quiet;
  final VoidCallback onTap;

  // A phone's are a finger's height.
  static bool _tall(BuildContext context) => MediaQuery.sizeOf(context).width <= phoneWidth;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (context, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: ease,
      constraints: BoxConstraints(minHeight: _tall(context) ? touchTarget : 36),
      transform: Matrix4.translationValues(0, hover && !on ? -1 : 0, 0),
      padding: EdgeInsets.symmetric(horizontal: Space.s3, vertical: _tall(context) ? 13 : 7),
      decoration: BoxDecoration(
        color: on
            ? Tone.print
            : quiet
            ? const Color(0x00000000)
            : hover
            ? Tone.controlHover
            : Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: on ? Tone.print : Tone.controlEdge),
        boxShadow: on || quiet
            ? const []
            : const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, 0.45),
                  offset: Offset(0, 3),
                  blurRadius: 8,
                ),
              ],
      ),
      child: Text.rich(
        TextSpan(
          text: label,
          style: textStyle(
            size: TypeSize.fs15,
            weight: 500,
            height: 1.3,
            color: on
                ? Tone.onSelected
                : quiet
                ? Tone.silver
                : Tone.print,
          ),
          children: [
            if (number != null)
              TextSpan(
                text: '  ${count(number!)}',
                style: textStyle(
                  size: TypeSize.fs13,
                  height: 1.3,
                  color: on ? Tone.onSelectedQuiet : Tone.silver,
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
