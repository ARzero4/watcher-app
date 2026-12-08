// A series' seasons and episodes, one season at a time, as src/components/Episodes.jsx. A
// long-running show can have thousands, so they show a page at a time.
import 'package:material_ui/material_ui.dart';

import '../app.dart';

import '../browse/dropdown.dart';
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show Option;
import '../design/picture.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show SaveButton;

const _page = 100;
const _stills = 'https://image.tmdb.org/t/p/w300/';

// `0` is where episodes with no season number are gathered.
String seasonLabel(int season, bool only) =>
    season != 0 ? 'Season $season' : (only ? 'All episodes' : 'Other');

class Episodes extends StatefulWidget {
  const Episodes({
    super.key,
    required this.seasons,
    required this.onPlay,
    this.onSave,
    this.onSaveSeason,
    this.remember,
    this.watching,
    this.upNext,
    this.saveSlug,
    this.onOpenDownloads,
  });

  final List<data.Season> seasons;
  // What the season chosen is kept under while Watcher runs, so coming back from an episode
  // shows the same season.
  final String? remember;
  // The season being watched, which the list opens on when none was chosen.
  final int? watching;
  // The episode waiting next ("1:2"), once the one before it was finished.
  final String? upNext;
  final void Function(int season, int number) onPlay;
  // Saves one episode to this device; it says how that went.
  final Future<String> Function(int season, int number)? onSave;
  // Saves every episode of a season, in one quality chosen once.
  final Future<String> Function(int season)? onSaveSeason;
  // The series as Downloads names it, so a Download button can say its episode or season is
  // already there; and opening Downloads from such a button.
  final String? saveSlug;
  final VoidCallback? onOpenDownloads;

  // An episode as Downloads names it.
  String? savedAs(int season, int? number) =>
      saveSlug == null || number == null || number == 0 ? null : '$saveSlug/$season:$number';

  @override
  State<Episodes> createState() => _EpisodesState();
}

class _EpisodesState extends State<Episodes> {
  // How much of an episode was watched, from the place saved for it (under the series' slug,
  // which [Episodes.remember] is).
  double? watchedPart(int season, int? number) {
    final slug = widget.remember;
    if (slug == null || number == null) return null;
    final saved = app.store.resumeOf('$slug/$season:$number');
    if (saved == null) return null;
    return ((saved['time'] as num?) ?? 0) / (saved['duration'] as num);
  }

  // Played to its end, or the whole series marked as watched.
  bool finished(int season, int? number) {
    final slug = widget.remember;
    if (slug == null || number == null) return false;
    return app.store.finished('$slug/$season:$number') || app.store.watched(slug);
  }

  // An episode held: marked watched or not, every one before it in the season, or the whole
  // season, by hand.
  Future<void> marks(BuildContext context, data.Season season, int number) async {
    final slug = widget.remember!;
    final numbered = [
      for (final e in season.episodes)
        if (e.number != null && e.number != 0) e.number!,
    ];
    String key(int n) => '$slug/${season.number}:$n';
    final done = app.store.finished(key(number));
    final choices = <(String, VoidCallback)>[
      (
        done ? 'Mark as not watched' : 'Mark as watched',
        () => app.store.setEpisodesWatched([key(number)], !done),
      ),
      if (numbered.any((n) => n < number))
        (
          'Mark all before this as watched',
          () => app.store.setEpisodesWatched([
            for (final n in numbered)
              if (n < number) key(n),
          ], true),
        ),
      (
        'Mark ${seasonLabel(season.number, false).toLowerCase()} as watched',
        () => app.store.setEpisodesWatched([for (final n in numbered) key(n)], true),
      ),
    ];
    await showDialog<void>(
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
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s2),
                  child: Text(
                    'Episode $number',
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
                      height: 48,
                      color: hover ? Tone.surface3 : null,
                      padding: const EdgeInsets.symmetric(horizontal: Space.s5),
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
    );
  }

  static final _chosen = <String, int>{};
  late int? chosen = _chosen[widget.remember] ?? widget.watching;
  int shown = _page;

  void choose(int season) => setState(() {
    chosen = season;
    shown = _page;
    if (widget.remember != null) _chosen[widget.remember!] = season;
  });

  @override
  Widget build(BuildContext context) {
    final seasons = widget.seasons;
    final only = seasons.length == 1;
    final season = seasons.firstWhere((s) => s.number == chosen, orElse: () => seasons.first);
    final episodes = season.episodes;
    // Running times are patchy in the data: a lone one in a season looks like a mistake.
    final timed = episodes.every((e) => e.runtime != null && e.runtime != 0);
    // Images line up in a column, so a season with any keeps the space on every row.
    final pictured = episodes.any((e) => e.still != null);
    final narrow = MediaQuery.sizeOf(context).width <= 600;
    // Beside the season picker, saying it saves the whole season.
    final saveSeason = season.number != 0 && widget.onSaveSeason != null
        ? SaveButton(
            key: ValueKey('save-season-${season.number}'),
            label: 'Download season',
            onSave: () => widget.onSaveSeason!(season.number),
            saves: [for (final e in episodes) ?widget.savedAs(season.number, e.number)],
            onOpen: widget.onOpenDownloads,
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The season, and saving all of it, first; the episodes' heading under them.
        // Side by side, or one above the other when large text needs the room.
        if (!only || saveSeason != null) ...[
          Wrap(
            spacing: Space.s3,
            runSpacing: Space.s3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!only)
                SizedBox(
                  width: narrow ? 150 : 176,
                  child: Dropdown(
                    label: 'Season',
                    single: true,
                    floating: true,
                    panelWidth: 176,
                    options: [
                      for (final s in seasons)
                        Option('${s.number}', seasonLabel(s.number, only), s.episodes.length),
                    ],
                    chosen: ['${season.number}'],
                    onToggle: (value) => choose(int.parse(value)),
                  ),
                ),
              ?saveSeason,
            ],
          ),
          const SizedBox(height: Space.s6),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Semantics(
              header: true,
              // As a shelf's heading, which More like this below it has.
              child: Text('Episodes', style: headingStyle(MediaQuery.sizeOf(context).width)),
            ),
            const SizedBox(width: Space.s4),
            Text(count(episodes.length), style: textStyle(color: Tone.silver)),
          ],
        ),
        const SizedBox(height: Space.s6),
        if (season.number == 0) ...[
          Text(
            'These have no season number, so add-ons can’t look them up.',
            style: textStyle(color: Tone.silver),
          ),
          const SizedBox(height: Space.s6),
        ],
        Container(height: 1, color: Tone.rule),
        for (final (i, e) in episodes.take(shown).indexed)
          _Row(
            key: ValueKey('${season.number}:${e.number}:$i'),
            episode: e,
            pictured: pictured,
            timed: timed,
            narrow: narrow,
            watched: watchedPart(season.number, e.number),
            finished: finished(season.number, e.number),
            next: widget.upNext == '${season.number}:${e.number}',
            onHold: season.number != 0 && e.number != null && widget.remember != null
                ? () => marks(context, season, e.number!)
                : null,
            onTap: season.number != 0 && e.number != null
                ? () => widget.onPlay(season.number, e.number!)
                : null,
            onSave: season.number != 0 && e.number != null && widget.onSave != null
                ? () => widget.onSave!(season.number, e.number!)
                : null,
            savedAs: widget.savedAs(season.number, e.number),
            onOpenDownloads: widget.onOpenDownloads,
          ),
        if (episodes.length > shown) ...[
          const SizedBox(height: Space.s6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Showing ${count(shown)} of ${count(episodes.length)}',
                style: textStyle(size: TypeSize.fs15, color: Tone.silver),
              ),
              FilterButton(label: 'Show more', onTap: () => setState(() => shown += _page * 2)),
            ],
          ),
        ],
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.episode,
    required this.pictured,
    required this.timed,
    required this.narrow,
    required this.onTap,
    this.onHold,
    this.watched,
    this.finished = false,
    this.next = false,
    this.onSave,
    this.savedAs,
    this.onOpenDownloads,
  });

  // Played to its end: a tick by its name. The next one to watch says so.
  final bool finished, next;

  final String? savedAs;
  final VoidCallback? onOpenDownloads;
  final data.Episode episode;
  final bool pictured, timed, narrow;
  // How much of it was watched, 0 to 1, when there's a place to resume from.
  final double? watched;
  final VoidCallback? onTap;
  // Held (a long press, a right click, OK held on a remote): its watched marks.
  final VoidCallback? onHold;
  final Future<String> Function()? onSave;

  @override
  Widget build(BuildContext context) {
    final e = episode;
    final name = e.name != null && e.name!.isNotEmpty
        ? e.name!
        : e.number != null
        ? 'Episode ${e.number}'
        : 'Untitled episode';
    final meta = [
      if (next) 'Up next',
      if (e.year != null) '${e.year}',
      if (timed) '${e.runtime} min',
    ].join(', ');
    final tick = finished
        ? const Padding(
            padding: EdgeInsets.only(left: Space.s2),
            child: Icon(Icons.check_circle, size: 18, color: Tone.print, semanticLabel: 'Watched'),
          )
        : null;
    final number = SizedBox(
      width: 34,
      child: Text(
        e.number == null ? '' : '${e.number}',
        textAlign: TextAlign.right,
        style: textStyle(color: Tone.silver),
      ),
    );
    final still = pictured
        ? SizedBox(
            width: narrow ? 112 : 148,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Stack(
                children: [
                  e.still == null
                      ? const AspectRatio(
                          aspectRatio: 16 / 9,
                          child: ColoredBox(color: Tone.rule),
                        )
                      : Picture(url: '$_stills${e.still}.jpg', aspect: 16 / 9, decodeWidth: 300),
                  // How far it was watched, as Continue watching shows it.
                  if (watched != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 3,
                      child: ColoredBox(
                        color: const Color.fromRGBO(0, 0, 0, 0.6),
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: watched!.clamp(0.0, 1.0),
                          child: const ColoredBox(color: Tone.print),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        : null;
    return Tap(
      onTap: onTap,
      onHold: onHold,
      ring: 0,
      builder: (_, hover) {
        final style = textStyle(weight: 500).copyWith(
          decoration: hover && onTap != null ? TextDecoration.underline : TextDecoration.none,
          decorationColor: Tone.print,
        );
        final title = Row(
          children: [
            Flexible(child: Text(name, style: style)),
            ?tick,
          ],
        );
        // On a phone the number leads the name on its line: "1. Pilot".
        final numbered = Text.rich(
          TextSpan(
            children: [
              if (e.number != null)
                TextSpan(
                  text: '${e.number}. ',
                  style: textStyle(weight: 500, color: Tone.silver),
                ),
              TextSpan(text: name, style: style),
            ],
          ),
        );
        final when = Text(
          meta,
          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
        );
        return Container(
          padding: const EdgeInsets.symmetric(vertical: Space.s3),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Tone.rule)),
          ),
          child: pictured && narrow
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    still!,
                    const SizedBox(width: Space.s3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(child: numbered),
                              ?tick,
                            ],
                          ),
                          if (meta.isNotEmpty) when,
                        ],
                      ),
                    ),
                    if (onSave != null)
                      SaveButton(
                        onSave: onSave!,
                        compact: true,
                        saves: [?savedAs],
                        onOpen: onOpenDownloads,
                      ),
                  ],
                )
              : Row(
                  children: [
                    if (still != null) ...[still, const SizedBox(width: Space.s4)],
                    number,
                    const SizedBox(width: Space.s4),
                    Expanded(child: title),
                    const SizedBox(width: Space.s4),
                    when,
                    if (onSave != null) ...[
                      const SizedBox(width: Space.s3),
                      SaveButton(
                        onSave: onSave!,
                        compact: true,
                        saves: [?savedAs],
                        onOpen: onOpenDownloads,
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}
