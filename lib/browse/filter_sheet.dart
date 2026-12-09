// The filter panel, as src/components/FilterMenu.jsx: a side sheet on a PC, a bottom sheet on a
// phone. Choices apply as they're made; the footer button says how many titles they give, and
// closes the panel.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart'
    show InputBorder, InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app.dart';
import '../data/catalogue.dart' as data show Title;
import '../data/filter_memory.dart';
import '../data/filters.dart';
import '../data/library.dart';
import '../data/people.dart' show people;
import '../data/store.dart';
import '../design/smooth_wheel.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../main.dart' show tvOverscan;
import '../shell/router.dart';
import '../shell/window_bar.dart' show buttonsHeight, buttonsWidth, fullscreen;
import 'dropdown.dart';
import 'person_page.dart' show PeopleBox;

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

// The last filters on Movies, Series and Anime, kept beside the store's file.
FilterMemory? _memory;
FilterMemory get filterMemory =>
    _memory ??= FilterMemory(File('${app.store.file.parent.path}/filters.json'));
@visibleForTesting
set filterMemory(FilterMemory memory) => _memory = memory;

final _watched = Expando<bool>();

// Whether the panel shows its less used groups (Length, Seasons, Format, Country, Network,
// Group.more), opened with "More filters". Kept while Watcher runs.
final moreFilters = ValueNotifier<bool>(false);

// Each change made to a list's filters in place (in the panel, with the chips above the results,
// or Clear filters) is kept as that kind's last filters. Opening a list from elsewhere, such as a
// genre's shelf, isn't a choice made here, so it isn't kept.
void keepFilters(AppRouter router) {
  if (_watched[router] ?? false) return;
  _watched[router] = true;
  router.addListener(() {
    if (!router.refined || !browsePaths.contains(router.path)) return;
    final params = router.here.queryParameters;
    filterMemory.keep(kindOf(router.path.substring(1), params), params);
  });
}

// The address a page's filters from last time were brought back to, for the note above its
// results that says so.
Uri? rememberedAt;

// A kind's page opened with no filters of its own takes the ones chosen there last.
void bringBackFilters(AppRouter router) {
  keepFilters(router);
  final before = router.here;
  _bringBack(router);
  if (router.here != before) rememberedAt = router.here;
}

// A kind's page with no filters of its own opens the panel with the ones chosen there last.
void _bringBack(AppRouter router) {
  final place = ListPlace(router);
  if (!place.listing) return;
  final kept = filterMemory.of(kindOf(place.kind, place.params));
  final href = rememberedHref(place.kind, place.params, kept);
  if (href != null) router.go(href, replace: true);
}

Future<void> showFilters(BuildContext context, AppRouter router) {
  keepFilters(router);
  _bringBack(router);
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: const Color(0x00000000),
    transitionDuration: const Duration(milliseconds: 220),
    // A phone keeps the sheet clear of the status bar and the gesture bar, and of the keyboard
    // while a box in the panel has it. A TV keeps it clear of the edges it may crop, as the pages.
    pageBuilder: (context, _, _) {
      final keyboard = MediaQuery.viewInsetsOf(context).bottom;
      return Padding(
        padding: EdgeInsets.only(bottom: keyboard) + (onTv ? tvOverscan : EdgeInsets.zero),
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
      final phone = phoneLayout(MediaQuery.sizeOf(context));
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
}

class _Sheet extends StatelessWidget {
  const _Sheet({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    // The height left above the keyboard, when it's up.
    final room = size.height - MediaQuery.viewInsetsOf(context).bottom;
    // Large text makes the panel longer, so it takes the whole height rather than leaving a
    // strip of dimmed page above it.
    final large = MediaQuery.textScalerOf(context).scale(10) > 10.5;
    // A phone held sideways has little height: the panel takes all of it, so more than one line
    // of filters shows between its header and its footer.
    final short = room < 500;
    return Align(
      alignment: phone ? Alignment.bottomCenter : Alignment.centerRight,
      child: Container(
        width: phone ? size.width : (size.width < 420 ? size.width : 420),
        height: phone ? null : room,
        constraints: BoxConstraints(maxHeight: phone && !large && !short ? room * 0.85 : room),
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
          listenable: Listenable.merge([router, app.library, app.store, moreFilters]),
          builder: (context, _) => FilterPanel(router: router, phone: phone),
        ),
      ),
    );
  }
}

// What's inside the panel. A test hands it the titles and the store; the app's are used
// otherwise.
class FilterPanel extends StatelessWidget {
  const FilterPanel({
    super.key,
    required this.router,
    required this.phone,
    this.rows,
    this.store,
    this.version = 0,
  });

  final AppRouter router;
  final bool phone;
  final List<data.Title>? rows;
  final Store? store;
  final int version;

  @override
  Widget build(BuildContext context) {
    final store = this.store ?? app.store;
    final rows = this.rows ?? app.library.rows;
    // Held sideways, a phone's header and footer take less of its little height.
    final short = phone && MediaQuery.sizeOf(context).height < 500;
    final place = ListPlace(router);
    final kind = place.kind, params = place.params;
    final view = rows == null
        ? null
        : browse(kind, params, store, rows, this.rows == null ? app.library.version : version);
    final state = view?.state ?? readFilters(params);
    final sort = view?.sort ?? defaultSort;
    final found = view?.found;
    final facetList = found == null ? const <Facet>[] : facets(kind, state, found, store);
    final sorts = found == null ? const <Sort>[] : sortsFor(kind, state);
    void close() => Navigator.of(context).pop();
    void change(FilterState next, String nextSort) =>
        router.go(filterHref(kind, params, next, nextSort), replace: place.listing);
    // The less used groups show once asked for, or while one of them has a choice.
    final more = facetList.where((f) => f.group.more).toList();
    final opened = moreFilters.value || more.any((f) => f.chosen.isNotEmpty);
    Widget group(Facet f) => f.group.key == 'decade'
        ? _Group(
            label: f.group.label,
            child: _Years(
              facet: f,
              state: state,
              onYears: (from, to) => change(withYears(state, from, to), sort),
            ),
          )
        : _Group(
            label: f.group.label,
            child: _Chips(
              key: ValueKey(f.group.key),
              facet: f,
              onPick: (value, hold) => change(pick(state, f.group, value, hold: hold), sort),
            ),
          );
    // A phone's type is its chip at the top of search, which Clear all leaves on, as the chips
    // above the results do (chosen_filters.dart).
    final chip = phone && kind == 'all';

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
                  s.value == 'popular' ? 'Popular in ${regionName(store.region)}' : s.label,
                  -1,
                ),
            ],
            chosen: [sort],
            onToggle: (value) => change(state, value),
          ),
        ),
      // People, from the catalogue's people table (person_page.dart).
      if (found != null && people != null)
        _Group(
          label: 'People',
          child: PeopleBox(
            chosen: state['people'] ?? const [],
            any: (state['peoplemode'] ?? const []).contains('any'),
            onChange: (chosen, any) => change({
              ...state,
              'people': chosen,
              'peoplemode': [if (any && chosen.length > 1) 'any'],
            }, sort),
          ),
        ),
      for (final f in facetList)
        if (!f.group.more) group(f),
      if (more.isNotEmpty && opened)
        for (final f in more) group(f)
      else if (more.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.s5),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _Plain(label: 'More filters', onTap: () => moreFilters.value = true),
          ),
        ),
    ];

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): close,
        const SingleActivator(LogicalKeyboardKey.goBack): close,
        const SingleActivator(LogicalKeyboardKey.gameButtonB): close,
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: phone ? MainAxisSize.min : MainAxisSize.max,
        children: [
          Container(
            color: Tone.surface3,
            // On Windows and Linux the window's own buttons are drawn over dialogs, at the top
            // right where Close is: the header starts below them.
            padding: EdgeInsets.fromLTRB(
              Space.s6,
              (short ? Space.s2 : Space.s4) +
                  (!phone && buttonsWidth > 0 && !fullscreen.value ? buttonsHeight : 0),
              Space.s6,
              short ? Space.s2 : Space.s4,
            ),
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
              child: _Scrolled(
                padding: const EdgeInsets.fromLTRB(Space.s6, 0, Space.s6, Space.s6),
                child: _OpensFocused(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (found != null)
                        Padding(
                          padding: const EdgeInsets.only(top: Space.s4),
                          child: Text(
                            handheld || onTv
                                ? 'Hold an option to leave it out.'
                                : 'Hold an option, or right-click it, to leave it out.',
                            style: textStyle(size: TypeSize.fs13, color: Tone.silver),
                          ),
                        ),
                      for (final (i, s) in sections.indexed)
                        if (i == 0) s else ...[Container(height: 1, color: Tone.rule), s],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Container(
            color: Tone.surface3,
            padding: EdgeInsets.symmetric(
              horizontal: Space.s6,
              vertical: short ? Space.s2 : Space.s4,
            ),
            // Side by side, or one above the other when large text on a narrow phone needs it.
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Space.s4,
              runSpacing: Space.s3,
              children: [
                _Plain(
                  label: 'Clear all',
                  onTap:
                      (view?.chosen ?? 0) - (chip ? state['type']!.length : 0) == 0 &&
                          sort == defaultSort
                      ? null
                      : () => router.go(
                          filterHref(kind, params, {
                            ...noFilters(),
                            if (chip) 'type': state['type'] ?? const [],
                          }, defaultSort),
                          replace: place.listing,
                        ),
                ),
                Tap(
                  onTap: close,
                  // As wide as its words, so it sits beside Clear all rather than on a row of its
                  // own.
                  builder: (_, _) => Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: Space.s6),
                    decoration: BoxDecoration(
                      color: Tone.print,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Center(
                      widthFactor: 1,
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
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// The panel's choices, scrolled as a page is: a wheel's notches glide (smooth_wheel.dart).
class _Scrolled extends StatefulWidget {
  const _Scrolled({required this.padding, required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  State<_Scrolled> createState() => _ScrolledState();
}

class _ScrolledState extends State<_Scrolled> {
  final scroll = SmoothWheelController();

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SingleChildScrollView(controller: scroll, padding: widget.padding, child: widget.child);
}

// Opened with a keyboard or a remote, the panel starts on its first group, so the arrows move
// through its options straight away. Opened by touch or the mouse, nothing takes the focus.
class _OpensFocused extends StatefulWidget {
  const _OpensFocused({required this.child});

  final Widget child;

  @override
  State<_OpensFocused> createState() => _OpensFocusedState();
}

class _OpensFocusedState extends State<_OpensFocused> {
  final node = FocusNode(skipTraversal: true, canRequestFocus: false);
  late bool done = FocusManager.instance.highlightMode != FocusHighlightMode.traditional;

  @override
  void dispose() {
    node.dispose();
    super.dispose();
  }

  // The first thing that can be pressed. Until the catalogue is in there may be none, so each
  // redraw tries again until one is found.
  void settle() {
    if (!mounted || done) return;
    for (final n in node.traversalDescendants) {
      if (n.context?.findAncestorWidgetOfExactType<FocusableActionDetector>() != null) {
        done = true;
        n.requestFocus();
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!done) WidgetsBinding.instance.addPostFrameCallback((_) => settle());
    return Focus(focusNode: node, child: widget.child);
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
    // Each holds one dropdown, whose height differs on a phone, so the label is centred on it.
    child: Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(label, style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.2)),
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

// A one-line box in the panel: the years, or a name to find among a long list's options. The
// arrows leave it for the options around it, as a remote needs.
class _Box extends StatelessWidget {
  const _Box({
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.focus,
    this.width,
    this.year = false,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final FocusNode? focus;
  final double? width;
  // Takes four figures and no more.
  final bool year;

  @override
  Widget build(BuildContext context) {
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    return Container(
      width: width,
      height: bigTargets ? touchTarget : 40,
      padding: const EdgeInsets.symmetric(horizontal: Space.s3),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Tone.controlEdge),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ArrowsLeave(
          child: TextField(
            controller: controller,
            focusNode: focus,
            onChanged: onChanged,
            keyboardType: year ? TextInputType.number : null,
            inputFormatters: year
                ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)]
                : null,
            cursorColor: Tone.print,
            cursorWidth: 1,
            style: style,
            decoration: InputDecoration(
              isCollapsed: true,
              border: InputBorder.none,
              hintText: hint,
              hintStyle: style.copyWith(color: Tone.silver),
            ),
          ),
        ),
      ),
    );
  }
}

// The years as a range, from and to, either end open, with the decades as quick picks.
class _Years extends StatefulWidget {
  const _Years({required this.facet, required this.state, required this.onYears});

  final Facet facet;
  final FilterState state;
  final void Function(int? from, int? to) onYears;

  @override
  State<_Years> createState() => _YearsState();
}

class _YearsState extends State<_Years> {
  final from = TextEditingController(), to = TextEditingController();
  final fromFocus = FocusNode(), toFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    show();
    fromFocus.addListener(settle);
    toFocus.addListener(settle);
  }

  @override
  void didUpdateWidget(_Years old) {
    super.didUpdateWidget(old);
    show();
  }

  @override
  void dispose() {
    from.dispose();
    to.dispose();
    fromFocus.dispose();
    toFocus.dispose();
    super.dispose();
  }

  // The boxes say what the address does, except one being typed in.
  void show() {
    final years = yearsOf(widget.state);
    final (a, b) = ('${years?.from ?? ''}', '${years?.to ?? ''}');
    if (!fromFocus.hasFocus && from.text != a) from.text = a;
    if (!toFocus.hasFocus && to.text != b) to.text = b;
  }

  static bool _whole(String text) => text.isEmpty || text.length == 4;

  // A year applies once its box holds all four figures, or is emptied.
  void typed(String _) {
    if (!_whole(from.text) || !_whole(to.text)) return;
    final f = int.tryParse(from.text), t = int.tryParse(to.text);
    final years = yearsOf(widget.state);
    if (f != years?.from || t != years?.to) widget.onYears(f, t);
  }

  // Leaving a box with part of a year in it puts back the year chosen.
  void settle() {
    if (!fromFocus.hasFocus && !toFocus.hasFocus) setState(show);
  }

  @override
  Widget build(BuildContext context) {
    final lit = decadeOf(widget.state);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _Box(
              controller: from,
              focus: fromFocus,
              hint: 'From',
              width: 96,
              year: true,
              onChanged: typed,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.s3),
              child: Text(
                'to',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
            ),
            _Box(
              controller: to,
              focus: toFocus,
              hint: 'To',
              width: 96,
              year: true,
              onChanged: typed,
            ),
          ],
        ),
        const SizedBox(height: Space.s3),
        Wrap(
          spacing: Space.s2,
          runSpacing: Space.s2,
          children: [
            for (final o in widget.facet.options)
              _Chip(
                label: o.label,
                number: o.count,
                on: o.value == lit,
                dim: o.count == 0,
                onTap: () {
                  final decade = int.parse(o.value);
                  o.value == lit ? widget.onYears(null, null) : widget.onYears(decade, decade + 9);
                },
              ),
          ],
        ),
      ],
    );
  }
}

const _nouns = {
  'genre': 'genres',
  'country': 'countries',
  'language': 'languages',
  'network': 'networks',
};

// Options as raised buttons, in the group's order: the most used first, for the long ones. A
// long list shows its first few and those chosen, with "more" for the rest, and a box to find
// one by name.
class _Chips extends StatefulWidget {
  const _Chips({super.key, required this.facet, required this.onPick});

  final Facet facet;
  final void Function(String value, bool hold) onPick;

  @override
  State<_Chips> createState() => _ChipsState();
}

class _ChipsState extends State<_Chips> {
  static const _few = 8, _step = 40, _long = 12, _found = 60;
  int limit = _few;
  final query = TextEditingController();

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.facet;
    final long = f.options.length > _long;
    final chosen = {for (final v in f.chosen) plainValue(v)};
    final q = query.text.trim().toLowerCase();
    final shown = q.isNotEmpty
        ? f.options.where((o) => o.label.toLowerCase().contains(q)).take(_found).toList()
        : !long
        ? f.options
        : [
            for (final (i, o) in f.options.indexed)
              if (i < limit || chosen.contains(o.value)) o,
          ];
    final hidden = q.isEmpty ? f.options.length - shown.length : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (long) ...[
          _Box(
            controller: query,
            hint: 'Search ${_nouns[f.group.key] ?? f.group.label.toLowerCase()}',
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: Space.s3),
        ],
        if (shown.isEmpty && q.isNotEmpty)
          Text(
            'Nothing matches "${query.text.trim()}"',
            style: textStyle(size: TypeSize.fs15, color: Tone.silver),
          )
        else
          Wrap(
            spacing: Space.s2,
            runSpacing: Space.s2,
            children: [
              if (f.group.single)
                _Chip(
                  label: 'Anything',
                  on: f.chosen.isEmpty,
                  onTap: () => widget.onPick('', false),
                ),
              for (final o in shown)
                _Chip(
                  label: o.label,
                  number: o.count,
                  on: f.chosen.contains(o.value),
                  left: f.chosen.contains(leftOut(o.value)),
                  dim: o.count == 0,
                  onTap: () => widget.onPick(o.value, false),
                  onHold: () => widget.onPick(o.value, true),
                ),
              if (hidden > 0)
                _Chip(
                  label: '+${count(hidden)} more',
                  on: false,
                  quiet: true,
                  onTap: () => setState(() => limit += _step),
                ),
            ],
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
    this.left = false,
    this.dim = false,
    this.onHold,
  });

  final String label;
  final int? number;
  // Chosen; or left out ("not" this), shown struck through.
  final bool on, left;
  // `dim`: it would give nothing with the other choices as they are.
  final bool quiet, dim;
  final VoidCallback onTap;
  final VoidCallback? onHold;

  // A phone's are a finger's height.
  static bool _tall(BuildContext context) => phoneLayout(MediaQuery.sizeOf(context));

  // Checked for a screen reader, outside the tap, whose label stands for what's inside it.
  @override
  Widget build(BuildContext context) => Semantics(
    checked: on || left,
    child: Tap(
      onTap: onTap,
      onHold: onHold,
      label: left ? 'Not $label' : null,
      builder: (context, hover) => Semantics(
        selected: on || left,
        child: Opacity(
          opacity: dim && !on && !left ? 0.4 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: ease,
            constraints: BoxConstraints(minHeight: _tall(context) ? touchTarget : 36),
            transform: Matrix4.translationValues(0, hover && !on && !left ? -1 : 0, 0),
            padding: EdgeInsets.symmetric(horizontal: Space.s3, vertical: _tall(context) ? 13 : 7),
            decoration: BoxDecoration(
              color: on
                  ? Tone.print
                  : quiet || left
                  ? const Color(0x00000000)
                  : hover
                  ? Tone.controlHover
                  : Tone.control,
              // A capsule, as every other chip is.
              borderRadius: BorderRadius.circular(touchTarget),
              border: Border.all(color: on || left ? Tone.print : Tone.controlEdge),
              boxShadow: on || quiet || left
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
                style:
                    textStyle(
                      size: TypeSize.fs15,
                      weight: 500,
                      height: 1.3,
                      color: on
                          ? Tone.onSelected
                          : quiet
                          ? Tone.silver
                          : Tone.print,
                    ).copyWith(
                      decoration: left ? TextDecoration.lineThrough : TextDecoration.none,
                      decorationColor: Tone.print,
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
        ),
      ),
    ),
  );
}
