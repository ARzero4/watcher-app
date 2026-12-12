// A title page's actions, a row of round buttons under Play: My list, Download (with its quality
// picker), the trailer, Watched (a film; a series is marked in its episode list), On Home (the
// film at the top of Home) and, on a series where Watcher notifies (an Android phone or tablet),
// Notify (its new episodes). Each has a short label
// under it: always on a TV and under touch, on hover or focus with a mouse (and a tooltip saying
// what it does). Lit while on. A phone keeps the most used in the row and the rest behind "⋯", in
// a sheet. Also the short list of choices the episode list's marks use.
import 'dart:async';

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:material_ui/material_ui.dart';

import '../android/host.dart' show AndroidHost;
import '../android/notify_ask.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import '../data/coming.dart' show followedTitles;
import '../data/series_alerts.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/save_best.dart' show saveChosen, saveEpisodes;
import '../home/home_page.dart' show heroFactsColor;
import '../home/poster_options.dart' show onMyHome, showOnMyHome;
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

// What the title page can do for a title.
enum TitleDo { myList, download, trailer, watched, onHome, notify }

// A phone's row: the most used. The rest are behind "⋯".
const phoneRow = {TitleDo.myList, TitleDo.download, TitleDo.onHome, TitleDo.trailer};

// What decides which actions a title has, and how each stands, apart from the app.
typedef TitleNow = ({
  bool out,
  bool series,
  bool noSource,
  bool trailer,
  bool canSave,
  bool saved,
  bool inList,
  bool watched,
  bool onHome,
  bool followed,
  bool notifies,
});

// Each action this title has now, in the row's order, and whether it's on. Download is lit once
// every episode (or the film) is in Downloads, waiting, downloading or done; the trailer is never
// on.
List<(TitleDo, bool)> titleDos(TitleNow t) => [
  (TitleDo.myList, t.inList),
  if (t.out && !t.noSource && t.canSave) (TitleDo.download, t.saved),
  if (t.trailer) (TitleDo.trailer, false),
  // A series is marked episode by episode, in its list (hold an episode).
  if (!t.series && t.out) (TitleDo.watched, t.watched),
  (TitleDo.onHome, t.onHome),
  // A series' new episodes, told only where Watcher notifies (an Android phone or tablet).
  if (t.series && t.notifies) (TitleDo.notify, t.followed),
];

// One round button of the row.
class TitleAction {
  const TitleAction({
    this.what,
    required this.label,
    required this.tip,
    required this.icon,
    required this.act,
    this.lit = false,
    this.toggled,
    this.busy = false,
  });

  // Null for "⋯".
  final TitleDo? what;
  // Under the button: short.
  final String label;
  // What pressing it does now ("Add to My list"): the tooltip, and the line in a phone's sheet.
  final String tip;
  final IconData icon;
  final bool lit;
  // A switch's state for a screen reader; null for a button.
  final bool? toggled;
  // Doing it now (Download looking for a copy): it turns, and a press does nothing.
  final bool busy;
  // What it does; for Download, a Future while it looks, for the button to turn until it's done.
  final FutureOr<void> Function() act;

  // A switch says its name and whether it's on; a button says what it does.
  String get spoken => toggled == null ? tip : label;
}

// How an action looks and reads, on or off.
({String label, String tip, IconData icon, bool? toggled}) describe(
  TitleDo what, {
  required bool on,
  bool series = false,
}) => switch (what) {
  TitleDo.myList => (
    label: 'My list',
    tip: on ? 'Remove from my list' : 'Add to my list',
    icon: on ? Icons.bookmark : Icons.bookmark_add_outlined,
    toggled: on,
  ),
  TitleDo.download => (
    label: on ? 'In Downloads' : 'Download',
    tip: on ? 'Open in Downloads' : (series ? 'Download series' : 'Download'),
    icon: on ? Icons.download_done : Icons.download_outlined,
    toggled: null,
  ),
  TitleDo.trailer => (
    label: 'Trailer',
    tip: 'Watch trailer',
    icon: Icons.smart_display_outlined,
    toggled: null,
  ),
  TitleDo.watched => (
    label: 'Watched',
    tip: on ? 'Mark as not watched' : 'Mark as watched',
    icon: on ? Icons.check_circle : Icons.check_circle_outline,
    toggled: on,
  ),
  // A button, not a switch: it can't be turned off, only another title put there.
  TitleDo.onHome => (
    label: 'On Home',
    tip: on ? 'On your Home' : 'Show on my Home',
    icon: on ? Icons.star : Icons.star_outline,
    toggled: null,
  ),
  TitleDo.notify => (
    label: 'Notify',
    tip: on ? 'Stop notifying me' : 'Notify me of new episodes',
    icon: on ? Icons.notifications_active : Icons.notifications_none,
    toggled: on,
  ),
};

// The actions for this title now, each doing what it says (and saying so in a note where it
// isn't plain to see).
List<TitleAction> titleActions(
  BuildContext context,
  data.Title m, {
  required bool out,
  required List<String> episodes,
}) {
  final store = app.store;
  final slug = m.slug;
  final router = RouterScope.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  void say(String text) {
    if (text.isNotEmpty) showNoteWith(messenger, text);
  }

  final saves = m.series ? [for (final ep in episodes) '$slug/$ep'] : [slug];
  final now = (
    out: out,
    series: m.series,
    noSource: m.noSource,
    // Not on a TV with nothing to play it (AndroidHost.linksOpen).
    trailer: m.trailer != null && AndroidHost.linksOpen,
    canSave: saves.isNotEmpty,
    saved: saves.isNotEmpty && saves.every((k) => app.downloads.entryFor(k) != null),
    inList: store.list.contains(slug),
    watched: store.watched(slug),
    onHome: onMyHome(store, app.memory, slug),
    followed: notifies && followedTitles(store).contains(slug),
    notifies: notifies,
  );

  // One look for a copy at a time: a second press while the first looks does nothing, rather
  // than starting another (two quality lists on a series).
  Future<void> download() async {
    if (!_looking.add(slug)) return;
    try {
      final said = m.series
          ? saveEpisodes(context, m, episodes, 'the series')
          : saveChosen(context, m, null);
      say(await said);
    } finally {
      _looking.remove(slug);
    }
  }

  FutureOr<void> Function() actOf(TitleDo what, bool on) => switch (what) {
    TitleDo.myList => () => store.toggleList(slug),
    TitleDo.download => on ? () => router?.go('/downloads') : download,
    TitleDo.trailer => () => openLink(
      'https://www.youtube.com/watch?v=${Uri.encodeComponent(m.trailer!)}',
    ),
    TitleDo.watched =>
      on
          ? () => store.setWatched(slug, false)
          : () {
              final before = store.watchedBefore([slug]);
              store.setWatched(slug, true);
              showNoteWith(
                messenger,
                'Marked as watched.',
                action: 'Undo',
                onAction: () => store.putBack(before),
              );
            },
    // The film at the top of Home; already there, it only says so.
    TitleDo.onHome => () => showOnMyHome(store, app.memory, slug, messenger),
    TitleDo.notify =>
      on
          ? () => SeriesAlerts.shared.follow(slug, false)
          : () {
              // Not for me stops them; following again takes it off.
              if (store.rating(slug) < 0) store.setRating(slug, 0);
              SeriesAlerts.shared.follow(slug, true);
              if (context.mounted) unawaited(NotifyAsk.shared.after(context, NotifyWhy.series));
            },
  };

  return [
    for (final (what, on) in titleDos(now))
      if (describe(what, on: on, series: m.series) case final d)
        TitleAction(
          what: what,
          label: d.label,
          tip: d.tip,
          icon: d.icon,
          toggled: d.toggled,
          lit: on,
          busy: what == TitleDo.download && _looking.contains(slug),
          act: actOf(what, on),
        ),
  ];
}

// The titles whose Download is looking for a copy now.
final _looking = <String>{};

// How big the row's buttons are: 44, 48 on a TV.
double get actionSize => onTv ? 48 : 44;
const actionGap = Space.s3;

// The row of round buttons. [more], on a phone: the actions kept off the row, behind "⋯".
class TitleActionRow extends StatelessWidget {
  const TitleActionRow({
    super.key,
    required this.actions,
    this.more = const [],
    this.heading = '',
    this.autofocus = false,
  });

  final List<TitleAction> actions;
  final List<TitleAction> more;
  // The sheet's heading, the title's name.
  final String heading;
  // A TV page with no Play starts on the first.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    // Labels always where nothing hovers: a TV, and touch.
    final always = onTv || touchOf(context);
    return Wrap(
      spacing: actionGap,
      runSpacing: Space.s2,
      children: [
        for (final (i, a) in actions.indexed)
          ActionButton(action: a, always: always, autofocus: autofocus && i == 0),
        if (more.isNotEmpty)
          ActionButton(
            always: always,
            action: TitleAction(
              label: 'More',
              tip: 'More actions',
              icon: Icons.more_horiz,
              act: () => showMoreActions(context, heading, more),
            ),
          ),
      ],
    );
  }
}

class ActionButton extends StatefulWidget {
  const ActionButton({
    super.key,
    required this.action,
    required this.always,
    this.autofocus = false,
  });

  final TitleAction action;
  // The label shown whether or not it's pointed at.
  final bool always;
  final bool autofocus;

  @override
  State<ActionButton> createState() => _ActionButtonState();
}

class _ActionButtonState extends State<ActionButton> {
  bool hover = false, focus = false;
  // What a press started is still being done.
  bool working = false;

  Future<void> press() async {
    if (working || widget.action.busy) return;
    final doing = widget.action.act();
    // Only Download turns: the others are done at once, or open something of their own.
    if (doing is! Future<void> || widget.action.what != TitleDo.download) return;
    setState(() => working = true);
    try {
      await doing;
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final size = actionSize;
    final shown = widget.always || hover || focus;
    final busy = working || a.busy;
    Widget button = Tap(
      label: a.spoken,
      toggled: a.toggled,
      autofocus: widget.autofocus,
      onTap: press,
      onHover: (v) => setState(() => hover = v),
      onFocus: (v) => setState(() => focus = v),
      builder: (_, over) => AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: a.lit ? Tone.print : (over ? Tone.controlHover : const Color(0x66000000)),
          border: Border.all(color: a.lit || over ? Tone.print : Tone.controlEdge),
        ),
        child: busy
            ? Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: a.lit ? Tone.screen : Tone.print,
                  ),
                ),
              )
            : Icon(a.icon, size: onTv ? 24 : 22, color: a.lit ? Tone.screen : Tone.print),
      ),
    );
    if (!widget.always) {
      button = Tooltip(
        message: a.tip,
        excludeFromSemantics: true,
        waitDuration: const Duration(milliseconds: 600),
        child: button,
      );
    }
    final text = Text(
      a.label,
      maxLines: 1,
      softWrap: false,
      textAlign: TextAlign.center,
      style: textStyle(
        size: TypeSize.fs13,
        weight: a.lit ? 600 : 500,
        color: a.lit ? Tone.print : heroFactsColor,
        height: 1.3,
      ),
    );
    // The Tap says it already.
    final label = ExcludeSemantics(
      child: widget.always
          ? text
          // Room kept for it, so the row doesn't move as it shows; it may run wider than the
          // button, over the gap.
          : SizedBox(
              width: size,
              child: OverflowBox(
                maxWidth: 240,
                fit: OverflowBoxFit.deferToChild,
                child: AnimatedOpacity(
                  opacity: shown ? 1 : 0,
                  duration: const Duration(milliseconds: 120),
                  child: text,
                ),
              ),
            ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: Space.s1),
        label,
      ],
    );
  }
}

// A phone's "⋯": the rest of the actions in a sheet, each with what it does.
Future<void> showMoreActions(BuildContext context, String heading, List<TitleAction> actions) =>
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (heading.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s2),
                  child: Text(
                    heading,
                    style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                  ),
                ),
              for (final (i, a) in actions.indexed)
                Tap(
                  autofocus: i == 0,
                  label: a.spoken,
                  toggled: a.toggled,
                  ring: 0,
                  onTap: () {
                    Navigator.of(sheet).pop();
                    a.act();
                  },
                  builder: (_, hover) => Container(
                    constraints: const BoxConstraints(minHeight: 52),
                    color: hover ? Tone.surface3 : null,
                    padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
                    child: Row(
                      children: [
                        Icon(a.icon, size: 22, color: Tone.print),
                        const SizedBox(width: Space.s4),
                        Expanded(
                          child: Text(a.tip, style: textStyle(size: TypeSize.fs15, height: 1.3)),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: Space.s3),
            ],
          ),
        ),
      ),
    );
