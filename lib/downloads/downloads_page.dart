// Downloads: the queue, live progress, and the settings that shape it.
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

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

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app.downloads,
    builder: (context, _) {
      final d = app.downloads;
      final g = gutter(MediaQuery.sizeOf(context).width);
      final running = d.active.length, queued = d.waiting.length;
      final intro = d.items.isEmpty
          ? 'Nothing yet. Choose Download beside a stream, and it saves to this device to watch '
                'without the internet.'
          : [
              if (running > 0) '$running downloading at ${bytes(d.speed)}/s',
              if (queued > 0) d.mayDownload ? '$queued waiting' : '$queued waiting for Wi-Fi',
              if (running == 0 && queued == 0) 'Nothing downloading',
            ].join(', ');
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PageHeading(title: 'Downloads', intro: Intro('$intro.')),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: g),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _Settings(downloads: d),
                  const SizedBox(height: Space.s8),
                  if (d.items.isNotEmpty) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Queue',
                            style: textStyle(size: 22, weight: 600, height: 1.2),
                          ),
                        ),
                        FilterButton(label: 'Pause all', onTap: d.pauseAll),
                        const SizedBox(width: Space.s2),
                        FilterButton(label: 'Resume all', onTap: d.resumeAll),
                      ],
                    ),
                    const SizedBox(height: Space.s6),
                    Container(height: 1, color: Tone.rule),
                    for (final item in d.items) _Row(item: item, router: router),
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

class _Settings extends StatelessWidget {
  const _Settings({required this.downloads});

  final Downloads downloads;

  @override
  Widget build(BuildContext context) {
    final d = downloads;
    final narrow = MediaQuery.sizeOf(context).width <= phoneWidth;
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
        options: const [1, 2, 3],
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
  const _Row({required this.item, required this.router});

  final Download item;
  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final d = item;
    final downloads = app.downloads;
    final movie = app.catalogue.title(d.slug);
    final narrow = MediaQuery.sizeOf(context).width <= phoneWidth;
    final status = switch (d.state) {
      DownloadState.done => 'Downloaded, ${bytes(d.total)}',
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
    final actions = <Widget>[
      if (d.state == DownloadState.done)
        FilterButton(label: 'Play', onTap: () => router.go(watchHref(d.slug, d.ep))),
      if (d.state == DownloadState.done && !_phone)
        FilterButton(label: 'Show in folder', onTap: () => showInFolder(d.file)),
      if (d.state == DownloadState.downloading || d.state == DownloadState.queued)
        FilterButton(label: 'Pause', onTap: () => downloads.pause(d)),
      if (d.state == DownloadState.paused)
        FilterButton(label: 'Resume', onTap: () => downloads.resume(d)),
      if (d.state == DownloadState.failed)
        FilterButton(label: 'Try again', onTap: () => downloads.resume(d)),
      if (d.state != DownloadState.done) ...[
        _Arrow(icon: Icons.arrow_upward, label: 'Earlier', onTap: () => downloads.move(d, -1)),
        _Arrow(icon: Icons.arrow_downward, label: 'Later', onTap: () => downloads.move(d, 1)),
      ],
      FilterButton(label: 'Remove', onTap: () => _confirmRemove(context, d)),
    ];
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(d.title, style: textStyle(weight: 600, height: 1.4)),
        Text(
          d.label,
          style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
        ),
        const SizedBox(height: Space.s2),
        if (d.state != DownloadState.done && d.state != DownloadState.failed)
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
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 44, child: _Thumb(movie: movie)),
          const SizedBox(width: Space.s5),
          Expanded(
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      about,
                      const SizedBox(height: Space.s3),
                      Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: about),
                      const SizedBox(width: Space.s6),
                      Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  static String _size(Download d) =>
      d.total > 0 ? '${bytes(d.received)} of ${bytes(d.total)}' : bytes(d.received);

  Future<void> _confirmRemove(BuildContext context, Download d) async {
    final done = d.state == DownloadState.done;
    final choice = await showDialog<bool>(
      context: context,
      barrierColor: Tone.veil,
      builder: (context) => Center(
        child: Container(
          width: 400,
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
                Text('Remove ${d.title}?', style: textStyle(size: TypeSize.fs21, weight: 600)),
                const SizedBox(height: Space.s3),
                Text(
                  done
                      ? 'You can keep the file in its folder, or delete it from this device.'
                      : 'What has downloaded so far is deleted.',
                  style: textStyle(color: Tone.silver),
                ),
                const SizedBox(height: Space.s6),
                Wrap(
                  spacing: Space.s2,
                  runSpacing: Space.s2,
                  children: [
                    FilterButton(
                      label: done ? 'Delete the file' : 'Remove',
                      onTap: () => Navigator.of(context).pop(true),
                    ),
                    if (done)
                      FilterButton(
                        label: 'Keep the file',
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
    if (choice != null) await app.downloads.remove(d, deleteFile: choice);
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

class _Arrow extends StatelessWidget {
  const _Arrow({required this.icon, required this.label, required this.onTap});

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
