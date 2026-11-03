// Download a film or an episode in the quality the viewer picks: every copy that can be saved,
// highest bitrate first, with the one the player would start marked. Used by the film page and each
// episode row.
import 'dart:async';

import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/menu_parts.dart';
import '../player/stream_info.dart';
import '../player/streams.dart';
import 'downloads.dart';

// The copies of one film or episode that can be saved, checked, one line each, highest bitrate
// first; or why there are none. While they're looked at, the connection is timed against their
// hosts, again every few seconds until [watcher] stops it, so the speed shown is the speed now.
Future<({List<(Stream, StreamInfo)> offers, Stream? suggested, String? error})> _offersFor(
  BuildContext context,
  data.Title movie,
  String? ep,
  Object watcher,
) async {
  final viewing = Viewing(
    language: app.playerPrefs.get<String>('audioLang'),
    screen: View.of(context).display.size.shortestSide.round(),
    speed: app.netSpeed.value,
    minutes: movie.runtime,
  );
  ({List<(Stream, StreamInfo)> offers, Stream? suggested, String? error}) none(String why) =>
      (offers: const [], suggested: null, error: why);
  final found = await findStreams(app.api, movie, ep);
  if (found.error) return none('Couldn’t reach Watcher to find a copy. Try again in a moment.');
  var order = playOrder(found.streams, null, null, viewing: viewing)
      .where((s) => Downloads.canSave(s) && s.addon != 'This device')
      .toList();
  if (order.isEmpty) return none('There’s no copy of this that can be saved yet.');
  final hosts = order;
  app.netSpeed.keepTesting(watcher, () => hosts);
  // All checked at once: a host's answer also tells the size its add-on left out, and a copy
  // that's clearly gone isn't offered.
  final answers = await Future.wait([
    for (final s in order) checkStream(s, limit: const Duration(seconds: 4)),
  ]);
  order = [
    for (final (i, s) in order.indexed)
      if (answers[i] != false) s,
  ];
  if (order.isEmpty) return none('None of the copies answered. Try again later.');
  // The same file from several add-ons is listed once, as the one the player would try first.
  final seen = <String>{};
  final offers = [
    for (final s in order)
      if (seen.add(sameStream(s, StreamInfo.of(s)))) (s, StreamInfo.of(s)),
  ];
  final suggested = offers.first.$1;
  offers.sort((a, b) => byBitrate(a.$2, b.$2));
  return (offers: offers, suggested: suggested, error: null);
}

// What happened, for a note; empty when the viewer closed the list without choosing.
Future<String> saveChosen(BuildContext context, data.Title movie, String? ep) async {
  final key = ep == null ? movie.slug : '${movie.slug}/$ep';
  if (app.downloads.copyOf(key) != null) return 'Already downloaded.';
  final watcher = Object();
  final Stream? s;
  try {
    final found = await _offersFor(context, movie, ep, watcher);
    if (found.error != null) return found.error!;
    if (!context.mounted) return '';
    s = await _choose(context, found.offers, found.suggested!, movie.runtime);
  } finally {
    app.netSpeed.stopTesting(watcher);
  }
  if (s == null) return '';
  if (app.downloads.has(s, ep: ep)) return 'Already in Downloads.';
  await app.downloads.add(slug: movie.slug, title: movie.title, stream: s, ep: ep, year: movie.year, seasons: movie.seasons);
  final quality = StreamInfo.of(s).quality;
  return quality.startsWith('Unknown') ? 'Added to Downloads.' : 'Added to Downloads: $quality.';
}

// A season, or the whole series, in one go and in one quality. The quality is chosen once, from
// the first episode's copies; every other episode gets its copy in that same quality (see
// sameQuality), found one after another while the viewer carries on. Episodes with no copy in
// that quality are skipped and named when it's done. [what] is "Season 2" or "the series".
Future<String> saveEpisodes(
  BuildContext context,
  data.Title movie,
  List<String> episodes,
  String what,
) async {
  final todo = [
    for (final ep in episodes)
      if (app.downloads.copyOf('${movie.slug}/$ep') == null) ep,
  ];
  if (todo.isEmpty) return 'Every episode of $what is already downloaded.';
  final watcher = Object();
  final Stream? chosen;
  try {
    final found = await _offersFor(context, movie, todo.first, watcher);
    if (found.error != null) return found.error!;
    if (!context.mounted) return '';
    chosen = await _choose(
      context,
      found.offers,
      found.suggested!,
      movie.runtime,
      about: '${count(todo.length, 'episode')} of $what, each in the quality chosen here',
      times: todo.length,
    );
  } finally {
    app.netSpeed.stopTesting(watcher);
  }
  if (chosen == null || !context.mounted) return '';
  final messenger = ScaffoldMessenger.maybeOf(context);
  final quality = StreamInfo.of(chosen).quality;
  if (!app.downloads.has(chosen, ep: todo.first)) {
    await app.downloads.add(
      slug: movie.slug,
      title: movie.title,
      stream: chosen,
      ep: todo.first,
      year: movie.year,
      seasons: movie.seasons,
    );
  }
  unawaited(_saveRest(movie, todo.skip(1).toList(), chosen, what, messenger));
  final named = quality.startsWith('Unknown') ? '' : ' in $quality';
  return 'Adding ${count(todo.length, 'episode')} of $what$named to Downloads.';
}

Future<void> _saveRest(
  data.Title movie,
  List<String> episodes,
  Stream chosen,
  String what,
  ScaffoldMessengerState? messenger,
) async {
  final missed = <String>[];
  for (final ep in episodes) {
    var added = false;
    try {
      final found = await findStreams(app.api, movie, ep);
      if (!found.error) {
        final saveable = [
          for (final s in found.streams)
            if (Downloads.canSave(s) && s.addon != 'This device') s,
        ];
        for (final s in sameQuality(chosen, saveable).take(4)) {
          // A season pack offers every episode at one address: each is its own file in it.
          if (app.downloads.has(s, ep: ep)) {
            added = true;
            break;
          }
          if (await checkStream(s) == false) continue;
          await app.downloads.add(slug: movie.slug, title: movie.title, stream: s, ep: ep, year: movie.year, seasons: movie.seasons);
          added = true;
          break;
        }
      }
    } on DownloadProblem catch (e) {
      // The folder can't take them (a full disk): the rest would fail the same way.
      _note(messenger, e.message);
      return;
    } on Object {
      // Counted as missed below.
    }
    if (!added) missed.add(episodeShort(ep));
  }
  final quality = StreamInfo.of(chosen).quality;
  final total = episodes.length + 1;
  _note(
    messenger,
    missed.isEmpty
        ? 'All ${count(total, 'episode')} of $what are in Downloads.'
        : '${total - missed.length} of $total episodes of $what are in Downloads. '
              'No $quality copy of ${missed.join(', ')}.',
  );
}

// "S2 E5" for "2:5".
String episodeShort(String ep) {
  final [season, number] = ep.split(':');
  return 'S$season E$number';
}

String count(int n, String thing) => '$n ${n == 1 ? thing : '${thing}s'}';

void _note(ScaffoldMessengerState? messenger, String text) => messenger
  ?..hideCurrentSnackBar()
  ..showSnackBar(
    SnackBar(
      content: Text(text, style: textStyle(size: TypeSize.fs15, height: 1.3)),
      backgroundColor: Tone.surface3,
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 8),
    ),
  );

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

// "38 GB", for a season's or series' estimated total: episodes run about the same length, so
// the first one's size times their number.
String _total(int bytes) =>
    bytes >= 1e12 ? '${(bytes / 1e12).toStringAsFixed(1)} TB' : '${(bytes / 1e9).toStringAsFixed(bytes >= 1e10 ? 0 : 1)} GB';

// "about 12 min" to save a copy at the connection's speed, when its size is known.
String? _timeToSave(StreamInfo i, [int times = 1]) {
  final speed = app.netSpeed.value, one = i.bytes;
  if (speed == null || one == null) return null;
  final bytes = one * times;
  final minutes = (bytes / speed / 60).ceil();
  return minutes < 60
      ? 'about $minutes min to save'
      : 'about ${(minutes / 60).toStringAsFixed(1)} h to save';
}

// A sheet on a phone, a dialog on a computer, as the download settings are.
Future<Stream?> _choose(
  BuildContext context,
  List<(Stream, StreamInfo)> offers,
  Stream suggested,
  int? minutes, {
  String? about,
  // For a season or series: how many episodes, so each quality shows about how much all of
  // them come to.
  int times = 1,
}) {
  Widget list(BuildContext context) => ListenableBuilder(
    listenable: app.netSpeed,
    builder: (_, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (s, info) in offers)
          MenuOption(
            label: info.quality,
            tag: s == suggested ? 'Suggested' : null,
            detail: [
              ?bitrateOf(info, minutes),
              if (times > 1 && info.bytes != null)
                'about ${_total(info.bytes! * times)} for all $times'
              else
                ?info.size,
              ?_timeToSave(info, times),
              ?info.source,
              for (final l in info.languages) ?languageLabels[l],
              if (s.addon.isNotEmpty) s.addon,
            ].join(', ').nullIfEmpty,
            chosen: false,
            onTap: () => Navigator.of(context).pop(s),
          ),
      ],
    ),
  );
  final heading = Row(
    children: [
      Expanded(
        child: Text(
          'Choose a quality',
          style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
        ),
      ),
      ListenableBuilder(
        listenable: app.netSpeed,
        builder: (_, _) => Text(
          app.netSpeed.label ?? '',
          style: textStyle(size: TypeSize.fs13, weight: 500, color: Tone.silver, height: 1.2),
        ),
      ),
    ],
  );
  final title = about == null
      ? heading
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading,
            const SizedBox(height: Space.s1),
            Text(about, style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4)),
          ],
        );
  final size = MediaQuery.sizeOf(context);
  if (size.width <= phoneWidth) {
    return showModalBottomSheet<Stream>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: size.height * 0.8),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s3),
              child: title,
            ),
            Flexible(child: SingleChildScrollView(child: list(sheet))),
          ],
        ),
      ),
    );
  }
  return showDialog<Stream>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: 480,
        constraints: BoxConstraints(maxHeight: size.height * 0.8),
        padding: const EdgeInsets.symmetric(vertical: Space.s6),
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.s6, 0, Space.s6, Space.s4),
                child: Row(
                  children: [
                    Expanded(child: title),
                    const SizedBox(width: Space.s4),
                    FilterButton(label: 'Cancel', onTap: () => Navigator.of(dialog).pop()),
                  ],
                ),
              ),
              Flexible(child: SingleChildScrollView(child: list(dialog))),
            ],
          ),
        ),
      ),
    ),
  );
}

// Download as an icon (an episode row) or an icon with its name (a film page). While it looks
// for a copy it turns, and then it says what happened.
class SaveButton extends StatefulWidget {
  const SaveButton({
    super.key,
    required this.onSave,
    this.compact = false,
    this.label = 'Download',
  });

  final Future<String> Function() onSave;
  final bool compact;
  final String label;

  @override
  State<SaveButton> createState() => _SaveButtonState();
}

class _SaveButtonState extends State<SaveButton> {
  bool working = false;

  Future<void> save() async {
    setState(() => working = true);
    String said;
    try {
      said = await widget.onSave();
    } on DownloadProblem catch (e) {
      said = e.message;
    } on Object {
      // Never a button left turning: whatever failed, it can be tapped again.
      said = 'This couldn’t be added to Downloads. Try again.';
    }
    if (!mounted) return;
    setState(() => working = false);
    if (said.isEmpty) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(said, style: textStyle(size: TypeSize.fs15, height: 1.3)),
          backgroundColor: Tone.surface3,
          behavior: SnackBarBehavior.floating,
          width: MediaQuery.sizeOf(context).width > phoneWidth ? 420 : null,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final icon = working
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Tone.print),
          )
        : const Icon(Icons.download_outlined, size: 22, color: Tone.print);
    return Tap(
      onTap: working ? null : save,
      label: widget.label,
      builder: (_, hover) => widget.compact
          ? Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hover ? Tone.controlHover : null,
                borderRadius: BorderRadius.circular(22),
              ),
              child: icon,
            )
          : AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: Space.s5),
              decoration: BoxDecoration(
                color: hover ? Tone.controlHover : null,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  icon,
                  const SizedBox(width: Space.s2),
                  Text(widget.label, style: textStyle(weight: 600, height: 1.2)),
                ],
              ),
            ),
    );
  }
}
