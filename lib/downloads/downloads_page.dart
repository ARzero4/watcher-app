// Downloads: the queue and its live progress. A quiet line says how things stand, then one
// toolbar row: Downloading | Downloaded, Pause or Resume all, Delete watched, and a gear to the
// download settings, which live in Settings › Downloads & data alone. Every row has the same
// icon buttons in the same order on every device: what it does next (Play, Pause, Resume, Try
// again), Show in folder on a computer, then Remove.
import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../android/host.dart';
import '../app.dart';
import '../browse/browse_page.dart' show CentredPage, PageHeading, Intro;
import '../design/chip_row.dart';
import '../data/catalogue.dart' as data;
import '../design/empty_state.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show ThumbTitle;
import '../player/menu_parts.dart' show IconBox, RowMenuItem, showRowMenu;
import '../player/streams.dart' show watchHref;
import '../shell/dialog_buttons.dart';
import '../shell/note.dart' show showNote, showNoteWith;
import '../shell/router.dart';
import '../shell/settings_page.dart' show SettingsSection;
import 'downloads.dart';

final _phone = Platform.isAndroid;

// Downloading or waiting its turn: what Pause stops.
bool _moving(Download d) => d.state == DownloadState.downloading || d.state == DownloadState.queued;
// Paused or failed: what Resume starts again.
bool _stopped(Download d) => d.state == DownloadState.paused || d.state == DownloadState.failed;

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key, required this.router, this.downloads, this.titleOf});

  final AppRouter router;
  // Stand in for the app's downloads and catalogue in tests.
  final Downloads? downloads;
  final data.Title? Function(String slug)? titleOf;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  // Downloaded (true) or Downloading (false) once chosen; until then, Downloading while anything
  // is still coming.
  bool? showDone;

  static bool _going(Download d) => d.state != DownloadState.done;

  // Each title read once (a database read and a decode), not every second a download moves; read
  // again once a newer catalogue is in.
  final _titles = <String, data.Title?>{};
  Object? _titlesFrom;

  data.Title? titleOf(String slug) {
    final given = widget.titleOf;
    final from = given ?? app.catalogueChanged.value;
    if (from != _titlesFrom) {
      _titles.clear();
      _titlesFrom = from;
    }
    return _titles.putIfAbsent(slug, () => (given ?? app.catalogue.title)(slug));
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.downloads ?? app.downloads;
    final router = widget.router;
    // Built again when what's listed changes, not every second a download moves: the parts that
    // show progress follow it themselves (Downloads.moved).
    return ListenableBuilder(
      listenable: widget.downloads == null
          ? Listenable.merge([d.shape, app.store, app.catalogueChanged])
          : d.shape,
      builder: (context, _) {
        final width = MediaQuery.sizeOf(context).width;
        final g = gutter(width);
        final phone = phoneLayout(MediaQuery.sizeOf(context));
        final going = d.items.where(_going).toList();
        final done = d.items.where((i) => !_going(i)).toList();
        final doneShown = showDone ?? going.isEmpty;
        // Films and episodes played to their end (not in tests, which have no account).
        final watched = widget.downloads == null
            ? d.watched(app.store.finished)
            : const <Download>[];
        // "All" only when there's more than one to act on. Anything stopped is started again
        // first; once all are going, they can all be paused.
        final many = going.length > 1;
        final stopped = going.any(_stopped);
        final chips = [
          ListChip(
            label: 'Downloading',
            count: going.length,
            on: !doneShown,
            onTap: () => setState(() => showDone = false),
          ),
          ListChip(
            label: 'Downloaded',
            count: done.length,
            on: doneShown,
            onTap: () => setState(() => showDone = true),
          ),
        ];
        final actions = [
          if (many && stopped)
            FilterButton(label: 'Resume all', onTap: d.resumeAll)
          else if (many && going.any(_moving))
            FilterButton(label: 'Pause all', onTap: d.pauseAll),
          if (watched.isNotEmpty)
            FilterButton(label: 'Delete watched', onTap: () => _deleteWatched(context, d, watched)),
        ];
        final gear = IconBox(
          icon: Icons.settings_outlined,
          label: 'Download settings',
          onTap: () => router.go(SettingsSection.data.path),
        );
        // One row, 44 high, never stacked. A phone's scrolls sideways under its margins, its
        // end fading while more is out of sight, the gear kept at the right.
        final toolbar = SizedBox(
          height: controlHeight,
          child: phone
              ? Row(
                  children: [
                    Expanded(
                      child: ChipRow(
                        padding: EdgeInsets.only(left: g, right: Space.s2),
                        children: [
                          ...chips,
                          if (actions.isNotEmpty) const ChipDivider(),
                          ...actions,
                        ],
                      ),
                    ),
                    gear,
                    SizedBox(width: g),
                  ],
                )
              : Padding(
                  padding: EdgeInsets.symmetric(horizontal: g),
                  child: Row(
                    children: [
                      Expanded(child: ChipRow(children: chips)),
                      for (final a in actions) ...[const SizedBox(width: Space.s3), a],
                      const SizedBox(width: Space.s3),
                      gear,
                    ],
                  ),
                ),
        );
        final shown = doneShown ? done : going;
        // Why everything stopped, when it wasn't the viewer's doing, until it's resumed.
        final held = d.held.trim();
        // Its rows' buttons want more room than a column of settings does.
        return CentredPage(
          width: 960,
          child: Padding(
            padding: const EdgeInsets.only(bottom: Space.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ListenableBuilder(
                  listenable: d.moved,
                  builder: (context, _) {
                    final summary = downloadsSummary(d);
                    return PageHeading(
                      title: 'Downloads',
                      aside: phone || d.items.isEmpty ? null : summary,
                      bottom: d.items.isEmpty ? Space.s8 : Space.s6,
                      intro: phone && d.items.isNotEmpty
                          ? Intro([summary, held].where((s) => s.isNotEmpty).join('. '))
                          : held.isEmpty
                          ? null
                          : Intro(held),
                    );
                  },
                ),
                if (d.items.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: g),
                    child: _Empty(router: router),
                  )
                else ...[
                  toolbar,
                  SizedBox(height: phone ? Space.s3 : Space.s5),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: g),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(height: 1, color: Tone.rule),
                        if (shown.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: Space.s6),
                            child: Text(
                              doneShown
                                  ? 'Nothing downloaded yet. Finished downloads wait here.'
                                  : 'Nothing downloading.',
                              style: textStyle(color: Tone.silver),
                            ),
                          ),
                        ..._grouped(shown, d, titleOf, done: doneShown),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  // Films stand alone; a series' episodes gather under the show, where its first one is in the
  // list. A show with some episodes saved and some still coming sits under both chips.
  List<Widget> _grouped(
    List<Download> items,
    Downloads downloads,
    data.Title? Function(String) titleOf, {
    required bool done,
  }) {
    final shows = <String, List<Download>>{};
    final order = <Object>[];
    for (final d in items) {
      if (d.ep == null) {
        order.add(d);
        continue;
      }
      shows
          .putIfAbsent(d.slug, () {
            order.add(d.slug);
            return [];
          })
          .add(d);
    }
    return [
      for (final o in order)
        if (o is Download)
          _Row(
            key: ValueKey('download-${o.id}'),
            item: o,
            router: widget.router,
            downloads: downloads,
            movie: titleOf(o.slug),
          )
        else
          _Show(
            key: ValueKey('show-$o-${done ? 'done' : 'going'}'),
            items: shows[o]!,
            router: widget.router,
            downloads: downloads,
            movie: titleOf(o as String),
          ),
    ];
  }
}

// The page's quiet line: what's moving, waiting, paused or failed, and the room it all takes
// ("1 downloading at 2.1 MB/s · 3 paused · 4.2 GB").
String downloadsSummary(Downloads d) {
  final running = d.active.length, queued = d.waiting.length;
  final paused = d.items.where((i) => i.state == DownloadState.paused).length;
  final failed = d.items.where((i) => i.state == DownloadState.failed).length;
  final size = d.items.fold(
    0,
    (n, i) => n + (i.state == DownloadState.done ? i.total : i.received),
  );
  return [
    if (running > 0) '$running downloading at ${bytes(d.speed)}/s',
    if (queued > 0)
      !d.mayDownload
          ? '$queued waiting for Wi-Fi${d.vpnMetered ? ' (VPN counted as mobile data)' : ''}'
          : !d.online
          ? '$queued waiting for a connection'
          : d.playbackPriority
          ? '$queued waiting for playback'
          : '$queued waiting',
    if (paused > 0) '$paused paused',
    if (failed > 0) '$failed failed',
    if (size > 0) bytes(size),
  ].join(' · ');
}

// Nothing saved yet: where saving starts, and a way there.
class _Empty extends StatelessWidget {
  const _Empty({required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => EmptyState(
    icon: Icons.download_outlined,
    text: 'Nothing downloaded yet. Choose Download on a film or show’s page to watch it here without the internet.',
    action: 'Find something to watch',
    onAction: () => router.go('/'),
  );
}

// On a phone a row is removed with a swipe to the left, after the same question its Remove
// button asks. The question removes it, so a row redrawn mid-swipe loses nothing.
Widget _swipeToRemove({
  required Key key,
  required Future<bool> Function() remove,
  required Widget child,
}) => Dismissible(
  key: key,
  direction: DismissDirection.endToStart,
  confirmDismiss: (_) => remove(),
  background: Container(
    color: Tone.surface3,
    alignment: Alignment.centerRight,
    padding: const EdgeInsets.symmetric(horizontal: Space.s5),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Remove', style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.2)),
        const SizedBox(width: Space.s2),
        const Icon(Icons.delete_outline, size: 22, color: Tone.print),
      ],
    ),
  ),
  // A long press asks too, for whoever doesn't swipe, and a screen reader offers it by name.
  child: Semantics(
    customSemanticsActions: {const CustomSemanticsAction(label: 'Remove'): () => remove()},
    child: GestureDetector(onLongPress: () => remove(), child: child),
  ),
);

// A series' episodes, gathered under the show: one line with how many and how big, that opens to
// the episodes, under each season when the show has more than one.
class _Show extends StatefulWidget {
  const _Show({
    super.key,
    required this.items,
    required this.router,
    required this.downloads,
    required this.movie,
  });

  final List<Download> items;
  final AppRouter router;
  final Downloads downloads;
  final data.Title? movie;

  @override
  State<_Show> createState() => _ShowState();
}

class _ShowState extends State<_Show> {
  // Open while any episode still needs something: downloading, waiting, paused or failed.
  late bool open = widget.items.any((d) => d.state != DownloadState.done);

  static (int, int) _number(Download d) {
    final [season, episode] = d.ep!.split(':');
    return (int.tryParse(season) ?? 0, int.tryParse(episode) ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final items = [...widget.items]
      ..sort((a, b) {
        final (s1, e1) = _number(a);
        final (s2, e2) = _number(b);
        return s1 != s2 ? s1 - s2 : e1 - e2;
      });
    final first = items.first;
    final movie = widget.movie;
    final downloads = widget.downloads;
    final narrow = phoneLayout(MediaQuery.sizeOf(context));
    final seasons = <int, List<Download>>{};
    for (final d in items) {
      seasons.putIfAbsent(_number(d).$1, () => []).add(d);
    }
    final bySeason = seasons.length > 1 || (movie?.seasons ?? 1) > 1;
    // The line under the show's name and its bar, following the episodes' progress by
    // themselves (Downloads.moved) rather than the whole show built again each second.
    Widget progress(BuildContext context, Widget? _) {
      final running = items.where((d) => d.state == DownloadState.downloading).length;
      final size = items.fold(0, (n, d) => n + (d.total > 0 ? d.total : d.received));
      final finished = items.where((d) => d.state == DownloadState.done).length;
      final summary = [
        _count(items.length, 'episode'),
        if (finished > 0 && finished < items.length) '$finished done',
        if (size > 0) bytes(size),
        if (running > 0) '$running downloading',
      ].join(', ');
      // Together, the episodes' progress so far.
      final share = items.isEmpty
          ? 0.0
          : items.fold(0.0, (n, d) => n + (d.state == DownloadState.done ? 1 : d.progress)) /
                items.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            summary,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
          ),
          if (finished < items.length)
            Padding(
              padding: const EdgeInsets.only(top: Space.s2),
              child: SizedBox(
                height: 4,
                child: LinearProgressIndicator(
                  value: share,
                  backgroundColor: Tone.rule,
                  color: Tone.print,
                ),
              ),
            ),
        ],
      );
    }

    // Pausing and resuming are the page's (Pause all, Resume all) or each episode's; the show
    // keeps Remove all behind its "⋯", where a swipe on a phone also does it.
    final more = IconBox(
      icon: Icons.more_horiz,
      label: 'More for ${first.title}',
      onTap: () => showRowMenu(
        context,
        heading: first.title,
        items: [
          RowMenuItem(
            label: items.length == 1 ? 'Remove the episode' : 'Remove all ${items.length} episodes',
            icon: Icons.delete_outline,
            onTap: () => _confirmRemoveAll(context, first.title, items),
          ),
        ],
      ),
    );
    final heading = Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 44, child: _Thumb(movie: movie)),
          SizedBox(width: narrow ? Space.s4 : Space.s5),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tap(
                  onTap: () => setState(() => open = !open),
                  label: open ? 'Close ${first.title}' : 'Open ${first.title}',
                  ring: 0,
                  builder: (_, _) => Row(
                    children: [
                      Flexible(
                        child: Text(first.title, style: textStyle(weight: 600, height: 1.4)),
                      ),
                      const SizedBox(width: Space.s2),
                      Icon(
                        open ? Icons.expand_less : Icons.expand_more,
                        size: 22,
                        color: Tone.print,
                      ),
                    ],
                  ),
                ),
                ListenableBuilder(listenable: downloads.moved, builder: progress),
              ],
            ),
          ),
          const SizedBox(width: Space.s3),
          more,
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow)
          _swipeToRemove(
            key: ValueKey('remove-${first.slug}'),
            remove: () => _confirmRemoveAll(context, first.title, items),
            child: heading,
          )
        else
          heading,
        if (open)
          Padding(
            padding: EdgeInsets.only(left: 44 + (narrow ? Space.s4 : Space.s5)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final MapEntry(key: season, value: episodes) in seasons.entries) ...[
                  if (bySeason)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.s4, bottom: Space.s1),
                      child: Text(
                        season == 0 ? 'Other episodes' : 'Season $season',
                        style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.3),
                      ),
                    ),
                  for (final d in episodes)
                    _Row(
                      key: ValueKey('download-${d.id}'),
                      item: d,
                      router: widget.router,
                      downloads: downloads,
                      movie: movie,
                      nested: true,
                    ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  // True once they're gone. Nothing saved of any yet: they go at once, with Undo, rather than a
  // question. Any copy still being looked up stops, and nothing more of them is started.
  Future<bool> _confirmRemoveAll(BuildContext context, String title, List<Download> items) async {
    if (items.every(Downloads.nothingSaved)) {
      final downloads = widget.downloads;
      final at = {for (final d in items) d: downloads.items.indexOf(d)};
      final removing = downloads.removeAll(items);
      showNote(
        context,
        'Removed ${_count(items.length, 'episode')} of $title.',
        duration: const Duration(seconds: 6),
        action: 'Undo',
        onAction: () => unawaited(removing.then((_) => downloads.putBackAll(at))),
      );
      return true;
    }
    // Only finished files can be kept, and on a phone only those outside Watcher's own storage,
    // where another app can still reach them.
    final keepable = <Download>{
      for (final d in items)
        if (d.state == DownloadState.done && !await Downloads.inOwnStorage(d.file)) d,
    };
    if (!context.mounted) return false;
    final choice = await _askRemove(
      context,
      question: 'Remove ${_count(items.length, 'episode')} of $title?',
      done: items.any((d) => d.state == DownloadState.done),
      keep: keepable.isNotEmpty,
      many: true,
    );
    if (choice == null) return false;
    // An unfinished episode's parts are no use to anyone. All leave the list at once; their
    // files are deleted after.
    await widget.downloads.removeAll(items, deleteFile: (d) => choice || !keepable.contains(d));
    return true;
  }
}

// Asks before removing: true deletes the files, false keeps finished ones in their folders,
// and null keeps the download. [done] says something is finished, and [keep] that a finished
// file could be kept.
Future<bool?> _askRemove(
  BuildContext context, {
  required String question,
  required bool done,
  required bool keep,
  bool many = false,
}) => showDialog<bool>(
  context: context,
  barrierColor: Tone.veil,
  builder: (context) => Center(
    child: Container(
      width: 400,
      margin: const EdgeInsets.all(Space.s4),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Tone.surface2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Tone.edgeSide),
      ),
      child: Material(
        type: MaterialType.transparency,
        // Scrolls when it's taller than the screen: a phone held sideways with large text had the
        // buttons run off its bottom.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.s6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(question, style: textStyle(size: TypeSize.fs21, weight: 600)),
              const SizedBox(height: Space.s3),
              Text(
                !done
                    ? 'What has downloaded so far is deleted.'
                    : !keep
                    ? (many
                          ? 'The episodes are deleted from this device.'
                          : 'It’s deleted from this device.')
                    : many
                    ? 'You can keep the files in their folders, or delete them from this device.'
                    : 'You can keep the file in its folder, or delete it from this device.',
                style: textStyle(color: Tone.silver),
              ),
              const SizedBox(height: Space.s6),
              DialogButtons(
                children: [
                  // On a TV, the remote starts on the choice that changes nothing.
                  _FocusFirst(
                    child: DialogButton(label: 'Cancel', onTap: () => Navigator.of(context).pop()),
                  ),
                  if (keep)
                    DialogButton(
                      label: many ? 'Keep the files' : 'Keep the file',
                      onTap: () => Navigator.of(context).pop(false),
                    ),
                  DialogButton(
                    label: !keep
                        ? 'Remove'
                        : many
                        ? 'Delete the files'
                        : 'Delete the file',
                    primary: true,
                    onTap: () => Navigator.of(context).pop(true),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  ),
);

// On a TV, the remote's focus starts on [child] (Cancel), so a first press of OK, or a press
// meant for something behind, can't delete anything. Elsewhere it does nothing.
class _FocusFirst extends StatefulWidget {
  const _FocusFirst({required this.child});

  final Widget child;

  @override
  State<_FocusFirst> createState() => _FocusFirstState();
}

class _FocusFirstState extends State<_FocusFirst> {
  final _outer = FocusNode(skipTraversal: true, canRequestFocus: false);

  @override
  void initState() {
    super.initState();
    if (!onTv) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _outer.descendants.where((n) => n.canRequestFocus).firstOrNull?.requestFocus();
    });
  }

  @override
  void dispose() {
    _outer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(focusNode: _outer, child: widget.child);
}

// A row that leaves the list (removed, finished, moved under the other chip) while a remote's
// focus is on one of its buttons hands the focus to the row now where it was, or the nearest,
// on the button in the same place, rather than let it drop to the chips at the top.
class _HoldsFocus extends StatefulWidget {
  const _HoldsFocus({required this.child});

  final Widget child;

  @override
  State<_HoldsFocus> createState() => _HoldsFocusState();
}

class _HoldsFocusState extends State<_HoldsFocus> {
  static final _shown = <_HoldsFocusState>{};
  final node = FocusNode(skipTraversal: true, canRequestFocus: false, debugLabel: 'download row');
  // Where the focus was in it last, on screen.
  Rect? at;

  @override
  void initState() {
    super.initState();
    _shown.add(this);
    node.addListener(noteFocus);
  }

  void noteFocus() {
    final focused = FocusManager.instance.primaryFocus;
    if (node.hasFocus && focused != null && focused.context != null) at = focused.rect;
  }

  @override
  void dispose() {
    _shown.remove(this);
    final was = node.hasFocus ? at : null;
    final scope = node.nearestScope;
    node.dispose();
    if (was != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Something over the page took it meanwhile (a dialog, a sheet): left there.
        final now = FocusManager.instance.primaryFocus;
        if (now != null && now != scope && now.nearestScope != scope) return;
        double off(Rect r) => (r.center - was.center).distanceSquared;
        FocusNode? best;
        for (final row in _shown) {
          if (!row.mounted) continue;
          for (final n in row.node.traversalDescendants) {
            if (n.context == null) continue;
            if (best == null || off(n.rect) < off(best.rect)) best = n;
          }
        }
        best?.requestFocus();
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(focusNode: node, child: widget.child);
}

String _count(int n, String thing) => '$n ${n == 1 ? thing : '${thing}s'}';

// Downloads saved in Watcher's own storage again (Android), with the offer to move what's
// already saved in the folder chosen before.
Future<void> useOwnStorage(BuildContext context, Downloads d) async {
  final before = await d.place;
  d.setSettings(folder: '');
  if (context.mounted) await _offerMove(context, d, before);
}

// Another folder for downloads, chosen with the system's picker (Android's own on a phone),
// with the offer to move what's already saved there.
Future<void> changeDownloadFolder(BuildContext context, Downloads d) async {
  if (Platform.isAndroid) return _chooseOnPhone(context, d);
  final chosen = await getDirectoryPath();
  if (chosen == null) return;
  final before = await d.place;
  d.setSettings(folder: chosen);
  if (context.mounted) await _offerMove(context, d, before);
}

// A folder of the phone's own for downloads: chosen with Android's picker, and written to
// straight away where Android lets Watcher (Download, from Android 11); anywhere else first asks
// for access to the phone's storage. New downloads go there; ones already saved stay put.
Future<void> _chooseOnPhone(BuildContext context, Downloads d) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  // Clear of a phone's tab bar (note.dart).
  void note(String text) => showNoteWith(messenger, text, duration: const Duration(seconds: 8));
  final chosen = await AndroidHost.chooseFolder();
  if (chosen == null) return;
  final path = chosen.path;
  if (path.isEmpty) {
    return note('That folder isn’t on this phone or its SD card. Choose one that is.');
  }
  if (!await Downloads.canWrite(path)) {
    if (!context.mounted) return;
    final go = await _askAccess(context);
    if (go != true) return;
    if (!await AndroidHost.askStorage() || !await Downloads.canWrite(path)) {
      return note(
        'Watcher can’t save to that folder. Allow it access to the phone’s storage, or choose '
        'another folder.',
      );
    }
  }
  final before = await d.place;
  d.setSettings(folder: path);
  if (context.mounted) await _offerMove(context, d, before);
  note(
    chosen.onCard
        ? 'Before Android 11, Watcher can save to an SD card only in its own folder there. New '
              'downloads are saved to $path.'
        : 'New downloads are saved to $path.',
  );
}

// The download folder changed: what's already saved in the old one can move to the new one
// too, asked once. Those that can't move stay where they are and still play.
Future<void> _offerMove(BuildContext context, Downloads d, String before) async {
  final now = await d.place;
  final root = '$before${Platform.pathSeparator}';
  final there = d.items.where((x) => x.state == DownloadState.done && x.file.startsWith(root));
  if (now == before || there.isEmpty || !context.mounted) return;
  final n = there.length;
  final yes = await _askYesNo(
    context,
    // Films and episodes alike.
    question: n == 1 ? 'Move the download already saved?' : 'Move the $n downloads already saved?',
    text: 'They move from $before to the new folder. Otherwise they stay where they are.',
    yes: n == 1 ? 'Move it' : 'Move them',
    no: 'Leave them',
  );
  if (yes != true || !context.mounted) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final moved = await d.moveAll(before, now);
  showNoteWith(
    messenger,
    moved == n
        ? (n == 1 ? 'Moved.' : 'Moved all $n.')
        : 'Moved $moved of $n. The rest stay in $before (in use, or no room).',
    duration: const Duration(seconds: 6),
  );
}

// Delete the downloads of what's been played to its end, after asking.
Future<void> _deleteWatched(BuildContext context, Downloads d, List<Download> watched) async {
  final n = watched.length;
  final yes = await _askYesNo(
    context,
    question: n == 1 ? 'Delete 1 watched download?' : 'Delete $n watched downloads?',
    text: 'Films and episodes played to their end are deleted from this device.',
    yes: 'Delete',
    no: 'Cancel',
  );
  if (yes != true) return;
  await Future.wait([for (final x in watched) d.remove(x)]);
}

Future<bool?> _askYesNo(
  BuildContext context, {
  required String question,
  required String text,
  required String yes,
  required String no,
}) => showDialog<bool>(
  context: context,
  barrierColor: Tone.veil,
  builder: (context) => Center(
    child: Container(
      width: 400,
      margin: const EdgeInsets.symmetric(horizontal: Space.s4),
      padding: const EdgeInsets.all(Space.s6),
      decoration: BoxDecoration(
        color: Tone.surface2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Tone.edgeSide),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(question, style: textStyle(size: TypeSize.fs21, weight: 600)),
            const SizedBox(height: Space.s3),
            Text(text, style: textStyle(color: Tone.silver)),
            const SizedBox(height: Space.s6),
            DialogButtons(
              children: [
                // On a TV, the remote starts on the choice that changes nothing.
                _FocusFirst(
                  child: DialogButton(label: no, onTap: () => Navigator.of(context).pop(false)),
                ),
                DialogButton(
                  label: yes,
                  primary: true,
                  onTap: () => Navigator.of(context).pop(true),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  ),
);

// Says why Android is about to ask, and that the page it opens has one switch to turn on.
Future<bool?> _askAccess(BuildContext context) => showDialog<bool>(
  context: context,
  barrierColor: Tone.veil,
  builder: (context) => Center(
    child: Container(
      width: 400,
      margin: const EdgeInsets.symmetric(horizontal: Space.s4),
      padding: const EdgeInsets.all(Space.s6),
      decoration: BoxDecoration(
        color: Tone.surface2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Tone.edgeSide),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Allow access to save there', style: textStyle(size: TypeSize.fs21, weight: 600)),
            const SizedBox(height: Space.s3),
            Text(
              'To save films outside its own storage, Watcher needs access to the phone’s '
              'storage. Android asks next, or opens a page where you turn on access for Watcher, '
              'then come back.',
              style: textStyle(color: Tone.silver),
            ),
            const SizedBox(height: Space.s6),
            DialogButtons(
              children: [
                DialogButton(label: 'Cancel', onTap: () => Navigator.of(context).pop(false)),
                DialogButton(
                  label: 'Continue',
                  primary: true,
                  onTap: () => Navigator.of(context).pop(true),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  ),
);

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.item,
    required this.router,
    required this.downloads,
    required this.movie,
    this.nested = false,
  });

  final Download item;
  final AppRouter router;
  final Downloads downloads;
  final data.Title? movie;
  // Under its show: no poster, and the episode says what it is.
  final bool nested;

  @override
  Widget build(BuildContext context) {
    final d = item;
    final narrow = phoneLayout(MediaQuery.sizeOf(context));
    final done = d.state == DownloadState.done;
    final running = _moving(d);
    void play() => router.go(watchHref(d.slug, d.ep));
    // Under its season's heading, the season needn't be said again.
    final episode = d.label.replaceFirst(RegExp(r'^Season \d+, episode'), 'Episode');
    // What it's doing, and its bar: followed as it moves (Downloads.moved), not with the row.
    String status() => switch (d.state) {
      // Under "Downloaded", the size is all that's left to say.
      DownloadState.done => bytes(d.total),
      DownloadState.failed => d.error,
      // With no connection at all, it says so rather than seem stuck or failed.
      // Held by "Wi-Fi only" on mobile data, it says what it waits for.
      DownloadState.queued => [
        !downloads.online
            ? 'Waiting for a connection'
            : !downloads.mayDownload
            ? 'Waiting for Wi-Fi'
            : downloads.playbackPriority
            ? 'Waiting for playback'
            : 'Waiting',
        if (d.received > 0) _size(d),
      ].join(', '),
      DownloadState.paused => 'Paused, ${_size(d)}',
      // A torrent with few peers waits for more, which can take minutes.
      // An episode queued with its series: its copy is being looked up.
      DownloadState.downloading when d.finding => 'Finding a copy',
      DownloadState.downloading when d.waitingForPeers => [
        _size(d),
        switch (d.peers) {
          null => 'Waiting for peers',
          0 => 'Waiting for peers, none connected',
          final n => 'Waiting for peers, $n connected',
        },
      ].join(', '),
      DownloadState.downloading => [
        _size(d),
        if (d.speed > 0) '${bytes(d.speed)}/s',
        if (d.left != null) timeLeft(d.left!),
        if (d.connections > 1) '${d.connections} parts at once',
      ].join(', '),
    };
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (nested)
          Text(episode, style: textStyle(weight: 500, height: 1.4))
        else ...[
          Text(d.title, style: textStyle(weight: 600, height: 1.4)),
          Text(
            d.label,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
          ),
        ],
        const SizedBox(height: Space.s2),
        ListenableBuilder(
          listenable: downloads.moved,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!done && d.state != DownloadState.failed)
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.s2),
                  child: _Bar(item: d),
                ),
              Text(
                status(),
                style: textStyle(
                  size: TypeSize.fs13,
                  color: d.state == DownloadState.failed ? Tone.print : Tone.silver,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    final thumb = [
      if (!nested) ...[
        SizedBox(width: 44, child: _Thumb(movie: movie)),
        SizedBox(width: narrow ? Space.s4 : Space.s5),
      ],
    ];

    // The same buttons in the same order everywhere: what the row does next, Show in folder
    // where there's a folder to show (a computer), then Remove.
    final buttons = [
      if (done)
        IconBox(icon: Icons.play_arrow, label: 'Play', onTap: play)
      else if (running)
        IconBox(icon: Icons.pause, label: 'Pause', onTap: () => downloads.pause(d))
      else if (d.state == DownloadState.paused)
        IconBox(icon: Icons.download, label: 'Resume', onTap: () => downloads.resume(d))
      else if (d.state == DownloadState.failed)
        IconBox(icon: Icons.refresh, label: 'Try again', onTap: () => downloads.resume(d)),
      if (done && !_phone)
        IconBox(
          icon: Icons.folder_open_outlined,
          label: 'Show in folder',
          onTap: () => showInFolder(d.file),
        ),
      IconBox(icon: Icons.delete_outline, label: 'Remove', onTap: () => _confirmRemove(context, d)),
    ];

    // On a phone a finished row plays when tapped too, and any row goes with a swipe.
    Widget row(bool hover) => Container(
      padding: EdgeInsets.symmetric(vertical: narrow ? Space.s3 : Space.s4),
      decoration: BoxDecoration(
        color: hover ? Tone.surface3 : null,
        border: const Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          // A narrow screen or large text: the buttons go under the words rather than squeeze
          // them into a thin column.
          final room =
              box.maxWidth -
              (nested ? 0 : 44 + Space.s4) -
              buttons.length * (controlHeight + Space.s2);
          final under = room < 200 * MediaQuery.textScalerOf(context).scale(1);
          if (!under) {
            return Row(
              children: [
                ...thumb,
                Expanded(child: about),
                SizedBox(width: narrow ? 0 : Space.s4),
                for (final b in buttons) ...[const SizedBox(width: Space.s2), b],
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ...thumb,
                  Expanded(child: about),
                ],
              ),
              const SizedBox(height: Space.s2),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (final (i, b) in buttons.indexed) ...[
                    if (i > 0) const SizedBox(width: Space.s2),
                    b,
                  ],
                ],
              ),
            ],
          );
        },
      ),
    );
    if (!narrow) return _HoldsFocus(child: row(false));
    return _HoldsFocus(
      child: _swipeToRemove(
        key: ValueKey('remove-${d.id}'),
        remove: () => _confirmRemove(context, d),
        child: done
            ? Tap(
                onTap: play,
                label: 'Play ${nested ? episode : d.title}',
                ring: 0,
                builder: (_, hover) => row(hover),
              )
            : row(false),
      ),
    );
  }

  static String _size(Download d) =>
      d.total > 0 ? '${bytes(d.received)} of ${bytes(d.total)}' : bytes(d.received);

  // True once it's gone. A finished film in Watcher's own storage on a phone isn't offered to
  // be kept: once it's out of the list, no app could reach it.
  Future<bool> _confirmRemove(BuildContext context, Download d) async {
    // Nothing saved yet: gone at once, with Undo rather than a question.
    if (Downloads.nothingSaved(d)) {
      final at = downloads.items.indexOf(d);
      final removing = downloads.remove(d);
      showNote(
        context,
        'Removed ${nested ? d.label : d.title}.',
        duration: const Duration(seconds: 6),
        action: 'Undo',
        onAction: () => unawaited(removing.then((_) => downloads.putBack(d, at))),
      );
      return true;
    }
    final keepable = d.state == DownloadState.done && !await Downloads.inOwnStorage(d.file);
    if (!context.mounted) return false;
    final choice = await _askRemove(
      context,
      question: 'Remove ${nested ? '${d.title}, ${d.label}' : d.title}?',
      done: d.state == DownloadState.done,
      keep: keepable,
    );
    if (choice == null) return false;
    unawaited(downloads.remove(d, deleteFile: choice || !keepable));
    return true;
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.item});

  final Download item;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) => SizedBox(
      height: 4,
      child: Stack(
        children: [
          Container(color: Tone.rule),
          // Each part's progress shows where it is in the file, so boost can be seen working.
          if (item.ranges && item.total > 0)
            for (final p in item.parts)
              Positioned(
                left: box.maxWidth * p[0] / item.total,
                width: box.maxWidth * p[2] / item.total,
                top: 0,
                bottom: 0,
                child: Container(color: Tone.print),
              )
          else
            FractionallySizedBox(
              widthFactor: item.progress,
              child: Container(color: Tone.print),
            ),
        ],
      ),
    ),
  );
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.movie});

  final data.Title? movie;

  @override
  Widget build(BuildContext context) {
    final m = movie;
    if (m == null) {
      return const AspectRatio(
        aspectRatio: 2 / 3,
        child: ColoredBox(color: Tone.rule),
      );
    }
    if (m.poster == null) return ThumbTitle(movie: m);
    return Picture(url: data.posterUrl(m.poster!, 92), aspect: 2 / 3);
  }
}
