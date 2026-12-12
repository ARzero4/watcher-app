// Titles asked for: a film, or a series' season, Watcher doesn't have yet, asked of the admin.
// Asked where a search finds nothing and on a series' page for a season it lacks. The service
// keeps one request for a title however many ask (server/src/requests.js), and marks it Added
// once the catalogue has it; the app says so once, at the next start.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../access/access_client.dart' show Answer;
import '../access/access_screen.dart' show AccessField;
import '../app.dart';
import '../browse/results_view.dart' show TickBox;
import '../data/catalogue.dart' as data;
import '../data/library.dart' show fold;
import '../design/tap.dart';
import '../design/tokens.dart';
import 'dialog_buttons.dart';
import 'note.dart';
import 'router.dart';

// The service's limits on what's sent.
const _nameMost = 200;
const _noteMost = 500;

class TitleRequest {
  TitleRequest.from(Map<String, dynamic> j)
    : id = j['id'] as String? ?? '',
      imdb = j['imdb'] as String?,
      name = j['name'] as String?,
      year = j['year'] as int?,
      season = j['season'] as int?,
      status = j['status'] as String? ?? 'asked',
      told = j['told'] == true;

  final String id, status;
  final String? imdb, name;
  final int? year, season;
  final bool told;

  bool get added => status == 'added';

  String get label => [
    name ?? imdb ?? 'A title',
    if (year != null) '($year)',
    if (season != null) '· Season $season',
  ].join(' ');
}

// The person's requests, newest first, or null when the service can't be asked.
Future<List<TitleRequest>?> fetchRequests() async {
  final answer = await app.api.send('GET', '/v1/requests');
  if (!answer.ok) return null;
  final items = answer.data['items'];
  if (items is! List) return null;
  return [
    for (final item in items)
      if (item is Map<String, dynamic>) TitleRequest.from(item),
  ];
}

Future<Answer> askForTitle({
  required String kind,
  String? imdb,
  String? name,
  int? year,
  int? season,
  String? note,
}) => app.api.send(
  'POST',
  '/v1/requests',
  body: {
    'kind': kind,
    'imdb': ?imdb,
    'name': ?name,
    'year': ?year,
    'season': ?season,
    if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
  },
);

// The title a request was for, once this device's catalogue has it: by its name and year.
data.Title? titleOfRequest(TitleRequest r) {
  final rows = app.library.rows;
  final name = r.name;
  if (rows == null || name == null || name.isEmpty) return null;
  final wanted = fold(name);
  for (final m in rows) {
    // The whole catalogue's rows carry their name folded already.
    if (m.folder || (m.fold.isNotEmpty ? m.fold : fold(m.title)) != wanted) continue;
    if (r.year == null || m.year == null || m.year == r.year) return m;
  }
  return null;
}

// Says once, a moment after start, which titles the person asked for are in Watcher now. Told
// on one device is told on every other. [router] opens the one title: [context] is the shell's,
// above the router's scope.
Future<void> tellAddedRequests(BuildContext context, {AppRouter? router}) async {
  if (!app.api.signedIn) return;
  final mine = await fetchRequests();
  final added = [...?mine?.where((r) => r.added && !r.told)];
  if (added.isEmpty || !context.mounted) return;
  final text = added.length == 1
      ? '${added.first.label} is in Watcher now. You asked for it.'
      : '${added.length} titles you asked for are in Watcher now.';
  // One title this device's catalogue has opens straight on it.
  if (added.length == 1 && app.library.rows == null) {
    try {
      await app.library.load(app.store.region).timeout(const Duration(seconds: 10));
    } on Object {
      // Not read in time: the note only says it.
    }
    if (!context.mounted) return;
  }
  final open = router ?? RouterScope.of(context);
  final title = added.length == 1 ? titleOfRequest(added.first) : null;
  showNote(
    context,
    text,
    duration: const Duration(seconds: 8),
    action: title == null ? null : 'Open',
    onAction: title == null ? null : () => open?.go(data.hrefOf(title)),
  );
  await app.api.send(
    'POST',
    '/v1/requests/told',
    body: {
      'ids': [for (final r in added) r.id],
    },
  );
}

// "Ask for it": opens a short form for what's asked, with a note, and sends it. [kind] null
// lets the person say whether it's a film or a series. [name] and [year] can be changed there,
// as a search's words are seldom the exact title. [seasons], two or more, are ticked in the form,
// each asked for apart.
class AskForIt extends StatelessWidget {
  const AskForIt({
    super.key,
    required this.label,
    this.kind,
    this.imdb,
    this.name,
    this.year,
    this.season,
    this.seasons = const [],
  });

  final String label;
  final String? kind, imdb, name;
  final int? year, season;
  final List<int> seasons;

  @override
  Widget build(BuildContext context) => AskButton(
    label: label,
    onTap: () => unawaited(
      showAskForIt(
        context,
        kind: kind,
        imdb: imdb,
        name: name,
        year: year,
        season: season,
        seasons: seasons,
      ),
    ),
  );
}

Future<void> showAskForIt(
  BuildContext context, {
  String? kind,
  String? imdb,
  String? name,
  int? year,
  int? season,
  List<int> seasons = const [],
}) async {
  final sent = await _panel<bool>(
    context,
    (_) =>
        AskForm(kind: kind, imdb: imdb, name: name, year: year, season: season, seasons: seasons),
  );
  if (sent != true || !context.mounted) return;
  showNote(context, 'Asked. You’ll hear when it’s in Watcher.');
}

// [send] asks the service (askForTitle); tests give their own.
class AskForm extends StatefulWidget {
  const AskForm({
    super.key,
    this.kind,
    this.imdb,
    this.name,
    this.year,
    this.season,
    this.seasons = const [],
    this.send = askForTitle,
  });

  final String? kind, imdb, name;
  final int? year, season;
  // A series' missing seasons to choose among, all ticked to start with; one request each.
  final List<int> seasons;
  final Future<Answer> Function({
    required String kind,
    String? imdb,
    String? name,
    int? year,
    int? season,
    String? note,
  })
  send;

  @override
  State<AskForm> createState() => _AskFormState();
}

class _AskFormState extends State<AskForm> {
  late final title = TextEditingController(text: widget.name ?? '');
  late final year = TextEditingController(text: widget.year?.toString() ?? '');
  final note = TextEditingController();
  late String kind = widget.kind ?? 'movie';
  late final ticked = {...widget.seasons};
  bool sending = false;
  String problem = '';

  bool get choosing => widget.seasons.length > 1;

  // An IMDb id says which title already; only a name can be changed.
  bool get byName => widget.imdb == null;

  @override
  void initState() {
    super.initState();
    for (final c in [title, year, note]) {
      c.addListener(() => setState(() => problem = ''));
    }
  }

  @override
  void dispose() {
    title.dispose();
    year.dispose();
    note.dispose();
    super.dispose();
  }

  int? get yearGiven => int.tryParse(year.text.trim());
  bool get ready =>
      !sending &&
      (!choosing || ticked.isNotEmpty) &&
      (!byName || title.text.trim().isNotEmpty) &&
      (year.text.trim().isEmpty || yearGiven != null);

  Future<void> submit() async {
    if (!ready) return;
    setState(() => sending = true);
    // Each season ticked is its own request, in order; one that fails stops the rest, and those
    // already asked for are unticked, so asking again doesn't ask twice.
    final asks = choosing ? (ticked.toList()..sort()) : [widget.season];
    late Answer answer;
    for (final season in asks) {
      answer = await widget.send(
        kind: kind,
        imdb: widget.imdb,
        name: byName ? title.text.trim() : widget.name,
        year: byName ? yearGiven : widget.year,
        season: season,
        note: note.text,
      );
      if (!answer.ok) break;
      ticked.remove(season);
    }
    if (!mounted) return;
    if (answer.ok) return Navigator.of(context).pop(true);
    setState(() {
      sending = false;
      problem = answer.http == 404
          ? 'Watcher’s service can’t take requests yet. Try again after its next update.'
          : answer.http == 429
          ? 'That’s a lot of asking for one day. Try again tomorrow.'
          : answer.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final what = choosing
        ? 'the seasons of ${widget.name ?? 'this series'} you tick'
        : widget.season != null
        ? '${widget.name ?? 'This series'}, season ${widget.season}'
        : widget.name ?? 'this title';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          choosing ? 'Ask for missing seasons' : 'Ask for it',
          style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
        ),
        const SizedBox(height: Space.s2),
        Text(
          byName
              ? 'The admin sees what you ask for. You’ll hear when it’s in Watcher.'
              : 'Ask the admin for $what. You’ll hear when it’s in Watcher.',
          style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
        ),
        const SizedBox(height: Space.s5),
        if (widget.kind == null) ...[
          Row(
            children: [
              for (final (value, label) in [('movie', 'Film'), ('series', 'Series')]) ...[
                AskButton(
                  label: label,
                  chosen: kind == value,
                  onTap: () => setState(() => kind = value),
                ),
                const SizedBox(width: Space.s3),
              ],
            ],
          ),
          const SizedBox(height: Space.s4),
        ],
        if (choosing) ...[
          for (final n in widget.seasons)
            _SeasonTick(
              season: n,
              on: ticked.contains(n),
              onTap: () => setState(() {
                if (!ticked.remove(n)) ticked.add(n);
                problem = '';
              }),
            ),
          const SizedBox(height: Space.s4),
        ],
        if (byName) ...[
          AccessField(
            label: 'Title',
            controller: title,
            limit: _nameMost,
            // Not on a TV, where the focus in a box brings up its keyboard at once.
            autofocus: title.text.isEmpty && !onTv,
            onSubmit: submit,
          ),
          const SizedBox(height: Space.s4),
          AccessField(label: 'Year, if you know it', controller: year, limit: 4, onSubmit: submit),
          const SizedBox(height: Space.s4),
        ],
        AccessField(
          label: 'Note for the admin (optional)',
          controller: note,
          limit: _noteMost,
          autofocus: !byName && !onTv,
          onSubmit: submit,
        ),
        if (problem.isNotEmpty) ...[
          const SizedBox(height: Space.s3),
          Semantics(
            liveRegion: true,
            child: Text(problem, style: textStyle(size: TypeSize.fs15, height: 1.3)),
          ),
        ],
        const SizedBox(height: Space.s6),
        DialogButtons(
          children: [
            DialogButton(label: 'Cancel', onTap: () => Navigator.of(context).pop(false)),
            DialogButton(
              label: sending ? 'Asking…' : 'Ask',
              primary: true,
              onTap: ready ? () => unawaited(submit()) : null,
            ),
          ],
        ),
      ],
    );
  }
}

// A season to tick in the form, a box and its name on one line.
class _SeasonTick extends StatelessWidget {
  const _SeasonTick({required this.season, required this.on, required this.onTap});

  final int season;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    checked: on,
    child: Tap(
      onTap: onTap,
      label: 'Season $season',
      ring: 0,
      builder: (_, hover) => Container(
        constraints: const BoxConstraints(minHeight: 48),
        color: hover ? Tone.surface3 : null,
        child: Row(
          children: [
            TickBox(on: on),
            const SizedBox(width: Space.s4),
            Expanded(
              child: Text('Season $season', style: textStyle(size: TypeSize.fs15, height: 1.3)),
            ),
          ],
        ),
      ),
    ),
  );
}

// The seasons a series' page lacks, by the number of seasons its details give, with one way to
// ask for them, the seasons ticked in its form. Nothing when every season is here. A series still running counts the
// season announced next, which isn't asked for: its last, past the newest with an episode out.
class MissingSeasons extends StatelessWidget {
  const MissingSeasons({super.key, required this.movie, required this.seasons});

  final data.Title movie;
  final List<data.Season> seasons;

  static List<int> of(data.Title movie, List<data.Season> seasons, {DateTime? now}) {
    final have = {
      for (final s in seasons)
        if (s.episodes.isNotEmpty) s.number,
    };
    var newest = 0;
    for (final s in seasons) {
      if (s.number > newest && s.episodes.any((e) => data.episodeOut(e, now: now))) {
        newest = s.number;
      }
    }
    final running = const {
      'Returning Series',
      'In Production',
      'Planned',
    }.contains(movie.record?['status']);
    final last = movie.seasons ?? 0;
    return [
      for (var n = 1; n <= last; n++)
        if (!have.contains(n) && !(running && n == last && n > newest)) n,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final missing = of(movie, seasons);
    if (missing.isEmpty || !app.api.signedIn) return const SizedBox.shrink();
    final names = missing.length == 1
        ? 'Season ${missing.first} isn’t'
        : 'Seasons ${missing.take(missing.length - 1).join(', ')} and ${missing.last} aren’t';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$names in Watcher yet.',
          style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
        ),
        const SizedBox(height: Space.s3),
        AskForIt(
          label: missing.length == 1 ? 'Ask for it' : 'Ask for missing seasons',
          kind: 'series',
          imdb: _imdbOf(movie),
          name: movie.title,
          year: movie.year,
          season: missing.length == 1 ? missing.first : null,
          seasons: missing,
        ),
      ],
    );
  }
}

String? _imdbOf(data.Title movie) {
  final id = movie.tconst;
  return id != null && RegExp(r'^tt\d{7,10}$').hasMatch(id) ? id : null;
}

// A search that found nothing: what was searched for, to ask for. A year in the words is taken
// as the year.
class AskForSearch extends StatelessWidget {
  const AskForSearch({super.key, required this.words, this.kind});

  final String words;
  final String? kind;

  @override
  Widget build(BuildContext context) {
    if (!app.api.signedIn) return const SizedBox.shrink();
    final (name, year) = searchAsk(words);
    return Padding(
      padding: const EdgeInsets.only(top: Space.s2, bottom: Space.s8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.s4,
        runSpacing: Space.s3,
        children: [
          Text(
            'Not in Watcher?',
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
          ),
          AskForIt(label: 'Ask for it', kind: kind, name: name, year: year),
        ],
      ),
    );
  }
}

// What a search asks for: its words as the name, and a year among them as the year. Words
// that are only a year ("1917") are the name.
(String, int?) searchAsk(String words) {
  final plain = words.replaceAll(RegExp(r'\s+'), ' ').trim();
  final found = RegExp(r'\b(18[7-9]\d|19\d\d|20\d\d)\b').firstMatch(plain);
  if (found == null) return (plain, null);
  final name = plain.replaceFirst(found.group(0)!, '').replaceAll(RegExp(r'\s+'), ' ').trim();
  return name.isEmpty ? (plain, null) : (name, int.parse(found.group(0)!));
}

class AskButton extends StatelessWidget {
  const AskButton({
    super.key,
    required this.label,
    this.onTap,
    this.primary = false,
    this.chosen = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool primary, chosen;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: Space.s5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: primary || chosen ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(20),
          border: primary || chosen
              ? null
              : Border.all(color: hover ? Tone.print : Tone.controlEdge),
        ),
        child: Text(
          label,
          style: textStyle(
            weight: 600,
            height: 1.2,
            color: primary || chosen ? Tone.onSelected : Tone.print,
          ),
        ),
      ),
    ),
  );
}

// A sheet on a phone, a dialog on a computer, as Settings' panels are.
Future<T?> _panel<T>(BuildContext context, Widget Function(BuildContext) body) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  Widget padded(BuildContext c) => Padding(
    padding: EdgeInsets.fromLTRB(
      Space.s5,
      phone ? 0 : Space.s5,
      Space.s5,
      Space.s5 + MediaQuery.viewInsetsOf(c).bottom,
    ),
    child: body(c),
  );
  if (phone) {
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(child: SingleChildScrollView(child: padded(sheet))),
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: 440,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(child: padded(dialog)),
        ),
      ),
    ),
  );
}
