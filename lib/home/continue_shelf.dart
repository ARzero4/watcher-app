// Continue watching: a still row, in the order things were left, as a list of what to resume. It
// doesn't move, but has a colour trail behind it as the moving shelves do (StillTrail).
// A card plays straight on from where it was left (its options keep Details, Remove and, for a
// film, Mark as watched), says where ("S2 E4 · 18 min left"), and on a computer has an × to take
// it out, with Undo. A phone, tablet or TV leaves the poster clear: Remove is in its options, held
// down. See all lists every one.
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../browse/browse_page.dart' show Intro, PageColumn, PageHeading;
import '../data/catalogue.dart' as data;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/streams.dart' show watchHref;
import '../player/streams_ahead.dart' show StreamsAhead, meteredNow;
import '../shell/note.dart';
import '../shell/router.dart';
import '../title/ask_ahead.dart' show AskQueue, askListAhead;
import '../title/title_page.dart' show episodeIsOut, episodeName, upNext;
import 'conveyor.dart' show StillTrail, Trail, cardWidth, shelfMargin;
import 'poster_options.dart' show posterOptionsOpen, showPosterOptions;
import 'widgets.dart';

const _shown = 7;

// "S2 E4 · 18 min left", "18 min left", or "Next: S2 E5" for an episode waiting at its start.
String placeLine(Map<String, dynamic> place) {
  final ep = place['ep'] as String?;
  if (ep != null && upNext(place)) return 'Next: ${episodeName(ep)}';
  final left = ((place['duration'] as num) - (place['time'] as num)) / 60;
  final minutes = left < 1 ? '1 min left' : '${left.round()} min left';
  return ep == null ? minutes : '${episodeName(ep)} · $minutes';
}

// Where a place plays from.
String placeHref(Map<String, dynamic> place) =>
    watchHref(place['slug'] as String, place['ep'] as String?);

double? placePart(Map<String, dynamic> place) {
  final duration = (place['duration'] as num).toDouble();
  if (duration <= 1) return null;
  return ((place['time'] as num) / duration).clamp(0.0, 1.0);
}

// Out of Continue watching, with Undo putting its places back.
void removeFromContinue(BuildContext context, data.Title m) {
  final store = app.store;
  final before = store.placesOf(m.slug);
  store.forgetResume(m.slug);
  showNote(
    context,
    'Removed from Continue watching.',
    duration: const Duration(seconds: 6),
    action: 'Undo',
    onAction: () => store.putBack(before),
  );
}

// False for the next episode of a series waiting at its start when that episode isn't out yet:
// there's nothing to carry on with until it is. Each episode looked up once a day (its seasons
// are a database read), not at every redraw of Home.
bool waitingOut(Map<String, dynamic> place, data.Title m) {
  final ep = place['ep'] as String?;
  if (ep == null || !upNext(place)) return true;
  final catalogue = app.catalogue;
  final day = DateTime.now().difference(DateTime(2000)).inDays;
  if (!identical(_outFrom, catalogue) || _outDay != day) {
    _out.clear();
    _outFrom = catalogue;
    _outDay = day;
  }
  final key = '${m.slug}/$ep';
  if (_out[key] case final known?) return known;
  try {
    return _out[key] = episodeIsOut(catalogue.seasons(m.slug), ep);
  } on Object {
    // Can't be read just now: shown, and looked at again next time.
    return true;
  }
}

final _out = <String, bool>{};
Object? _outFrom;
int? _outDay;

// The titles of these places, looked up once each while Watcher runs.
final _titles = <String, data.Title?>{};
Object? _titlesFrom;

data.Title? titleOfPlace(Map<String, dynamic> place) {
  final catalogue = app.catalogue;
  if (!identical(_titlesFrom, catalogue)) {
    _titles.clear();
    _titlesFrom = catalogue;
  }
  final slug = place['slug'] as String;
  return _titles.putIfAbsent(slug, () {
    try {
      return catalogue.title(slug);
    } on Object {
      return null;
    }
  });
}

// Once Home has drawn and settled, the lists of the first few places here are asked for ahead
// (title/ask_ahead.dart), so Play on one of them takes its list at once rather than waiting
// seconds for the add-ons: each at the episode it plays, the list alone, two at a time, and at
// most once every StreamsAhead.keep. Not offline, while a film plays, or where data costs.
const continueAsksAfter = Duration(milliseconds: 1500);
const continueAsksFor = 4;
DateTime? _continueAskedAt;

void askContinueAhead({DateTime? now}) {
  final at = now ?? DateTime.now();
  final was = _continueAskedAt;
  if (was != null && at.difference(was) < StreamsAhead.keep) return;
  try {
    if (app.offline.value || app.filmsInFront.value > 0 || meteredNow()) return;
    final wanted = [
      for (final p in app.store.continueWatching)
        if (titleOfPlace(p) case final m? when !m.folder && !m.noSource && waitingOut(p, m)) (p, m),
    ].take(continueAsksFor);
    if (wanted.isEmpty) return;
    _continueAskedAt = at;
    final queue = AskQueue(keep: continueAsksFor, newestFirst: false);
    for (final (p, m) in wanted) {
      queue.add(placeHref(p), () => askListAhead(m, p['ep'] as String?));
    }
  } on Object {
    // The catalogue or the store couldn't say just now: Play asks.
  }
}

class ContinueShelf extends StatelessWidget {
  const ContinueShelf({super.key, required this.places, required this.router, this.trail});

  final List<Map<String, dynamic>> places;
  final AppRouter router;
  // Its colour trail, shown under the page with the moving shelves' (MovingShelves, Trailed).
  final Trail? trail;

  Widget card(BuildContext context, Map<String, dynamic> place, data.Title m, double w) {
    // A computer's touch screen in use: a circle a finger can hit, in a 48-point target (Tap).
    final remove = touchOf(context) ? 36.0 : 28.0;
    return Stack(
      children: [
        PosterCard(
          movie: m,
          width: w,
          progress: placePart(place),
          caption: placeLine(place),
          inContinue: true,
          onTap: () => router.go(placeHref(place)),
        ),
        // Not on a TV, phone or tablet, where it would always show: Remove is in its options there.
        if (!onTv && !handheld && !phoneLayout(MediaQuery.sizeOf(context)))
          Positioned(
            top: Space.s1,
            right: Space.s1,
            // Not while a poster's options are open: it would show through beside them.
            child: ValueListenableBuilder<bool>(
              valueListenable: posterOptionsOpen,
              builder: (context, open, button) => open ? SizedBox(width: remove) : button!,
              child: Tap(
                label: 'Remove ${m.title} from Continue watching',
                onTap: () => removeFromContinue(context, m),
                builder: (_, hover) => Container(
                  width: remove,
                  height: remove,
                  decoration: BoxDecoration(
                    color: hover ? Tone.surface3 : const Color(0xB3000000),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.close, size: remove * 4 / 7, color: Tone.print),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // On the edge margin Home's shelves keep (shelfMargin).
    final g = shelfMargin(width, bleed: true);
    final wide = width > 1100;
    // On a wide window, the moving shelves' cards on the places theirs come to rest on, as many
    // as fit, seven at most.
    final w = wide
        ? cardWidth(width)
        : width <= phoneWidth
        ? width * 0.3
        : (width * 0.22).clamp(150.0, double.infinity);
    final fits = wide ? max(1, ((width - 2 * g + Space.s5) / (w + Space.s5)).round()) : _shown;
    // Titles no longer in the catalogue are left out before counting, so the row still has
    // seven where there are seven.
    final known = [
      for (final p in places)
        if (titleOfPlace(p) case final m? when waitingOut(p, m)) (p, m),
    ];
    final shown = known.take(min(_shown, fits)).toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    final more = known.length > shown.length;
    // Room for two lines of title under every card, so the space under the row is the same
    // whatever its titles (shelfAfter).
    final reserve = w * 1.5 + Space.s2 + 2 + captionRoom(MediaQuery.textScalerOf(context).scale(1));
    List<Widget> cards(GlobalKey Function(int i) keyOf) => [
      for (final (i, (p, m)) in shown.indexed) ...[
        if (i > 0) const SizedBox(width: Space.s5),
        SizedBox(key: keyOf(i), width: w, child: card(context, p, m, w)),
      ],
    ];
    // See all's target is taller than the heading's line on a touch screen: the gap under it is
    // that much less, so the cards sit as far under the words as on every other shelf.
    // Built again as a computer's touch screen comes into use, or goes (bigTargets).
    touchOf(context);
    final over = more && bigTargets
        ? max(
            0.0,
            touchTarget - headingSize(width) * 1.2 * MediaQuery.textScalerOf(context).scale(1),
          )
        : 0.0;
    return StillTrail(
      trail: trail,
      movies: [for (final (_, m) in shown) m],
      pixels: posterPixels(w, MediaQuery.devicePixelRatioOf(context)),
      builder: (context, keyOf) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              left: g,
              right: g,
              bottom: max(0.0, shelfHeadGap(width) - over / 2),
            ),
            child: Row(
              children: [
                const Expanded(child: ShelfHeading(title: 'Continue watching')),
                if (more) LinkButton(label: 'See all', onTap: () => router.go('/continue')),
              ],
            ),
          ),
          if (wide)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: g),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: reserve),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: cards(keyOf)),
              ),
            )
          else
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(context)
                  .copyWith(dragDevices: PointerDeviceKind.values.toSet()),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.fromLTRB(g, 0, g, Space.s3),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: reserve),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: cards(keyOf)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// Every place to resume from, in the order they were left.
class ContinuePage extends StatelessWidget {
  const ContinuePage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.store,
    builder: (context, _) {
      // As on Home: a next episode not out yet isn't one to carry on with.
      final places = [
        for (final p in app.store.continueWatching)
          if (titleOfPlace(p) case final m? when waitingOut(p, m)) (p, m),
      ];
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageHeading(
              title: 'Continue watching',
              intro: places.isEmpty ? const Intro('Nothing to carry on with.') : null,
            ),
            PageColumn(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final (p, m) in places) _Row(place: p, movie: m, router: router)],
              ),
            ),
          ],
        ),
      );
    },
  );
}

// One place to resume: a tap carries on from it; ⋯, a long press or a right click opens its
// options (Resume, Details, Remove from Continue watching, Mark as watched), lit from its
// thumbnail, so the title has the row's width to itself.
class _Row extends StatefulWidget {
  const _Row({required this.place, required this.movie, required this.router});

  final Map<String, dynamic> place;
  final data.Title movie;
  final AppRouter router;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  final thumb = GlobalKey();

  Widget picture(int pixels) => widget.movie.poster != null
      ? Picture(url: data.posterUrl(widget.movie.poster!, pixels), aspect: 2 / 3)
      : ThumbTitle(movie: widget.movie);

  void options() {
    final at = thumb.currentContext;
    if (at == null) return;
    showPosterOptions(
      at,
      widget.movie,
      inContinue: true,
      poster: picture((44 * MediaQuery.devicePixelRatioOf(context)).round()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.movie;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Tap(
              onTap: () => widget.router.go(placeHref(widget.place)),
              onHold: options,
              label: 'Resume ${m.title}, ${placeLine(widget.place)}',
              ring: 0,
              builder: (_, hover) => Row(
                children: [
                  SizedBox(key: thumb, width: 44, child: picture(92)),
                  const SizedBox(width: Space.s4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle(weight: 600, height: 1.35).copyWith(
                            decoration: hover ? TextDecoration.underline : TextDecoration.none,
                            decorationColor: Tone.print,
                          ),
                        ),
                        Text(
                          placeLine(widget.place),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: Space.s2),
          Tap(
            onTap: options,
            label: 'More for ${m.title}',
            builder: (_, hover) => Container(
              width: controlHeight,
              height: controlHeight,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hover ? Tone.controlHover : const Color(0x00000000),
              ),
              child: const Icon(Icons.more_horiz, size: 24, color: Tone.print),
            ),
          ),
        ],
      ),
    );
  }
}
