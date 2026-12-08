// A title page's "⋯": what the page keeps out of its few main buttons (Play or Resume, My list
// and this). Download with its quality picker, the trailer, Mark as watched (a film; a series is
// marked in its episode list), Show on my Home, I like this and Not for me, the new-episodes
// bell (a series) and Play on another device (while one is on). Also the short list of choices
// it opens, which the episode list's marks use too.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../android/host.dart' show AndroidHost;
import '../android/notify_ask.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show followedTitles;
import '../data/series_alerts.dart';
import '../data/store.dart' show mostFavourites;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveChosen, saveEpisodes;
import '../player/remote_sheet.dart' show showPlayOn;
import '../player/together.dart' show Live;
import '../shell/note.dart';
import '../shell/router.dart';

// One choice in a list of them: what it says, and what it does once the list has closed.
typedef MenuChoice = (String label, VoidCallback act);

// A short list of choices in the middle of the screen, under [heading]; the first has the focus,
// for a remote. Choosing one closes the list, then does it.
Future<void> showChoices(
  BuildContext context, {
  required String heading,
  required List<MenuChoice> choices,
}) => showDialog<void>(
  context: context,
  barrierColor: Tone.veil,
  builder: (dialog) => Center(
    child: Container(
      width: 340,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Tone.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Tone.edgeSide),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s2),
                child: Text(
                  heading,
                  style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                ),
              ),
              for (final (i, (label, act)) in choices.indexed)
                Tap(
                  autofocus: i == 0,
                  label: label,
                  ring: 0,
                  onTap: () {
                    Navigator.of(dialog).pop();
                    act();
                  },
                  builder: (_, hover) => Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    color: hover ? Tone.surface3 : null,
                    padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
                    alignment: Alignment.centerLeft,
                    child: Text(label, style: textStyle(size: TypeSize.fs15, height: 1.2)),
                  ),
                ),
              const SizedBox(height: Space.s3),
            ],
          ),
        ),
      ),
    ),
  ),
);

// The "⋯" button beside Play and My list.
class TitleMenuButton extends StatelessWidget {
  const TitleMenuButton({
    super.key,
    required this.movie,
    required this.out,
    required this.episodes,
    required this.watch,
  });

  final data.Title movie;
  // Out yet (coming.dart's releaseOf): one still to come has nothing to download or play.
  final bool out;
  // A series' episodes out now, as "season:episode" (title_page.dart's episodesOf).
  final List<String> episodes;
  // The player's address Play opens, for Play on another device.
  final String watch;

  @override
  Widget build(BuildContext context) => Tap(
    label: 'More',
    onTap: () => showTitleMenu(context, movie, out: out, episodes: episodes, watch: watch),
    builder: (_, hover) => Container(
      height: controlHeight,
      padding: const EdgeInsets.symmetric(horizontal: Space.s3),
      decoration: BoxDecoration(
        color: hover ? Tone.controlHover : null,
        borderRadius: BorderRadius.circular(controlHeight / 2),
        border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
      ),
      child: const Icon(Icons.more_horiz, size: 22, color: Tone.print),
    ),
  );
}

// What the "⋯" offers for this title now.
List<MenuChoice> titleChoices(
  BuildContext context,
  data.Title m, {
  required bool out,
  required List<String> episodes,
  required String watch,
}) {
  final store = app.store;
  final slug = m.slug;
  final router = RouterScope.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  void say(String text) {
    if (text.isNotEmpty) showNoteWith(messenger, text);
  }

  void openDownloads() => router?.go('/downloads');
  final rating = store.rating(slug);
  final favourite = store.favourite(slug);
  final followed = m.series && followedTitles(store).contains(slug);
  final saves = m.series ? [for (final ep in episodes) '$slug/$ep'] : [slug];
  final saved = saves.isNotEmpty && saves.every((k) => app.downloads.entryFor(k) != null);
  return [
    if (out && !m.noSource && saves.isNotEmpty)
      if (saved)
        ('Open in Downloads', openDownloads)
      else if (!m.series)
        ('Download', () async => say(await saveChosen(context, m, null)))
      else
        (
          'Download series',
          () async => say(await saveEpisodes(context, m, episodes, 'the series')),
        ),
    // Not on a TV with nothing to play it (AndroidHost.linksOpen).
    if (m.trailer != null && AndroidHost.linksOpen)
      (
        'Watch trailer',
        () => openLink('https://www.youtube.com/watch?v=${Uri.encodeComponent(m.trailer!)}'),
      ),
    // A series is marked episode by episode, in its list (hold an episode).
    if (!m.series && out)
      if (store.watched(slug))
        ('Mark as not watched', () => store.setWatched(slug, false))
      else
        (
          'Mark as watched',
          () {
            final before = store.watchedBefore([slug]);
            store.setWatched(slug, true);
            showNoteWith(
              messenger,
              'Marked as watched.',
              action: 'Undo',
              onAction: () => store.putBack(before),
            );
          },
        ),
    if (favourite)
      ('Take off my Home', () => store.setFavourite(slug, false))
    else
      (
        'Show on my Home',
        () {
          final pushed = store.favourites.length >= mostFavourites ? store.favourites.first : null;
          store.setFavourite(slug, true);
          say(
            pushed == null
                ? 'It takes its turn at the top of Home.'
                : 'It takes its turn at the top of Home, in place of the one chosen longest ago.',
          );
        },
      ),
    if (rating > 0)
      ('Take back I like this', () => store.setRating(slug, 0))
    else
      ('I like this', () => store.setRating(slug, 1)),
    if (rating < 0)
      ('Take back Not for me', () => store.setRating(slug, 0))
    else
      (
        'Not for me',
        () {
          store.setRating(slug, -1);
          showNoteWith(
            messenger,
            'You won’t see it on Home.',
            action: 'Undo',
            onAction: () => store.setRating(slug, rating),
          );
        },
      ),
    if (m.series)
      if (followed)
        ('Stop telling me of new episodes', () => SeriesAlerts.shared.follow(slug, false))
      else
        (
          'Tell me of new episodes',
          () {
            // A thumbs down stops them; following again takes it off.
            if (store.rating(slug) < 0) store.setRating(slug, 0);
            SeriesAlerts.shared.follow(slug, true);
            if (context.mounted) unawaited(NotifyAsk.shared.after(context, NotifyWhy.series));
          },
        ),
    // While another of the person's devices is on (player/together.dart).
    if (out && !m.noSource && Live.shared.devices.value.isNotEmpty)
      (
        'Play on another device',
        () {
          final uri = Uri.parse(watch);
          final ep = uri.queryParameters['ep'];
          final place = store.resumeOf(ep == null ? slug : '$slug/$ep');
          final at = (place?['time'] as num?)?.toDouble() ?? 0;
          unawaited(showPlayOn(context, slug: slug, ep: ep, title: m.title, position: at));
        },
      ),
  ];
}

Future<void> showTitleMenu(
  BuildContext context,
  data.Title m, {
  required bool out,
  required List<String> episodes,
  required String watch,
}) => showChoices(
  context,
  heading: m.title,
  choices: titleChoices(context, m, out: out, episodes: episodes, watch: watch),
);
