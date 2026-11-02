// The pop-up listing what the add-ons offer for a film or episode, as
// src/components/StreamPicker.jsx.
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';
import '../downloads/downloads.dart';
import 'streams.dart';

Future<void> showStreamPicker(
  BuildContext context,
  AppRouter router,
  data.Title movie,
  String? ep,
) => showDialog(
  context: context,
  barrierColor: Tone.veil,
  builder: (_) => _Picker(router: router, movie: movie, ep: ep),
);

class _Picker extends StatefulWidget {
  const _Picker({required this.router, required this.movie, required this.ep});

  final AppRouter router;
  final data.Title movie;
  final String? ep;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  late final Future<StreamAnswer> answer = findStreams(app.api, widget.movie, widget.ep);

  void close() => Navigator.of(context).pop();

  void choose(Stream s) {
    close();
    if (s.playsHere) {
      widget.router.go(watchHref(widget.movie.slug, widget.ep, {'pick': streamKey(s.url)}));
    } else if (s.externalUrl != null) {
      openLink(s.externalUrl!);
    }
  }

  Future<void> save(Stream s) async {
    await app.downloads.add(
      slug: widget.movie.slug,
      title: widget.movie.title,
      stream: s,
      ep: widget.ep,
      year: widget.movie.year,
    );
    if (mounted) setState(() {});
  }

  Widget note(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.s5),
    child: Text(text, style: textStyle(color: Tone.silver)),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Center(
      child: Container(
        width: (size.width - 32).clamp(0, 440),
        constraints: BoxConstraints(maxHeight: (size.height * 0.8).clamp(0, 640)),
        clipBehavior: Clip.antiAlias,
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
              Container(
                color: Tone.surface3,
                padding: const EdgeInsets.symmetric(horizontal: Space.s6, vertical: Space.s4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Choose a stream',
                      style: textStyle(size: TypeSize.fs28, weight: 600, height: 1.2),
                    ),
                    Tap(
                      onTap: close,
                      builder: (_, _) => Text(
                        'Close',
                        style: textStyle(weight: 500, height: 1.2).copyWith(
                          decoration: TextDecoration.underline,
                          decorationColor: Tone.ruleStrong,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(Space.s6, Space.s5, Space.s6, Space.s8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        widget.movie.title,
                        style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.3),
                      ),
                      if (widget.ep != null)
                        Text(
                          episodeLabel(widget.ep!),
                          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                        ),
                      FutureBuilder<StreamAnswer>(
                        future: answer,
                        builder: (_, snapshot) {
                          final found = snapshot.data;
                          if (found == null) return note('Looking…');
                          if (found.error) {
                            return note('Streams couldn’t load. Try again in a moment.');
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (found.streams.isEmpty) note('Nothing can play this here yet.'),
                              if (found.streams.isNotEmpty) const SizedBox(height: Space.s4),
                              for (final s in found.streams)
                                _Row(
                                  stream: s,
                                  onTap: () => choose(s),
                                  onSave: Downloads.canSave(s) ? () => save(s) : null,
                                ),
                              if (found.skipped > 0)
                                note('Left out: ${leftOut(found.skippedWhy)}.'),
                              if (found.failed.isNotEmpty)
                                note('Not answering: ${found.failed.join(', ')}.'),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.stream, required this.onTap, required this.onSave});

  final Stream stream;
  final VoidCallback onTap;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final s = stream;
    final detail = s.description ?? s.title;
    final source = [
      s.addon,
      if (!s.playsHere) 'opens elsewhere',
      if (s.cantSeek) 'can’t skip ahead',
      if (s.licence != null) 'approved: ${s.licence}',
    ].join(', ');
    final style = textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4);
    final saved = app.downloads.has(s.url);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Tap(
            onTap: onTap,
            ring: 0,
            builder: (_, hover) => Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.s3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    style: textStyle(height: 1.4).copyWith(
                      decoration: hover ? TextDecoration.underline : TextDecoration.none,
                      decorationColor: Tone.print,
                    ),
                  ),
                  if (detail != null) Text(detail, style: style),
                  Text(source, style: style),
                ],
              ),
            ),
          ),
        ),
        if (onSave != null)
          Padding(
            padding: const EdgeInsets.only(left: Space.s3, top: Space.s3),
            child: FilterButton(label: saved ? 'Saving' : 'Download', onTap: saved ? null : onSave),
          ),
      ],
    );
  }
}
