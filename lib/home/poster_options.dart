// A poster's own options, floating over it: a long press on a phone, a held OK on a remote or a
// right click on a computer. Play or Resume, My list, Download, Details, Trailer, Mark as watched;
// a folder has Open and My list; a card in Continue watching can leave it. Nothing changes until
// one is picked, so a press held by mistake does nothing.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/store.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveChosen;
import '../player/streams.dart' show watchHref;
import '../shell/router.dart';

class PosterOption {
  const PosterOption(this.label, this.icon, this.onPick, {this.on = false});

  final String label;
  final IconData icon;
  final VoidCallback onPick;
  // Ticked, as My list is when the title is in it.
  final bool on;
}

// Where a title plays from: the episode or place it was left at, else its start. Null for a
// series not started, which is chosen on its page.
String? playHrefOf(data.Title m, [Store? given]) {
  final store = given ?? app.store;
  if (!m.series) return '/watch/${m.slug}';
  final left = store.continueWatching.where((e) => e['slug'] == m.slug).firstOrNull;
  final ep = left?['ep'] as String?;
  return ep == null ? null : watchHref(m.slug, ep);
}

// The options for one card. [inContinue]: the card is in Continue watching.
List<PosterOption> posterOptions(
  BuildContext context,
  data.Title m,
  AppRouter router, {
  bool inContinue = false,
  Store? given,
}) {
  final store = given ?? app.store;
  final listed = store.list.contains(m.slug);
  final myList = PosterOption(
    listed ? 'On my list' : 'My list',
    listed ? Icons.bookmark : Icons.bookmark_add_outlined,
    () => store.toggleList(m.slug),
    on: listed,
  );
  if (m.folder) {
    return [
      PosterOption('Open', Icons.folder_open_outlined, () => router.go(data.hrefOf(m))),
      myList,
    ];
  }
  final play = playHrefOf(m, store);
  final resuming = store.started(m.slug);
  final watched = store.watched(m.slug);
  final messenger = ScaffoldMessenger.maybeOf(context);
  return [
    if (play != null)
      PosterOption(resuming ? 'Resume' : 'Play', Icons.play_arrow, () => router.go(play)),
    myList,
    if (!m.series)
      PosterOption('Download', Icons.download_outlined, () async {
        final said = await saveChosen(context, m, null);
        if (said.isNotEmpty) messenger?.showSnackBar(_note(said));
      }),
    PosterOption('Details', Icons.info_outline, () => router.go('/title/${m.slug}')),
    if (m.trailer != null)
      PosterOption(
        'Trailer',
        Icons.movie_outlined,
        () => openLink('https://www.youtube.com/watch?v=${Uri.encodeComponent(m.trailer!)}'),
      ),
    PosterOption(
      watched ? 'Watched' : 'Mark as watched',
      watched ? Icons.check_circle : Icons.check_circle_outline,
      () => store.setWatched(m.slug, !watched),
      on: watched,
    ),
    if (inContinue) PosterOption('Remove', Icons.close, () => store.forgetResume(m.slug)),
  ];
}

SnackBar _note(String text) => SnackBar(
  content: Text(text, style: textStyle(size: TypeSize.fs15, height: 1.3)),
  backgroundColor: Tone.surface3,
  behavior: SnackBarBehavior.floating,
);

// True while a poster's options are open: the moving shelf on Home stands still under them.
final posterOptionsOpen = ValueNotifier<bool>(false);

Future<void> showPosterOptions(
  BuildContext context,
  data.Title m, {
  bool inContinue = false,
}) async {
  final router = RouterScope.of(context);
  final box = context.findRenderObject();
  if (router == null || box is! RenderBox || !box.hasSize) return;
  if (isTouch) HapticFeedback.mediumImpact();
  final card = box.localToGlobal(Offset.zero) & box.size;
  // The poster itself, without the name under it: 2 by 3, from the card's top.
  final poster = Rect.fromLTWH(card.left, card.top, card.width, min(card.height, card.width * 1.5));
  final options = posterOptions(context, m, router, inContinue: inContinue);
  posterOptionsOpen.value = true;
  try {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close',
      barrierColor: const Color(0x73000000),
      transitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (dialog, animation, _) => _Floating(
        poster: poster,
        options: options,
        title: m.title,
        animation: animation,
        onPick: (o) {
          Navigator.of(dialog).pop();
          o.onPick();
        },
      ),
    );
  } finally {
    posterOptionsOpen.value = false;
  }
}

// Where the buttons go: a half circle bulging out from the poster's right edge, or its left
// where the right has no room, its middle at the middle of the poster. On a screen with room on
// neither side (a phone), the half circle sits over the poster itself.
class ArcLayout {
  ArcLayout._(this.centre, this.radius, this.angles, this.right);

  final Offset centre;
  final double radius;
  // Each button's angle, top to bottom; 0 points right.
  final List<double> angles;
  final bool right;

  Offset at(int i, [double out = 1]) =>
      centre + Offset(cos(angles[i]), sin(angles[i])) * (radius * out);

  static const button = 56.0;
  // The name beside each button, outside the circle.
  static const label = 118.0;

  factory ArcLayout.around(Rect poster, Size screen, EdgeInsets padding, int count) {
    const margin = 12.0;
    // Enough of a curve for the buttons not to touch: about 72 points of arc each.
    final span = min(pi * 0.9, max(pi * 0.45, count * 0.42));
    var radius = max(poster.height * 0.42, (count * 72) / span);
    final room = radius + button / 2 + label + margin;
    final bool right;
    final double x;
    if (screen.width - poster.right >= room - poster.width * 0.15) {
      right = true;
      x = poster.right - poster.width * 0.15;
    } else if (poster.left >= room - poster.width * 0.15) {
      right = false;
      x = poster.left + poster.width * 0.15;
    } else {
      // Neither side has room (a phone): over the poster, bulging to the side with more space,
      // the whole curve kept on screen with its names, as far toward the poster as that allows.
      right = screen.width - poster.center.dx >= poster.center.dx;
      final widest = screen.width - 2 * margin - button / 2 - label;
      radius = min(radius, max(widest, 80));
      final out = margin + label + button / 2 + radius;
      x = right ? screen.width - out : out;
    }
    // Kept on screen top and bottom: a lower poster near the edge pushes the curve up.
    final reach = radius * sin(span / 2) + button / 2 + 16;
    final top = padding.top + margin + reach;
    final bottom = screen.height - padding.bottom - margin - reach;
    final y = bottom >= top ? poster.center.dy.clamp(top, bottom) : screen.height / 2;
    final angles = [
      for (var i = 0; i < count; i++)
        () {
          final a = count == 1 ? 0.0 : -span / 2 + span * i / (count - 1);
          return right ? a : pi - a;
        }(),
    ];
    return ArcLayout._(Offset(x, y), radius, angles, right);
  }
}

class _Floating extends StatefulWidget {
  const _Floating({
    required this.poster,
    required this.options,
    required this.title,
    required this.animation,
    required this.onPick,
  });

  final Rect poster;
  final List<PosterOption> options;
  final String title;
  final Animation<double> animation;
  final ValueChanged<PosterOption> onPick;

  @override
  State<_Floating> createState() => _FloatingState();
}

class _FloatingState extends State<_Floating> {
  final scope = FocusScopeNode(debugLabel: 'poster options');

  @override
  void initState() {
    super.initState();
    // Opened with keys: the arrows are on the first option straight away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || FocusManager.instance.highlightMode != FocusHighlightMode.traditional) {
        return;
      }
      scope.requestFocus();
      scope.nextFocus();
    });
  }

  @override
  void dispose() {
    scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final options = widget.options;
    final arc = ArcLayout.around(
      widget.poster,
      MediaQuery.sizeOf(context),
      MediaQuery.paddingOf(context),
      options.length,
    );
    const b = ArcLayout.button;
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: '${widget.title}, options',
      child: FocusScope(
        node: scope,
        child: Material(
          type: MaterialType.transparency,
          child: AnimatedBuilder(
            animation: widget.animation,
            builder: (context, _) => Stack(
              children: [
                for (final (i, o) in options.indexed)
                  () {
                    // Each button flies out from the poster along its spoke, a moment after the
                    // one above it.
                    final start = options.length < 2 ? 0.0 : 0.35 * i / (options.length - 1);
                    final t = reduced
                        ? 1.0
                        : Curves.easeOutBack.transform(
                            ((widget.animation.value - start) / (1 - start)).clamp(0.0, 1.0),
                          );
                    final p = arc.at(i, 0.55 + 0.45 * t);
                    return Positioned(
                      left: arc.right ? p.dx - b / 2 : null,
                      right: arc.right ? null : MediaQuery.sizeOf(context).width - p.dx - b / 2,
                      top: p.dy - b / 2,
                      child: Opacity(
                        opacity: t.clamp(0.0, 1.0),
                        child: _Option(option: o, right: arc.right, onTap: () => widget.onPick(o)),
                      ),
                    );
                  }(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// A round button, glowing softly so it stands off whatever is behind it, with its name beside it
// on the outside of the curve.
class _Option extends StatelessWidget {
  const _Option({required this.option, required this.right, required this.onTap});

  final PosterOption option;
  final bool right;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const b = ArcLayout.button;
    return Tap(
      onTap: onTap,
      label: option.label,
      ring: 3,
      builder: (_, hover) {
        final lit = hover || option.on;
        final circle = Container(
          width: b,
          height: b,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: option.on
                ? Tone.print
                : hover
                ? Tone.controlHover
                : const Color.fromRGBO(22, 22, 21, 0.94),
            border: Border.all(color: Tone.edgeTop),
            boxShadow: [
              // The glow: warm light, as the logo's eyes have, a little stronger on the one
              // the pointer is on.
              BoxShadow(
                color: Tone.logoGlow.withValues(alpha: lit ? 0.55 : 0.32),
                blurRadius: lit ? 30 : 22,
                spreadRadius: lit ? 3 : 1,
              ),
              const BoxShadow(
                color: Color.fromRGBO(0, 0, 0, 0.55),
                offset: Offset(0, 6),
                blurRadius: 14,
              ),
            ],
          ),
          child: Icon(option.icon, size: 26, color: option.on ? Tone.screen : Tone.print),
        );
        final name = Container(
          padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: 5),
          decoration: BoxDecoration(
            color: const Color.fromRGBO(12, 12, 11, 0.86),
            borderRadius: BorderRadius.circular(12),
            boxShadow: const [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.5), blurRadius: 10)],
          ),
          child: Text(
            option.label,
            maxLines: 1,
            style: textStyle(size: TypeSize.fs13, weight: option.on ? 600 : 500, height: 1.2),
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: right
              ? [circle, const SizedBox(width: Space.s2), name]
              : [name, const SizedBox(width: Space.s2), circle],
        );
      },
    );
  }
}
