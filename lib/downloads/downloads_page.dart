// Downloads: the queue, live progress, and the settings that shape it.
import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../android/host.dart';
import '../app.dart';
import '../browse/browse_page.dart' show CentredPage, PageHeading, Intro;
import '../data/catalogue.dart' as data;
import '../design/empty_state.dart';
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show ThumbTitle;
import '../main.dart' show tvOverscan;
import '../player/menu_parts.dart' show MenuSegments;
import '../player/streams.dart' show watchHref;
import '../shell/dialog_buttons.dart';
import '../shell/note.dart' show showNote, showNoteWith;
import '../shell/router.dart';
import '../shell/settings_page.dart' show dialogWidth;
import 'downloads.dart';

// The speed limits to choose from, in MB/s; 0 is none.
const downloadLimits = [0, 1, 5, 10, 25];
final _phone = Platform.isAndroid || Platform.isIOS;

// Downloading or waiting its turn: what Pause stops.
bool _moving(Download d) => d.state == DownloadState.downloading || d.state == DownloadState.queued;
// Paused or failed: what Resume starts again.
bool _stopped(Download d) => d.state == DownloadState.paused || d.state == DownloadState.failed;

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key, required this.router, this.downloads, this.titleOf});

  final AppRouter router;
  // Stand in for the app's downloads and catalogue in tests.
  final Downloads? downloads;
  final data.Title? Function(String slug)? titleOf;

  bool _going(Download d) => d.state != DownloadState.done;

  @override
  Widget build(BuildContext context) {
    final d = downloads ?? app.downloads;
    final titleOf = this.titleOf ?? app.catalogue.title;
    return ListenableBuilder(
      listenable: d,
      builder: (context, _) {
        final width = MediaQuery.sizeOf(context).width;
        final g = gutter(width);
        final phone = width <= phoneWidth;
        final running = d.active.length, queued = d.waiting.length;
        final going = d.items.where(_going).toList();
        final done = d.items.where((i) => !_going(i)).toList();
        // Films and episodes played to their end (not in tests, which have no account).
        final watched = downloads == null ? d.watched(app.store.finished) : const <Download>[];
        final status = [
          if (running > 0) '$running downloading at ${bytes(d.speed)}/s',
          if (queued > 0)
            !d.mayDownload
                ? '$queued waiting for Wi-Fi${d.vpnMetered ? ' (VPN counted as mobile data)' : ''}'
                : !d.online
                ? '$queued waiting for a connection'
                : '$queued waiting',
        ].join(', ');
        // "All" only when there's more than one to act on, and something they'd change.
        final many = going.length > 1;
        final groups = [
          if (going.isNotEmpty)
            _Group(
              title: 'Downloading',
              actions: [
                if (many && going.any(_moving)) FilterButton(label: 'Pause all', onTap: d.pauseAll),
                if (many && going.any(_stopped))
                  FilterButton(label: 'Resume all', onTap: d.resumeAll),
              ],
              rows: _grouped(going, d, titleOf, done: false),
            ),
          if (done.isNotEmpty)
            _Group(
              title: 'Downloaded',
              // A swipe can't be seen, so it's said once.
              note: phone ? 'Tap to play. Swipe left to remove.' : null,
              actions: [
                if (watched.isNotEmpty)
                  FilterButton(
                    label: 'Delete watched',
                    onTap: () => _deleteWatched(context, d, watched),
                  ),
              ],
              rows: _grouped(done, d, titleOf, done: true),
            ),
        ];
        // Its rows' buttons want more room than a column of settings does.
        return CentredPage(
          width: 960,
          child: Padding(
            padding: const EdgeInsets.only(bottom: Space.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PageHeading(
                  title: 'Downloads',
                  // Why everything stopped, when it wasn't the viewer's doing, until it's resumed.
                  intro: status.isEmpty && d.held.isEmpty
                      ? null
                      : Intro([if (status.isNotEmpty) '$status.', d.held].join(' ').trim()),
                  // On a phone it sits in the top bar, where an icon fits.
                  action: phone
                      ? Tap(
                          onTap: () => showDownloadSettings(context),
                          label: 'Download settings',
                          builder: (_, hover) => SizedBox(
                            width: 44,
                            height: 44,
                            child: Icon(
                              Icons.tune,
                              size: 24,
                              color: hover ? Tone.print : Tone.print.withValues(alpha: 0.85),
                            ),
                          ),
                        )
                      : FilterButton(
                          label: 'Download settings',
                          onTap: () => showDownloadSettings(context),
                        ),
                ),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: g),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (d.items.isEmpty) _Empty(router: router),
                      for (final (i, group) in groups.indexed) ...[
                        if (i > 0) SizedBox(height: phone ? Space.s8 : Space.s12),
                        group,
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // Films stand alone; a series' episodes gather under the show, where its first one is in the
  // list. A show with some episodes saved and some still coming sits in both groups.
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
            router: router,
            downloads: downloads,
            movie: titleOf(o.slug),
          )
        else
          _Show(
            key: ValueKey('show-$o-${done ? 'done' : 'going'}'),
            items: shows[o]!,
            router: router,
            downloads: downloads,
            movie: titleOf(o as String),
          ),
    ];
  }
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
    seed: 21,
  );
}

// "Downloading" or "Downloaded": a heading, its buttons, and the rows under a hairline.
class _Group extends StatelessWidget {
  const _Group({required this.title, required this.rows, this.actions = const [], this.note});

  final String title;
  final List<Widget> rows, actions;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final phone = phoneLayout(MediaQuery.sizeOf(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The buttons move under the heading on a narrow phone.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.s4,
          runSpacing: Space.s3,
          children: [
            Text(title, style: textStyle(size: 22, weight: 600, height: 1.2)),
            if (actions.isNotEmpty)
              Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions),
          ],
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: Space.s1),
            child: Text(
              note!,
              style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
            ),
          ),
        SizedBox(height: phone ? Space.s3 : Space.s6),
        Container(height: 1, color: Tone.rule),
        ...rows,
      ],
    );
  }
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
    final running = items.where((d) => d.state == DownloadState.downloading).length;
    final size = items.fold(0, (n, d) => n + (d.total > 0 ? d.total : d.received));
    final seasons = <int, List<Download>>{};
    for (final d in items) {
      seasons.putIfAbsent(_number(d).$1, () => []).add(d);
    }
    final bySeason = seasons.length > 1 || (movie?.seasons ?? 1) > 1;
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
    // Pausing and resuming are the page's (Pause all, Resume all) or each episode's; the show
    // has only Remove all, on a phone too, where a swipe also does it.
    final actions = [
      FilterButton(
        label: 'Remove all',
        onTap: () => _confirmRemoveAll(context, first.title, items),
      ),
    ];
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
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: Space.s3),
                  Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions),
                ],
              ],
            ),
          ),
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

String _count(int n, String thing) => '$n ${n == 1 ? thing : '${thing}s'}';

// The settings open over the Downloads page when asked for, and sit in Settings too: a sheet on
// a phone, a dialog on a computer.
Future<void> showDownloadSettings(BuildContext context) {
  Widget body(BuildContext context) => ListenableBuilder(
    listenable: app.downloads,
    builder: (_, _) => DownloadSettings(downloads: app.downloads, stacked: true),
  );
  if (phoneLayout(MediaQuery.sizeOf(context))) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s5),
          child: SingleChildScrollView(child: body(sheet)),
        ),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    // Kept inside a short screen (a TV's, larger text), the settings scrolling under the title.
    builder: (dialog) => Padding(
      padding: onTv ? tvOverscan : const EdgeInsets.all(Space.s4),
      child: Center(
        child: Container(
          width: dialogWidth(dialog, 480),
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
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Download settings',
                        style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                      ),
                    ),
                    FilterButton(label: 'Done', onTap: () => Navigator.of(dialog).pop()),
                  ],
                ),
                const SizedBox(height: Space.s5),
                Flexible(child: SingleChildScrollView(child: body(dialog))),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class DownloadSettings extends StatelessWidget {
  const DownloadSettings({super.key, required this.downloads, this.stacked = false});

  final Downloads downloads;
  // One setting under another, for a narrow space.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    final d = downloads;
    final narrow = stacked || phoneLayout(MediaQuery.sizeOf(context));
    // How many parts and films come at once is Watcher's to decide; the speed limit, for a
    // shared connection, waits under Advanced.
    final parts = [
      // The one "Mobile data" choice (Settings has it too); not on a TV, which has none.
      if (Platform.isAndroid && !onTv)
        MenuSegments<MobileData>(
          label: 'Mobile data',
          value: d.mobileData,
          options: MobileData.values,
          onChange: (m) => d.setSettings(mobileData: m),
          show: (m) => mobileDataNames[m]!,
        ),
      MenuSegments<bool>(
        label: 'Next episodes by themselves',
        value: d.smart,
        options: const [true, false],
        onChange: (on) => d.setSettings(smart: on),
        show: (on) => on ? 'On' : 'Off',
      ),
    ];
    final advanced = MenuSegments<int>(
      label: 'Speed limit',
      value: d.limit ~/ (1024 * 1024),
      options: downloadLimits,
      onChange: (n) => d.setSettings(limit: n * 1024 * 1024),
      show: (n) => n == 0 ? 'None' : '$n MB/s',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (narrow)
          for (final p in parts) ...[p, const SizedBox(height: Space.s4)]
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, p) in parts.indexed) ...[
                if (i > 0) const SizedBox(width: Space.s6),
                Expanded(child: p),
              ],
            ],
          ),
        const SizedBox(height: Space.s4),
        _Advanced(open: d.limit > 0, child: advanced),
        const SizedBox(height: Space.s4),
        FutureBuilder<String>(
          future: d.place,
          builder: (_, folder) => Wrap(
            spacing: Space.s4,
            runSpacing: Space.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _phone && d.folder.isEmpty
                    ? 'Saved in Watcher’s own storage'
                    : 'Saved to ${folder.data ?? '…'}',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
              // An Android phone picks a folder with Android's own picker; a TV has none.
              if (!_phone || (Platform.isAndroid && !onTv))
                FilterButton(label: 'Change folder', onTap: () => changeDownloadFolder(context, d)),
              if (Platform.isAndroid && d.folder.isNotEmpty)
                FilterButton(
                  label: 'Use Watcher’s storage',
                  onTap: () async {
                    final before = await d.place;
                    d.setSettings(folder: '');
                    if (context.mounted) await _offerMove(context, d, before);
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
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

// The download folder changed: the films already saved in the old one can move to the new one
// too, asked once. Those that can't move stay where they are and still play.
Future<void> _offerMove(BuildContext context, Downloads d, String before) async {
  final now = await d.place;
  final root = '$before${Platform.pathSeparator}';
  final there = d.items.where((x) => x.state == DownloadState.done && x.file.startsWith(root));
  if (now == before || there.isEmpty || !context.mounted) return;
  final n = there.length;
  final yes = await _askYesNo(
    context,
    question: n == 1
        ? 'Move the film already downloaded?'
        : 'Move the $n films already downloaded?',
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
    final status = switch (d.state) {
      // Under "Downloaded", the size is all that's left to say.
      DownloadState.done => bytes(d.total),
      DownloadState.failed => d.error,
      // With no connection at all, it says so rather than seem stuck or failed.
      DownloadState.queued => [
        downloads.online ? 'Waiting' : 'Waiting for a connection',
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
        if (!done && d.state != DownloadState.failed)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.s2),
            child: _Bar(item: d),
          ),
        Text(
          status,
          style: textStyle(
            size: TypeSize.fs13,
            color: d.state == DownloadState.failed ? Tone.print : Tone.silver,
            height: 1.4,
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

    // On a phone a finished row plays when tapped, with a small button to remove it (reachable
    // by a remote or a keyboard, and for whoever doesn't swipe); one still coming keeps two:
    // pause or resume, and remove. Any row goes with a swipe too.
    if (narrow) {
      final buttons = [
        if (running)
          _IconButton(icon: Icons.pause, label: 'Pause', onTap: () => downloads.pause(d)),
        if (d.state == DownloadState.paused)
          _IconButton(icon: Icons.play_arrow, label: 'Resume', onTap: () => downloads.resume(d)),
        if (d.state == DownloadState.failed)
          _IconButton(icon: Icons.refresh, label: 'Try again', onTap: () => downloads.resume(d)),
        if (!done)
          _IconButton(icon: Icons.close, label: 'Remove', onTap: () => _confirmRemove(context, d)),
        if (done)
          _IconButton(
            icon: Icons.delete_outline,
            label: 'Remove',
            onTap: () => _confirmRemove(context, d),
          ),
        // Boxed as the others are, though the whole row plays too.
        if (done) _IconButton(icon: Icons.play_arrow, label: 'Play', onTap: play),
      ];
      Widget row(bool hover) => Container(
        padding: const EdgeInsets.symmetric(vertical: Space.s3),
        decoration: BoxDecoration(
          color: hover ? Tone.surface3 : null,
          border: const Border(bottom: BorderSide(color: Tone.rule)),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            // A narrow screen or large text: the buttons go under the words rather than
            // squeeze them into a thin column.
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
      return _swipeToRemove(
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
      );
    }

    final actions = <Widget>[
      if (done) FilterButton(label: 'Play', onTap: play),
      if (done && !_phone) FilterButton(label: 'Show in folder', onTap: () => showInFolder(d.file)),
      if (running) FilterButton(label: 'Pause', onTap: () => downloads.pause(d)),
      if (d.state == DownloadState.paused)
        FilterButton(label: 'Resume', onTap: () => downloads.resume(d)),
      if (d.state == DownloadState.failed)
        FilterButton(label: 'Try again', onTap: () => downloads.resume(d)),
      FilterButton(label: 'Remove', onTap: () => _confirmRemove(context, d)),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...thumb,
          Expanded(child: about),
          const SizedBox(width: Space.s6),
          Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions),
        ],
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

// A small square button with an icon, for a row with little room.
class _IconButton extends StatelessWidget {
  const _IconButton({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Container(
      width: controlHeight,
      height: controlHeight,
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
      ),
      child: Icon(icon, size: 18, color: Tone.print),
    ),
  );
}

// Advanced: folded away under its name until opened (open from the start when it holds a
// choice already made).
class _Advanced extends StatefulWidget {
  const _Advanced({required this.child, required this.open});

  final Widget child;
  final bool open;

  @override
  State<_Advanced> createState() => _AdvancedState();
}

class _AdvancedState extends State<_Advanced> {
  late bool open = widget.open;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Tap(
        onTap: () => setState(() => open = !open),
        label: 'Advanced',
        builder: (_, hover) => Row(
          children: [
            Text(
              'Advanced',
              style: textStyle(
                size: TypeSize.fs15,
                weight: 600,
                color: hover ? Tone.print : Tone.print.withValues(alpha: 0.85),
              ),
            ),
            const SizedBox(width: Space.s1),
            Icon(open ? Icons.expand_less : Icons.expand_more, size: 20, color: Tone.silver),
          ],
        ),
      ),
      if (open) ...[const SizedBox(height: Space.s3), widget.child],
    ],
  );
}
