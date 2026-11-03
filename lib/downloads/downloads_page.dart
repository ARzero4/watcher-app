// Downloads: the queue, live progress, and the settings that shape it.
import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../app.dart';
import '../browse/browse_page.dart' show PageHeading, Intro;
import '../data/catalogue.dart' as data;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show ThumbTitle;
import '../player/menu_parts.dart' show MenuSegments;
import '../player/streams.dart' show watchHref;
import '../shell/router.dart';
import 'downloads.dart';

const _limits = [0, 1, 5, 10, 25];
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
        final status = [
          if (running > 0) '$running downloading at ${bytes(d.speed)}/s',
          if (queued > 0) d.mayDownload ? '$queued waiting' : '$queued waiting for Wi-Fi',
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
              rows: _grouped(done, d, titleOf, done: true),
            ),
        ];
        return Padding(
          padding: const EdgeInsets.only(bottom: Space.s24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PageHeading(
                title: 'Downloads',
                intro: status.isEmpty ? null : Intro('$status.'),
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 60 * 9.1),
        child: Text(
          'Nothing downloaded yet. Choose Download on a film or show’s page to watch it here '
          'without the internet.',
          style: textStyle(color: Tone.silver),
        ),
      ),
      const SizedBox(height: Space.s5),
      FilterButton(label: 'Find something to watch', onTap: () => router.go('/')),
    ],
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
    final phone = MediaQuery.sizeOf(context).width <= phoneWidth;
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
    final narrow = MediaQuery.sizeOf(context).width <= phoneWidth;
    final running = items.where((d) => d.state == DownloadState.downloading).length;
    final size = items.fold(0, (n, d) => n + (d.total > 0 ? d.total : d.received));
    final seasons = <int, List<Download>>{};
    for (final d in items) {
      seasons.putIfAbsent(_number(d).$1, () => []).add(d);
    }
    final bySeason = seasons.length > 1 || (movie?.seasons ?? 1) > 1;
    final summary = [
      _count(items.length, 'episode'),
      if (size > 0) bytes(size),
      if (running > 0) '$running downloading',
    ].join(', ');
    final actions = [
      if (items.any(_moving))
        FilterButton(
          label: 'Pause',
          onTap: () {
            for (final d in items.where(_moving)) {
              downloads.pause(d);
            }
          },
        ),
      if (items.any(_stopped))
        FilterButton(
          label: 'Resume',
          onTap: () {
            for (final d in items.where(_stopped)) {
              downloads.resume(d);
            }
          },
        ),
      // A phone removes the show with a swipe instead.
      if (!narrow)
        FilterButton(label: 'Remove', onTap: () => _confirmRemoveAll(context, first.title, items)),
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

  // True once they're gone.
  Future<bool> _confirmRemoveAll(BuildContext context, String title, List<Download> items) async {
    final done = items.any((d) => d.state == DownloadState.done);
    final choice = await _askRemove(
      context,
      question: 'Remove ${_count(items.length, 'episode')} of $title?',
      done: done,
      many: true,
    );
    if (choice == null) return false;
    // Only finished files are kept: an unfinished episode's parts are no use to anyone. All
    // leave the list at once; their files are deleted after.
    await Future.wait([
      for (final d in items)
        widget.downloads.remove(d, deleteFile: choice || d.state != DownloadState.done),
    ]);
    return true;
  }
}

// Asks before removing: true deletes the files, false keeps finished ones in their folders,
// and null keeps the download.
Future<bool?> _askRemove(
  BuildContext context, {
  required String question,
  required bool done,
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
                  : many
                  ? 'You can keep the files in their folders, or delete them from this device.'
                  : 'You can keep the file in its folder, or delete it from this device.',
              style: textStyle(color: Tone.silver),
            ),
            const SizedBox(height: Space.s6),
            Wrap(
              spacing: Space.s2,
              runSpacing: Space.s2,
              children: [
                FilterButton(
                  label: !done
                      ? 'Remove'
                      : many
                      ? 'Delete the files'
                      : 'Delete the file',
                  onTap: () => Navigator.of(context).pop(true),
                ),
                if (done)
                  FilterButton(
                    label: many ? 'Keep the files' : 'Keep the file',
                    onTap: () => Navigator.of(context).pop(false),
                  ),
                FilterButton(label: 'Cancel', onTap: () => Navigator.of(context).pop()),
              ],
            ),
          ],
        ),
      ),
    ),
  ),
);

String _count(int n, String thing) => '$n ${n == 1 ? thing : '${thing}s'}';

// The settings open over the Downloads page when asked for, and sit in Settings too: a sheet on
// a phone, a dialog on a computer.
Future<void> showDownloadSettings(BuildContext context) {
  Widget body(BuildContext context) => ListenableBuilder(
    listenable: app.downloads,
    builder: (_, _) => DownloadSettings(downloads: app.downloads, stacked: true),
  );
  if (MediaQuery.sizeOf(context).width <= phoneWidth) {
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
    builder: (dialog) => Center(
      child: Container(
        width: 480,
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
              body(dialog),
            ],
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
    final narrow = stacked || MediaQuery.sizeOf(context).width <= phoneWidth;
    final parts = [
      MenuSegments<int>(
        label: 'Boost: parts downloaded at once',
        value: d.boost,
        options: const [1, 2, 4, 8],
        onChange: (n) => d.setSettings(boost: n),
        show: (n) => n == 1 ? 'Off' : '$n×',
      ),
      MenuSegments<int>(
        label: 'Downloads at once',
        value: d.atOnce,
        options: const [1, 2, 3, 4, 6, 8],
        onChange: (n) => d.setSettings(atOnce: n),
        show: (n) => '$n',
      ),
      MenuSegments<int>(
        label: 'Speed limit',
        value: d.limit ~/ (1024 * 1024),
        options: _limits,
        onChange: (n) => d.setSettings(limit: n * 1024 * 1024),
        show: (n) => n == 0 ? 'None' : '$n MB/s',
      ),
      if (_phone)
        MenuSegments<bool>(
          label: 'Only on Wi-Fi',
          value: d.wifiOnly,
          options: const [true, false],
          onChange: (on) => d.setSettings(wifiOnly: on),
          show: (on) => on ? 'On' : 'Off',
        ),
    ];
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
        FutureBuilder<String>(
          future: d.place,
          builder: (_, folder) => Wrap(
            spacing: Space.s4,
            runSpacing: Space.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _phone ? 'Saved in Watcher’s own storage' : 'Saved to ${folder.data ?? '…'}',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
              // A phone can't hand the app a plain folder to write to.
              if (!_phone)
                FilterButton(
                  label: 'Change folder',
                  onTap: () async {
                    final chosen = await getDirectoryPath();
                    if (chosen != null) d.setSettings(folder: chosen);
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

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
    final narrow = MediaQuery.sizeOf(context).width <= phoneWidth;
    final done = d.state == DownloadState.done;
    final running = _moving(d);
    void play() => router.go(watchHref(d.slug, d.ep));
    // Under its season's heading, the season needn't be said again.
    final episode = d.label.replaceFirst(RegExp(r'^Season \d+, episode'), 'Episode');
    final status = switch (d.state) {
      // Under "Downloaded", the size is all that's left to say.
      DownloadState.done => bytes(d.total),
      DownloadState.failed => d.error,
      DownloadState.queued => d.received > 0 ? 'Waiting, ${_size(d)}' : 'Waiting',
      DownloadState.paused => 'Paused, ${_size(d)}',
      DownloadState.downloading => [
        _size(d),
        if (d.speed > 0) '${bytes(d.speed)}/s',
        if (d.left != null) timeLeft(d.left!),
        if (d.parts.length > 1) '${d.parts.length} parts at once',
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

    // On a phone a finished row plays when tapped, and one still coming keeps two small
    // buttons: pause or resume, and remove. Any row goes with a swipe.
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
      ];
      Widget row(bool hover) => Container(
        padding: const EdgeInsets.symmetric(vertical: Space.s3),
        decoration: BoxDecoration(
          color: hover ? Tone.surface3 : null,
          border: const Border(bottom: BorderSide(color: Tone.rule)),
        ),
        child: Row(
          children: [
            ...thumb,
            Expanded(child: about),
            for (final b in buttons) ...[const SizedBox(width: Space.s2), b],
            if (done) ...[
              const SizedBox(width: Space.s2),
              const Icon(Icons.play_arrow, size: 26, color: Tone.print),
            ],
          ],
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
      if (!done) ...[
        _IconButton(icon: Icons.arrow_upward, label: 'Earlier', onTap: () => downloads.move(d, -1)),
        _IconButton(icon: Icons.arrow_downward, label: 'Later', onTap: () => downloads.move(d, 1)),
      ],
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

  // True once it's gone.
  Future<bool> _confirmRemove(BuildContext context, Download d) async {
    final choice = await _askRemove(
      context,
      question: 'Remove ${nested ? '${d.title}, ${d.label}' : d.title}?',
      done: d.state == DownloadState.done,
    );
    if (choice == null) return false;
    unawaited(downloads.remove(d, deleteFile: choice));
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
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
      ),
      child: Icon(icon, size: 18, color: Tone.print),
    ),
  );
}
