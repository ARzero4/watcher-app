// Download a film or an episode in the quality the viewer picks: the copies that can be saved,
// best for this viewer first and marked, the poorer ones folded away. Used by the film page and
// each episode row. The first one on an Android phone may ask for notifications (notify_ask.dart).
import 'dart:async';
import 'dart:io' show HttpException;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../android/notify_ask.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/best_copies.dart' show Weighing, inBitrateOrder, shortList;
import '../player/menu_parts.dart';
import '../player/probe.dart';
import '../player/sound_order.dart';
import '../player/stream_info.dart';
import '../player/streams.dart';
import '../player/tester.dart';
import '../shell/note.dart' show showNote, showNoteWith;
import '../shell/settings_page.dart' show dialogWidth;
import 'downloads.dart';

// A copy offered, and why it's folded away (null for one shown at once).
typedef _Offer = (Stream, StreamInfo, String?);

// The copies of one film or episode that can be saved, checked, one line each, best first; or
// why there are none. While they're looked at, the connection is timed against their hosts,
// again every few seconds until [watcher] stops it, so the speed shown is the speed now.
Future<({List<_Offer> offers, Stream? suggested, String? error})> _offersFor(
  BuildContext context,
  data.Title movie,
  String? ep,
  Object watcher,
) async {
  final viewing = Viewing(
    languages: soundOrder(anime: movie.type == 'anime'),
    anime: movie.type == 'anime',
    screen: View.of(context).display.size.shortestSide.round(),
    speed: app.netSpeed.value,
    minutes: movie.runtime,
  );
  ({List<_Offer> offers, Stream? suggested, String? error}) none(String why) =>
      (offers: const [], suggested: null, error: why);
  final found = await findStreams(app.api, movie, ep);
  if (found.error) return none('Couldn’t reach Watcher to find a copy. Try again in a moment.');
  var order = _byVerdicts(
    playOrder(
      found.streams,
      null,
      null,
      viewing: viewing,
    ).where((s) => Downloads.canSave(s) && s.addon != 'This device').toList(),
    movie.runtime,
  );
  if (order.isEmpty) return none('There’s no copy of this that can be saved yet.');
  final hosts = order;
  app.netSpeed.keepTesting(watcher, () => hosts);
  // All checked at once: a host's answer also tells the size its add-on left out, and a copy
  // that's clearly gone isn't offered.
  final answers = await Future.wait([
    for (final s in order) checkStream(s, limit: const Duration(seconds: 4), heard: _heard(s)),
  ]);
  // In order again: the checks may have found a host in trouble.
  order = _byVerdicts([
    for (final (i, s) in order.indexed)
      if (answers[i] != false) s,
  ], movie.runtime);
  if (order.isEmpty) return none('None of the copies answered. Try again later.');
  // As the player's Quality list: highest bitrate first, the one with the best whole score
  // suggested, and cinema recordings, copies this phone would stutter on and the same file from
  // another add-on folded under "Show N more". How fast a copy comes doesn't fold it away here.
  final list = shortList(order, Weighing.here(movie.slug, ep, viewing: viewing), forPlay: false);
  final suggested = (list.best.firstOrNull ?? list.more.first).stream;
  final offers = <_Offer>[for (final c in inBitrateOrder(list.best)) (c.stream, c.info, null)];
  final more = <_Offer>[for (final c in inBitrateOrder(list.more)) (c.stream, c.info, c.why)];
  return (offers: [...offers, ...more], suggested: suggested, error: null);
}

// Copies by what the player has learnt of them and their hosts (tester.dart): those known to be
// gone left out, those too slow for their own bitrate and those on hosts in trouble lately after
// the rest, so the copy suggested and the one an episode gets are ones likely to come.
List<Stream> _byVerdicts(List<Stream> copies, int? minutes) => byVerdicts(
  copies,
  (s) => s.url,
  hosts: app.hosts,
  tester: app.tester,
  need: (s) => needOf(s, minutes, app.tester.of(s.url)),
);

// What a copy's check heard goes to its host's memory and the copy's verdict.
void Function(HostAnswer) _heard(Stream s) => (a) {
  app.hosts.heard(s.url, a);
  app.tester.answered(s.url, a, kind: s.kind);
};

// One press downloads the copy "Best for you"; its note offers "Choose quality", which puts the
// list up instead (the copy just added makes way, if it's still to come, only once another is
// picked). [choose] puts the list up at once. What happened, for a note; empty when the viewer
// closed the list without choosing, or when the note was shown here, with its action.
Future<String> saveChosen(
  BuildContext context,
  data.Title movie,
  String? ep, {
  bool choose = false,
}) => _saveChosen(context, movie, ep, choose: choose);

// [replacing]: the download "Choose quality" was pressed for, which stays unless another copy
// is chosen.
Future<String> _saveChosen(
  BuildContext context,
  data.Title movie,
  String? ep, {
  bool choose = false,
  Download? replacing,
}) async {
  final key = ep == null ? movie.slug : '${movie.slug}/$ep';
  if (app.downloads.copyOf(key) != null) return 'Already downloaded.';
  final there = app.downloads.entryFor(key);
  if (there != null && !identical(there, replacing)) return 'Already in Downloads.';
  final watcher = Object();
  final Stream? s;
  try {
    final found = await _offersFor(context, movie, ep, watcher);
    if (found.error != null) return found.error!;
    if (!context.mounted) return '';
    s = choose
        ? await _choose(context, found.offers, found.suggested!, movie.runtime)
        : found.suggested!;
  } finally {
    app.netSpeed.stopTesting(watcher);
  }
  if (s == null) return '';
  if (await makeWay(app.downloads, replacing, s) case final said?) return said;
  final bool added;
  try {
    added = await app.downloads.add(
      slug: movie.slug,
      title: movie.title,
      stream: s,
      ep: ep,
      year: movie.year,
      seasons: movie.seasons,
    );
  } on DownloadProblem catch (e) {
    return e.message;
  }
  if (!added) return 'Already in Downloads.';
  if (context.mounted) await NotifyAsk.shared.after(context, NotifyWhy.download);
  final quality = StreamInfo.of(s).quality;
  final said = quality.startsWith('Unknown')
      ? 'Added to Downloads.'
      : 'Added to Downloads: $quality.';
  if (choose || !context.mounted) return said;
  // The page may be gone by the time "Choose quality" is pressed: the list goes up over the
  // app's own navigator instead.
  final messenger = ScaffoldMessenger.maybeOf(context);
  final over = Navigator.of(context, rootNavigator: true).context;
  showNoteWith(
    messenger,
    said,
    duration: const Duration(seconds: 8),
    action: 'Choose quality',
    onAction: () => unawaited(() async {
      if (!over.mounted) return;
      final again = await _saveChosen(
        over,
        movie,
        ep,
        choose: true,
        replacing: app.downloads.entryFor(key),
      );
      if (again.isNotEmpty) _note(messenger, again);
    }()),
  );
  return '';
}

// The download "Choose quality" was pressed for, when [chosen] is picked from the list: kept, and
// nothing more to do, when it's the same copy ('') or finished meanwhile; otherwise removed, to
// make way for the one chosen (null: go on and add it).
Future<String?> makeWay(Downloads downloads, Download? replacing, Stream chosen) async {
  if (replacing == null || !downloads.items.contains(replacing)) return null;
  if (replacing.url == chosen.url && replacing.fileIdx == chosen.fileIdx) return '';
  if (replacing.state == DownloadState.done) return 'Already downloaded.';
  await downloads.remove(replacing);
  return null;
}

// A season, or the whole series, in one go and in one quality. The quality is chosen once, from
// the first episode's copies; every episode is then in Downloads at once, waiting, and each gets
// its copy in that same quality (see sameQuality) only as it comes to start (findCopyLike). One
// with no copy in that quality says so in its row. [what] is "Season 2" or "the series".
Future<String> saveEpisodes(
  BuildContext context,
  data.Title movie,
  List<String> episodes,
  String what,
) async {
  final todo = [
    for (final ep in episodes)
      if (app.downloads.entryFor('${movie.slug}/$ep') == null) ep,
  ];
  if (todo.isEmpty) return 'Every episode of $what is already in Downloads.';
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
  final quality = StreamInfo.of(chosen).quality;
  final int added;
  try {
    added = await app.downloads.addEpisodes(
      slug: movie.slug,
      title: movie.title,
      like: chosen,
      first: chosen,
      eps: todo,
      year: movie.year,
      seasons: movie.seasons,
    );
  } on DownloadProblem catch (e) {
    return e.message;
  }
  if (added == 0) return 'Nothing was added: every episode of $what is already in Downloads.';
  if (context.mounted) await NotifyAsk.shared.after(context, NotifyWhy.download);
  final named = quality.startsWith('Unknown') ? '' : ' in $quality';
  return 'Added ${count(added, 'episode')} of $what$named to Downloads.';
}

// The copy of a queued episode, as Downloads asks when it's next to start: one in the same quality
// as [like] that answers, or null. Can't reach Watcher: it throws, and the episode is tried again
// later like any download whose host didn't answer.
Future<Stream?> findCopyLike(Download d, Stream like) async {
  final movie = app.catalogue.title(d.slug);
  if (movie == null) return null;
  final found = await findStreams(app.api, movie, d.ep);
  if (found.error) throw const HttpException('Couldn’t reach Watcher to find a copy');
  final saveable = [
    for (final s in found.streams)
      if (Downloads.canSave(s) && s.addon != 'This device') s,
  ];
  for (final s in _byVerdicts(sameQuality(like, saveable), movie.runtime).take(4)) {
    if (await checkStream(s, heard: _heard(s)) == false) continue;
    return s;
  }
  return null;
}

// A copy of [movie] (or its episode [ep]) in the same quality as [chosen], added to Downloads:
// false when there's none that answers. A full disk throws DownloadProblem.
Future<bool> _addLike(data.Title movie, String? ep, Stream chosen) async {
  try {
    final found = await findStreams(app.api, movie, ep);
    if (found.error) return false;
    final saveable = [
      for (final s in found.streams)
        if (Downloads.canSave(s) && s.addon != 'This device') s,
    ];
    final key = ep == null ? movie.slug : '${movie.slug}/$ep';
    for (final s in _byVerdicts(sameQuality(chosen, saveable), movie.runtime).take(4)) {
      // Added meanwhile (another tap, or a season pack's address): one download each.
      if (app.downloads.has(s, ep: ep) || app.downloads.entryFor(key) != null) return true;
      if (await checkStream(s, heard: _heard(s)) == false) continue;
      await app.downloads.add(
        slug: movie.slug,
        title: movie.title,
        stream: s,
        ep: ep,
        year: movie.year,
        seasons: movie.seasons,
      );
      return true;
    }
  } on DownloadProblem {
    rethrow;
  } on Object {
    // Counted as missed.
  }
  return false;
}

// Several films at once (My list's Select): the quality is chosen once, from the first film's
// copies, and every other film gets its copy in that same quality, found one after another while
// the viewer carries on. Films with no copy in that quality are skipped and named when it's done.
Future<String> saveFilms(BuildContext context, List<data.Title> films) async {
  final todo = [
    for (final m in films)
      if (!m.series && app.downloads.entryFor(m.slug) == null) m,
  ];
  if (todo.isEmpty) return 'They’re already in Downloads.';
  if (todo.length == 1) return saveChosen(context, todo.single, null);
  final watcher = Object();
  final Stream? chosen;
  try {
    final found = await _offersFor(context, todo.first, null, watcher);
    if (found.error != null) return '${todo.first.title}: ${found.error!}';
    if (!context.mounted) return '';
    chosen = await _choose(
      context,
      found.offers,
      found.suggested!,
      todo.first.runtime,
      about: '${count(todo.length, 'film')}, each in the quality chosen here',
      times: todo.length,
    );
  } finally {
    app.netSpeed.stopTesting(watcher);
  }
  if (chosen == null || !context.mounted) return '';
  final messenger = ScaffoldMessenger.maybeOf(context);
  final first = todo.first;
  final bool addedFirst;
  try {
    addedFirst = await app.downloads.add(
      slug: first.slug,
      title: first.title,
      stream: chosen,
      year: first.year,
      seasons: first.seasons,
    );
  } on DownloadProblem catch (e) {
    return e.message;
  }
  unawaited(() async {
    // Not added and not there either (its copy taken by another entry): counted as missed.
    final missed = <String>[
      if (!addedFirst && app.downloads.entryFor(first.slug) == null) first.title,
    ];
    for (final m in todo.skip(1)) {
      try {
        if (!await _addLike(m, null, chosen!)) missed.add(m.title);
      } on DownloadProblem catch (e) {
        _note(messenger, e.message);
        return;
      }
    }
    final quality = StreamInfo.of(chosen!).quality;
    _note(
      messenger,
      missed.isEmpty
          ? 'All ${count(todo.length, 'film')} are in Downloads.'
          : '${todo.length - missed.length} of ${todo.length} films are in Downloads. '
                'No $quality copy of ${missed.join(', ')}.',
    );
  }());
  if (context.mounted) await NotifyAsk.shared.after(context, NotifyWhy.download);
  final quality = StreamInfo.of(chosen).quality;
  final named = quality.startsWith('Unknown') ? '' : ' in $quality';
  return 'Adding ${count(todo.length, 'film')}$named to Downloads.';
}

String count(int n, String thing) => '$n ${n == 1 ? thing : '${thing}s'}';

// Clear of a phone's tab bar (note.dart).
void _note(ScaffoldMessengerState? messenger, String text) =>
    showNoteWith(messenger, text, duration: const Duration(seconds: 8));

extension on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

// "38 GB", for a season's or series' estimated total: episodes run about the same length, so
// the first one's size times their number.
String _total(int bytes) => bytes >= 1e12
    ? '${(bytes / 1e12).toStringAsFixed(1)} TB'
    : '${(bytes / 1e9).toStringAsFixed(bytes >= 1e10 ? 0 : 1)} GB';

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
  List<_Offer> offers,
  Stream suggested,
  int? minutes, {
  String? about,
  // For a season or series: how many episodes, so each quality shows about how much all of
  // them come to.
  int times = 1,
}) {
  Widget offer(BuildContext context, _Offer o) {
    final (s, info, why) = o;
    return MenuOption(
      label: info.quality,
      tag: why ?? (s == suggested ? 'Best for you' : null),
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
    );
  }

  // The best ones at once; the rest folded under "Show N more", or shown when there's nothing
  // else.
  final shown = offers.where((o) => o.$3 == null).toList();
  final folded = offers.where((o) => o.$3 != null).toList();
  var showMore = shown.isEmpty;
  Widget list(BuildContext context) => StatefulBuilder(
    builder: (context, setState) => ListenableBuilder(
      listenable: app.netSpeed,
      builder: (_, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final o in shown) offer(context, o),
          if (folded.isNotEmpty && shown.isNotEmpty)
            MenuRow(
              label: showMore ? 'Show fewer' : 'Show ${folded.length} more',
              opens: false,
              onTap: () => setState(() => showMore = !showMore),
            ),
          if (showMore)
            for (final o in folded) offer(context, o),
        ],
      ),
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
            Text(
              about,
              style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
            ),
          ],
        );
  final size = MediaQuery.sizeOf(context);
  if (phoneLayout(size)) {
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
        width: dialogWidth(dialog, 480),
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

// What's in Downloads (each one's saveAs, as entryFor counts it), told only as that changes: not
// each second a download moves, which redrew every Download button on a page.
Listenable inDownloads(Downloads d) => _inDownloads[d] ??= () {
  Set<String> now() => {
    for (final x in d.items)
      if (x.state != DownloadState.failed) x.saveAs,
  };
  final told = ValueNotifier<Set<String>>(now());
  d.addListener(() {
    final next = now();
    if (!setEquals(next, told.value)) told.value = next;
  });
  return told;
}();

final _inDownloads = Expando<ValueNotifier<Set<String>>>();

// Download as an icon (an episode row) or an icon with its name (a film page). While it looks
// for a copy it turns, and then it says what happened. Once everything it saves is in Downloads,
// downloading or done, it says so instead, and opens Downloads.
class SaveButton extends StatefulWidget {
  const SaveButton({
    super.key,
    required this.onSave,
    this.compact = false,
    this.square = false,
    this.label = 'Download',
    this.what,
    this.saves = const [],
    this.onOpen,
    this.downloads,
  });

  // The app's own, unless a test gives another.
  final Downloads? downloads;
  final Future<String> Function() onSave;
  final bool compact;
  // Just the icon in a square a control high (tap.dart's controlHeight), as a Dropdown's icon
  // field, beside one in a heading (Episodes' season); the label shows on hover and is read out.
  final bool square;
  final String label;
  // What it's for, read out and in its tooltip after what it says (an episode's name, beside
  // which an icon alone says nothing of which it is).
  final String? what;
  // What it saves, as Downloads names it: "slug" for a film, "slug/2:5" for an episode.
  final List<String> saves;
  // Opens Downloads, for when it's all there already.
  final VoidCallback? onOpen;

  static const already = 'In Downloads';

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
    showNote(context, said, width: !phoneLayout(MediaQuery.sizeOf(context)) ? 420 : null);
  }

  Downloads get _downloads => widget.downloads ?? app.downloads;

  @override
  Widget build(BuildContext context) => widget.saves.isEmpty
      ? _button(false)
      : ListenableBuilder(
          listenable: inDownloads(_downloads),
          builder: (context, _) =>
              _button(widget.saves.every((k) => _downloads.entryFor(k) != null)),
        );

  Widget _button(bool inDownloads) {
    final there = !working && inDownloads;
    final label = there ? SaveButton.already : widget.label;
    final said = widget.what == null ? label : '$label, ${widget.what}';
    final icon = working
        ? const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Tone.print),
          )
        : Icon(there ? Icons.download_done : Icons.download_outlined, size: 22, color: Tone.print);
    return Tap(
      // Kept pressable while it works, so a remote's focus stays on it; a press then does nothing.
      onTap: working
          ? () {}
          : there
          ? widget.onOpen
          : save,
      label: said,
      builder: (_, hover) => widget.square
          ? Tooltip(
              message: said,
              excludeFromSemantics: true,
              waitDuration: const Duration(milliseconds: 600),
              child: Container(
                width: controlHeight,
                height: controlHeight,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hover ? Tone.controlHover : Tone.control,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
                ),
                child: icon,
              ),
            )
          : widget.compact
          ? Tooltip(
              message: said,
              excludeFromSemantics: true,
              waitDuration: const Duration(milliseconds: 600),
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hover ? Tone.controlHover : null,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: icon,
              ),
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
                  Text(label, style: textStyle(weight: 600, height: 1.2)),
                ],
              ),
            ),
    );
  }
}
