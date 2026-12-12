// The Licences page, in Watcher's own look: the credits the film data and the engine ask for,
// then everything Watcher is built with, each opening to its licence. It opens over the pages
// with its own bar (Back, and the window's buttons), and Back, Escape or a remote's Back close it.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../input/moves.dart' show scrollInstead;
import '../main.dart' show tvOverscan;
import 'page_frame.dart';
import 'settings_page.dart' show credits;
import 'window_bar.dart';

Future<void> showLicences(BuildContext context, {String version = ''}) =>
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        settings: const RouteSettings(name: '/licences'),
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (_, _, _) => LicencesPage(version: version),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );

// Each package's licences, the packages in name order, gathered from Flutter's registry (with
// the engine's, the fonts' and the rest that licences.dart adds).
Future<List<(String, List<LicenseEntry>)>> gatherLicences() async {
  final by = <String, List<LicenseEntry>>{};
  await for (final entry in LicenseRegistry.licenses) {
    for (final p in entry.packages) {
      by.putIfAbsent(p, () => []).add(entry);
    }
  }
  final names = by.keys.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return [for (final n in names) (n, by[n]!)];
}

class LicencesPage extends StatefulWidget {
  const LicencesPage({super.key, this.version = ''});

  final String version;

  @override
  State<LicencesPage> createState() => _LicencesPageState();
}

class _LicencesPageState extends State<LicencesPage> {
  late final Future<List<(String, List<LicenseEntry>)>> all = gatherLicences();
  // The packages opened to their licence.
  final open = <String>{};
  final scroll = ScrollController();
  // The pages' own stepping, given back as this closes.
  bool Function(TraversalDirection way)? _before;

  @override
  void initState() {
    super.initState();
    // A licence opened is text with nothing to focus in it: Up or Down with nowhere to move the
    // focus scrolls this page on, so a remote reads past its first screen.
    _before = scrollInstead;
    scrollInstead = step;
  }

  @override
  void dispose() {
    if (scrollInstead == step) scrollInstead = _before;
    scroll.dispose();
    super.dispose();
  }

  bool step(TraversalDirection way) {
    if (!mounted || !scroll.hasClients) return false;
    final p = scroll.position;
    final by = p.viewportDimension * 0.4 * (way == TraversalDirection.down ? 1 : -1);
    final to = (p.pixels + by).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (to == p.pixels) return false;
    unawaited(scroll.animateTo(to, duration: const Duration(milliseconds: 160), curve: ease));
    return true;
  }

  void leave() => unawaited(Navigator.of(context).maybePop());

  @override
  Widget build(BuildContext context) {
    final silver = textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.5);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.version.isNotEmpty) ...[
          Text('Watcher ${widget.version}', style: textStyle(weight: 600, height: 1.3)),
          const SizedBox(height: Space.s3),
        ],
        for (final part in credits.split('\n\n')) ...[
          Text(part, style: silver),
          const SizedBox(height: Space.s3),
        ],
        const SizedBox(height: Space.s8),
        Text('Built with', style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s4),
        FutureBuilder<List<(String, List<LicenseEntry>)>>(
          future: all,
          builder: (context, found) {
            final list = found.data;
            if (list == null) {
              return Text(
                found.hasError ? 'The licences couldn’t be read.' : 'Reading…',
                style: silver,
              );
            }
            return Container(
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: Tone.rule)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (name, entries) in list)
                    _Package(
                      name: name,
                      entries: entries,
                      open: open.contains(name),
                      onTap: () =>
                          setState(() => open.contains(name) ? open.remove(name) : open.add(name)),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
    return Material(
      color: Tone.screen,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.gameButtonB) {
            leave();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        // On a TV, clear of the edges it may crop, as every other page is.
        child: SafeArea(
          minimum: onTv ? tvOverscan : EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The bar: Back, a strip to move the window by, and the window's buttons.
              SizedBox(
                height: 64,
                child: Stack(
                  children: [
                    const Positioned.fill(child: WindowDrag()),
                    Positioned(
                      left: edge(MediaQuery.sizeOf(context).width) - Space.s3,
                      top: 10,
                      child: Tap(
                        onTap: leave,
                        label: 'Back',
                        builder: (_, hover) => SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(
                            Icons.arrow_back,
                            size: 24,
                            color: hover ? Tone.print : Tone.print.withValues(alpha: 0.85),
                          ),
                        ),
                      ),
                    ),
                    const Positioned(top: 0, right: 0, child: WindowButtons()),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: scroll,
                  child: SingleColumnPage(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: Space.s24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const PageHeading(title: 'Licences', phoneTitle: true),
                          PageColumn(width: singleColumnWidth, child: content),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// A package in the list: its name and how many licences, opening to their text.
class _Package extends StatelessWidget {
  const _Package({
    required this.name,
    required this.entries,
    required this.open,
    required this.onTap,
  });

  final String name;
  final List<LicenseEntry> entries;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: Tone.rule)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Tap(
          onTap: onTap,
          label: name,
          ring: 0,
          builder: (_, hover) => Container(
            constraints: const BoxConstraints(minHeight: 52),
            color: hover ? Tone.surface1 : null,
            padding: const EdgeInsets.symmetric(horizontal: Space.s2, vertical: Space.s2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    name,
                    style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.3),
                  ),
                ),
                Text(
                  entries.length == 1 ? '1 licence' : '${entries.length} licences',
                  style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
                ),
                const SizedBox(width: Space.s2),
                Icon(open ? Icons.expand_less : Icons.expand_more, size: 22, color: Tone.silver),
              ],
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.s2, Space.s2, Space.s2, Space.s6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, entry) in entries.indexed) ...[
                  if (i > 0)
                    Container(
                      height: 1,
                      margin: const EdgeInsets.symmetric(vertical: Space.s4),
                      color: Tone.rule,
                    ),
                  for (final p in entry.paragraphs)
                    Padding(
                      padding: EdgeInsets.only(
                        left: p.indent == LicenseParagraph.centeredIndent ? 0 : p.indent * 16.0,
                        bottom: Space.s2,
                      ),
                      child: Text(
                        p.text,
                        textAlign: p.indent == LicenseParagraph.centeredIndent
                            ? TextAlign.center
                            : TextAlign.start,
                        style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.5),
                      ),
                    ),
                ],
              ],
            ),
          ),
      ],
    ),
  );
}
