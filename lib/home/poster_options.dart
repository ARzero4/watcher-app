// A poster's own options, floating over it: a long press on a phone, a held OK on a remote or a
// right click on a computer. Play or Resume, My list, Download, Details, Trailer, Mark as watched;
// a folder has Open and My list; a card in Continue watching can leave it. A title not out yet
// has the day it comes out (to its page) and, a series, the bell, in place of Play and Download;
// one with no source (Title.noSource) says so on Play. Nothing changes until one is picked, so a
// press held by mistake does nothing.
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../android/host.dart' show AndroidHost;
import '../app.dart';
import '../browse/coming_page.dart' show comesOut;
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show Release, followedTitles, releaseOf;
import '../data/series_alerts.dart';
import '../data/store.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveChosen;
import '../player/streams.dart' show watchHref;
import '../shell/note.dart';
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

// Whether a card's title is out yet (coming.dart's releaseOf), from its full record and episodes.
// Only asked of a title from this year or later, or with no year: anything older is out. Null
// when it can't be read (no catalogue, as in some tests): then it counts as out.
Release? releaseFor(data.Title m) {
  if (m.year != null && m.year! < DateTime.now().year) return null;
  try {
    final full = m.record != null ? m : app.catalogue.title(m.slug);
    if (full == null) return null;
    return releaseOf(full, full.series ? app.catalogue.seasons(m.slug) : const []);
  } on Object {
    return null;
  }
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
  final messenger = ScaffoldMessenger.maybeOf(context);
  // Each change says what it did, with Undo.
  void said(String text, VoidCallback undo) => showNoteWith(
    messenger,
    text,
    duration: const Duration(seconds: 6),
    action: 'Undo',
    onAction: undo,
  );
  final listed = store.list.contains(m.slug);
  final myList = PosterOption(
    listed ? 'Remove from my list' : 'Add to my list',
    listed ? Icons.bookmark : Icons.bookmark_add_outlined,
    () {
      final at = store.list.indexOf(m.slug);
      store.toggleList(m.slug);
      listed
          ? said('Removed from my list.', () => store.putInList(m.slug, at))
          : said('Added to my list.', () {
              if (store.list.contains(m.slug)) store.toggleList(m.slug);
            });
    },
    on: listed,
  );
  if (m.folder) {
    return [
      PosterOption('Open', Icons.folder_open_outlined, () => router.go(data.hrefOf(m))),
      myList,
    ];
  }
  final release = releaseFor(m);
  final out = release?.out ?? true;
  final play = out ? playHrefOf(m, store) : null;
  final resuming = store.started(m.slug);
  final watched = store.watched(m.slug);
  final rating = store.rating(m.slug);
  final favourite = store.favourite(m.slug);
  return [
    if (play != null)
      PosterOption(
        m.noSource ? 'No source right now' : (resuming ? 'Resume' : 'Play'),
        Icons.play_arrow,
        () => router.go(play),
      ),
    if (release != null && !release.out) ...[
      PosterOption(comesOut(release), Icons.event_outlined, () => router.go('/title/${m.slug}')),
      if (m.series)
        () {
          final on = followedTitles(store).contains(m.slug);
          return PosterOption(
            on ? 'Stop telling me of new episodes' : 'Tell me of new episodes',
            on ? Icons.notifications_active : Icons.notifications_none,
            () {
              if (!on && store.rating(m.slug) < 0) store.setRating(m.slug, 0);
              SeriesAlerts.shared.follow(m.slug, !on);
            },
            on: on,
          );
        }(),
    ],
    myList,
    if (!m.series && out)
      PosterOption('Download', Icons.download_outlined, () async {
        final said = await saveChosen(context, m, null);
        if (said.isNotEmpty) messenger?.showSnackBar(note(said));
      }),
    PosterOption('Details', Icons.info_outline, () => router.go('/title/${m.slug}')),
    if (m.trailer != null && AndroidHost.linksOpen)
      PosterOption(
        'Trailer',
        Icons.movie_outlined,
        () => openLink('https://www.youtube.com/watch?v=${Uri.encodeComponent(m.trailer!)}'),
      ),
    // Taking the mark off brings back the place it took away (Store.setWatched).
    PosterOption(
      watched ? 'Mark as not watched' : 'Mark as watched',
      watched ? Icons.check_circle : Icons.check_circle_outline,
      () {
        if (watched) return store.setWatched(m.slug, false);
        final before = store.watchedBefore([m.slug]);
        store.setWatched(m.slug, true);
        said('Marked as watched.', () => store.putBack(before));
      },
      on: watched,
    ),
    // The top of Home: the person's favourites take turns there, a day each.
    PosterOption(
      favourite ? 'Shown on my Home' : 'Show on my Home',
      favourite ? Icons.star : Icons.star_outline,
      () => store.setFavourite(m.slug, !favourite),
      on: favourite,
    ),
    // Thumbs, for what For you suggests; the same one again takes it off.
    PosterOption(
      'I like this',
      rating > 0 ? Icons.thumb_up : Icons.thumb_up_outlined,
      () => store.setRating(m.slug, rating > 0 ? 0 : 1),
      on: rating > 0,
    ),
    PosterOption(
      'Not for me',
      rating < 0 ? Icons.thumb_down : Icons.thumb_down_outlined,
      () => store.setRating(m.slug, rating < 0 ? 0 : -1),
      on: rating < 0,
    ),
    if (inContinue)
      PosterOption('Remove from Continue watching', Icons.close, () {
        final before = store.placesOf(m.slug);
        store.forgetResume(m.slug);
        said('Removed from Continue watching.', () => store.putBack(before));
      }),
  ];
}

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
  // Measured where the dialog is laid out: the app's own space, which a smaller or larger display
  // size scales on screen (a phone's default draws everything smaller), not the screen's.
  final space = Navigator.of(context, rootNavigator: true).overlay?.context.findRenderObject();
  final card =
      box.localToGlobal(Offset.zero, ancestor: space is RenderBox ? space : null) & box.size;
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
