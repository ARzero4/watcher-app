// Settings, laid out as streaming apps do. On a phone, a TV and a narrow window: a short page
// with the account on top and a row for each kind of setting, its icon, its name and what it's
// set to, each opening a page of its own (/settings/watching and the like) with the settings
// themselves in cards of rows: how films play, downloads and data, notifications, add-ons, the
// account, and about Watcher (its updates, its version, its controls, and the licence page, which
// opens with the credits for the film data and art). On a computer's wide window the two sit
// side by side: the kinds down the left, the chosen one's settings on the right, a kind of a
// single setting folded into its neighbour. On and off settings are switches in their rows. The
// catalogue updates by itself, so it has no row.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../android/notify_ask.dart';
import '../app.dart';
import '../browse/addons_page.dart' show AddonsPage;
import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../data/catalogue.dart' as data;
import '../data/filters.dart' show aheadFrom, bestMatches, searchAhead;
import '../data/library.dart' show regionName;
import '../data/store.dart';
import '../data/ui_memory.dart';
import '../data/series_alerts.dart';
import '../design/display_size.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/downloads.dart' show Downloads, MobileData, mobileDataLines, mobileDataNames;
import '../downloads/downloads_page.dart' show changeDownloadFolder, useOwnStorage;
import '../input/controller.dart' show Controllers;
import '../main.dart' show tvOverscan;
import '../player/join_room.dart' show showJoinRoom;
import '../player/net_speed.dart' show dataSaverOn, network;
import '../player/player_menu.dart' show LastInput;
import '../player/prefs.dart' show PlayerPrefs, introChoices, skipChoices;
import '../player/torrents.dart';
import '../player/sound_order.dart' show soundFirstChoices;
import 'account_card.dart';
import 'controls_page.dart' show controlsHere, controlsSummary;
import 'licences_page.dart';
import 'page_frame.dart';
import 'router.dart';
import 'update_check.dart';

// Settings' column on a window too narrow for two panes: narrower than other pages', as a
// phone's settings are, in the middle. A phone's is its whole width, less the margins.
const settingsColumnWidth = 580.0;

// A computer's wide window: the kinds of setting down the left, the chosen kind's settings on the
// right, together the one column width of a single-column page.
const settingsListWidth = 240.0, settingsRowsWidth = 640.0;
// A tablet held sideways gets them too, from a little narrower, the rows' side giving way.
bool settingsPanes(Size size) =>
    !onTv && !phoneLayout(size) && size.width >= (handheld ? 900 : 1100);

// What Settings reads and changes: the app's own, or a test's.
class SettingsData {
  SettingsData({
    required this.store,
    required this.memory,
    required this.prefs,
    required this.downloads,
    required this.updates,
    this.username,
    this.version,
    Future<List<data.Title>> Function()? titles,
    String? Function(String slug)? nameOf,
  }) : titles = titles ?? (() async => const []),
       nameOf = nameOf ?? ((_) => null);

  final Store store;
  final UiMemory memory;
  final PlayerPrefs prefs;
  final Downloads downloads;
  final Updater updates;
  final String? username;
  // The installed version, for About; null asks the platform.
  final String? version;
  // The titles to choose the film at the top of Home from, and a title's name by its slug.
  final Future<List<data.Title>> Function() titles;
  final String? Function(String slug) nameOf;
}

SettingsData Function() settingsData = () => SettingsData(
  store: app.store,
  memory: app.memory,
  prefs: app.playerPrefs,
  downloads: app.downloads,
  updates: app.updates,
  username: app.api.username,
  titles: () async {
    await app.library.load(app.store.region);
    return app.library.rows ?? const [];
  },
  nameOf: _nameOf,
);

// A title's name, read from the catalogue once for each catalogue and list of titles rather than
// at each redraw: Settings redraws with any change to the store.
String? _nameOf(String slug) {
  final from = (app.library.bySlug, app.catalogue);
  if (!identical(_namesFrom?.$1, from.$1) || !identical(_namesFrom?.$2, from.$2)) {
    _names.clear();
    _namesFrom = from;
  }
  // Not found isn't kept: the catalogue may still be opening.
  if (_names[slug] case final kept?) return kept;
  final name = (app.library.bySlug[slug] ?? app.catalogue.title(slug))?.title;
  if (name != null) _names[slug] = name;
  return name;
}

final _names = <String, String>{};
(Map<String, data.Title>, Object)? _namesFrom;

// Settings' own pages, each opened from a row on the main page. Add-ons' row there opens its own
// page (/addons); beside the others on a wide window, it's one of them.
enum SettingsSection {
  watching('Watching', Icons.play_circle_outline),
  data('Downloads & data', Icons.download_outlined),
  notifications('Notifications', Icons.notifications_none),
  addons('Add-ons', Icons.extension_outlined),
  account('Account', Icons.manage_accounts_outlined),
  about('About', Icons.info_outline);

  const SettingsSection(this.title, this.icon);

  final String title;
  final IconData icon;

  String get path => '/settings/$name';

  // The section at an address such as /settings/watching, or null. Notifications, where nothing
  // notifies (a TV, a computer), is Watching, which holds it where it shows.
  static SettingsSection? at(String path) {
    if (!path.startsWith('/settings/')) return null;
    final s = values.asNameMap()[path.substring('/settings/'.length)];
    return s == notifications && !notifies ? watching : s;
  }

  // The sections there are here: Notifications only where something notifies.
  static List<SettingsSection> get shown => [
    for (final s in values)
      if (s != notifications || notifies) s,
  ];
}

// What Settings' pages redraw for: the downloads' own settings, not each tick of one downloading.
Listenable _changes(SettingsData d) => Listenable.merge([
  d.store,
  _downloadSettings(d.downloads),
  d.memory,
  d.prefs,
  d.updates.state,
  displaySize,
  dataSaverOn,
  SeriesAlerts.shared,
  NotifyAsk.shared.on,
  Controllers.shared,
]);

// Where downloads go and what data they may use, told only as that changes.
Listenable _downloadSettings(Downloads d) => _downloadSettingsOf[d] ??= () {
  Object now() => (d.folder, d.mobileData);
  final told = ValueNotifier<Object>(now());
  d.addListener(() => told.value = now());
  return told;
}();

final _downloadSettingsOf = Expando<ValueNotifier<Object>>();

// Settings' main page: who's signed in, then a row for each kind of setting. On a wide window,
// the two panes with Watching chosen.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    if (settingsPanes(MediaQuery.sizeOf(context))) {
      return SettingsPanes(section: SettingsSection.watching, router: router);
    }
    final d = settingsData();
    return SettingsColumn(
      title: 'Settings',
      child: ListenableBuilder(
        listenable: _changes(d),
        builder: (context, _) {
          final rows = <(String, SettingsRow)>[
            for (final s in SettingsSection.shown)
              (
                // Add-ons opens its own page.
                s == SettingsSection.addons ? '/addons' : s.path,
                SettingsRow(
                  icon: s.icon,
                  title: s.title,
                  value: sectionSummary(s, d),
                  valueLines: 1,
                  onTap: () => router.go(s == SettingsSection.addons ? '/addons' : s.path),
                ),
              ),
          ];
          // Back from one of them, the focus is on the row that opened it.
          final back = rows.indexWhere((r) => r.$1 == router.ahead?.path);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AccountLine(username: d.username),
              const SizedBox(height: Space.s4),
              FocusStart(
                at: max(back, 0),
                child: SettingsCard(rows: [for (final r in rows) r.$2]),
              ),
            ],
          );
        },
      ),
    );
  }
}

// One of Settings' own pages: its settings, in cards. On a wide window, the two panes with it
// chosen.
class SettingsSectionPage extends StatelessWidget {
  const SettingsSectionPage({super.key, required this.section, required this.router});

  final SettingsSection section;
  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    if (settingsPanes(MediaQuery.sizeOf(context))) {
      return SettingsPanes(section: section, router: router);
    }
    final d = settingsData();
    return SettingsColumn(
      title: section.title,
      child: FocusStart(
        child: ListenableBuilder(
          listenable: _changes(d),
          builder: (context, _) => sectionBody(context, d, section, router),
        ),
      ),
    );
  }
}

// The kinds shown down the left of a wide window: Notifications, a single switch there, is
// folded into Watching.
const panesSections = [
  SettingsSection.watching,
  SettingsSection.data,
  SettingsSection.addons,
  SettingsSection.account,
  SettingsSection.about,
];

// Where a kind's settings are on a wide window: its own, or the kind it's folded into.
SettingsSection paneOf(SettingsSection s) =>
    s == SettingsSection.notifications ? SettingsSection.watching : s;

// What a kind of setting holds, under its heading or beside the list of kinds. [panes] folds
// Notifications into Watching and puts who's signed in at the top of Account.
Widget sectionBody(
  BuildContext context,
  SettingsData d,
  SettingsSection section,
  AppRouter router, {
  bool panes = false,
}) => switch (section) {
  SettingsSection.watching => SettingsCard(
    rows: [...watchingRows(context, d), if (panes && notifies) ...notificationRows()],
  ),
  SettingsSection.data => SettingsCard(rows: dataRows(context, d)),
  SettingsSection.notifications => SettingsCard(rows: notificationRows()),
  SettingsSection.addons => const AddonsPage(inSettings: true),
  SettingsSection.account => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (panes) ...[AccountLine(username: d.username), const SizedBox(height: Space.s4)],
      const AccountCard(),
    ],
  ),
  SettingsSection.about => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      UpdatesCard(updates: d.updates),
      const SizedBox(height: Space.s4),
      AboutCard(router: router, version: d.version),
    ],
  ),
};

// Notifications, on an Android phone or tablet: new episodes (Notify on a series' page follows or
// stops one series, series_alerts.dart), and a way to Android's own switch while it keeps them
// off.
List<Widget> notificationRows() => [
  SettingsRow(
    icon: Icons.notifications_none,
    title: 'New episodes',
    value: 'Told when series in My list or watched lately have new ones',
    on: SeriesAlerts.shared.on,
    onTap: () => SeriesAlerts.shared.setOn(!SeriesAlerts.shared.on),
  ),
  if (NotifyAsk.shared.offLine) NotificationsOffRow(ask: NotifyAsk.shared),
];

// A computer's wide window: the kinds down the left (240), the chosen one's settings on the
// right (640). Choosing another kind changes the address in place (/settings/account), so Back
// still leaves Settings.
class SettingsPanes extends StatelessWidget {
  const SettingsPanes({super.key, required this.section, required this.router});

  final SettingsSection section;
  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    final d = settingsData();
    final shown = paneOf(section);
    return SingleColumnPage(
      child: Padding(
        padding: const EdgeInsets.only(bottom: Space.s24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const PageHeading(title: 'Settings'),
            PageColumn(
              width: singleColumnWidth,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: settingsListWidth,
                    // Kept on the kind just chosen, as the page is drawn afresh.
                    child: FocusStart(
                      at: panesSections.indexOf(shown),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final s in panesSections)
                            SectionTab(
                              section: s,
                              chosen: s == shown,
                              onTap: () => router.go(s.path, replace: true),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.s8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: settingsRowsWidth),
                        child: ListenableBuilder(
                          listenable: _changes(d),
                          builder: (context, _) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  shown.title,
                                  style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                                ),
                              ),
                              const SizedBox(height: Space.s4),
                              sectionBody(context, d, shown, router, panes: true),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// One kind in the list down the left: lit while it's the one shown.
class SectionTab extends StatelessWidget {
  const SectionTab({super.key, required this.section, required this.chosen, required this.onTap});

  final SettingsSection section;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s1),
    child: Semantics(
      selected: chosen,
      child: Tap(
        onTap: onTap,
        label: section.title,
        builder: (_, hover) => Container(
          height: controlHeight,
          padding: const EdgeInsets.symmetric(horizontal: Space.s3),
          decoration: BoxDecoration(
            color: chosen
                ? Tone.surface3
                : hover
                ? Tone.surface1
                : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(section.icon, size: 20, color: chosen || hover ? Tone.print : Tone.silver),
              const SizedBox(width: Space.s3),
              Expanded(
                child: Text(
                  section.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textStyle(
                    size: TypeSize.fs15,
                    weight: chosen ? 600 : 500,
                    height: 1.2,
                    color: chosen || hover ? Tone.print : Tone.silver,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// A Settings page's heading and its column, the column narrower than other pages' and in the
// middle of a wide window; the text in it starts at its left, as on any page.
class SettingsColumn extends StatelessWidget {
  const SettingsColumn({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final column = Padding(
      padding: const EdgeInsets.only(bottom: Space.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeading(title: title),
          PageColumn(width: settingsColumnWidth, child: child),
        ],
      ),
    );
    // A phone's bar names the page at the left, so its column starts there too (a phone held
    // sideways), rather than in the middle under it.
    if (phoneLayout(MediaQuery.sizeOf(context))) return StarsUnder(child: column);
    return SingleColumnPage(width: settingsColumnWidth, child: column);
  }
}

// Whether a page should put the focus on a row as it shows: on a TV, and after a key, a remote
// or a controller opened it, but not after a click or a tap, where a ring would just be in the
// way.
bool get focusOnShow =>
    onTv ||
    (FocusManager.instance.highlightMode == FocusHighlightMode.traditional && !LastInput.pointer);

// The focus on the [at]th row that can be pressed in [child] (the first by default) as the page
// shows, when [focusOnShow].
class FocusStart extends StatefulWidget {
  const FocusStart({super.key, this.at = 0, required this.child});

  final int at;
  final Widget child;

  @override
  State<FocusStart> createState() => _FocusStartState();
}

class _FocusStartState extends State<FocusStart> {
  final _outer = FocusNode(skipTraversal: true, canRequestFocus: false);

  @override
  void initState() {
    super.initState();
    if (!focusOnShow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final rows = [
        for (final n in _outer.descendants)
          if (n.canRequestFocus && !n.skipTraversal) n,
      ];
      if (rows.isNotEmpty) rows[min(widget.at, rows.length - 1)].requestFocus();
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

// What a section's row says it's set to, in a line.
String sectionSummary(SettingsSection s, SettingsData d) {
  final phone = Platform.isAndroid && !onTv;
  return switch (s) {
    SettingsSection.watching => [
      regionName(d.store.region),
      '${displaySteps[displaySize.step]!.toLowerCase()} size',
      _introSummary[d.prefs.intros] ?? '',
    ].where((p) => p.isNotEmpty).join(', '),
    SettingsSection.data => [
      downloadSummary(d.downloads),
      if (phone) 'mobile data: ${mobileDataNames[d.downloads.mobileData]!.toLowerCase()}',
      if (phone && network.value.dataSaver) 'Data Saver on',
    ].join(', '),
    SettingsSection.notifications =>
      NotifyAsk.shared.offLine
          ? 'Off in Android’s settings'
          : SeriesAlerts.shared.on
          ? 'New episodes on'
          : 'New episodes off',
    SettingsSection.addons => 'Where streams come from',
    SettingsSection.account => 'Password, sign out',
    SettingsSection.about => switch (d.updates.state.value) {
      UpdateState(
        stage: UpdateStage.found || UpdateStage.downloading || UpdateStage.ready,
        update: Update(:final version),
      ) =>
        'Watcher $version is out',
      _ => 'Watcher $appVersion, updates, controls, licences',
    },
  };
}

// Summaries are a sentence's case: the first word capitalised (a country's name, first, always
// is), the rest small but for names.
const _introSummary = {
  'button': 'skip button for intros',
  'auto': 'intros skipped',
  'off': 'intros play through',
};

String _capital(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

// Who's signed in, at the top of Settings.
class AccountLine extends StatelessWidget {
  const AccountLine({super.key, this.username});

  final String? username;

  @override
  Widget build(BuildContext context) => SettingsCard(
    rows: [
      SettingsRow(
        icon: Icons.account_circle_outlined,
        title: username == null ? 'Signed in' : 'Signed in as $username',
      ),
    ],
  );
}

// While Android keeps Watcher's notifications off (on a phone or tablet): a tap opens Android's
// page for them. Gone once they're on, which is looked at again as Watcher comes back.
class NotificationsOffRow extends StatelessWidget {
  const NotificationsOffRow({super.key, required this.ask});

  final NotifyAsk ask;

  @override
  Widget build(BuildContext context) => SettingsRow(
    icon: Icons.notifications_off_outlined,
    title: 'Notifications are off',
    value:
        'Watcher can’t tell you of new episodes or finished downloads. $pressWord to turn them '
        'on in Android’s settings',
    onTap: () => unawaited(ask.openSettings()),
  );
}

// A box's width: 420 at most, and 16 clear of each side of a narrow screen.
double dialogWidth(BuildContext context, [double most = 420]) =>
    min(most, MediaQuery.sizeOf(context).width - 32);

// Watching: the country lists are ranked for, the top of Home, how big Watcher draws, and how
// films play: intros and opening in fullscreen (computers). Drawing straight to a phone's screen
// is chosen by itself (decoders.dart's drawDirect).
List<Widget> watchingRows(BuildContext context, SettingsData d) {
  final prefs = d.prefs;
  final full = prefs.get<bool>('openFullscreen');
  final hero = heroChoiceIn(d.memory);
  return [
    SettingsRow(
      icon: Icons.public,
      title: 'Country',
      value: regionName(d.store.region),
      onTap: () => showCountryPicker(context),
    ),
    SettingsRow(
      icon: Icons.star_outline,
      title: 'Top of Home',
      value: heroChoiceNames[hero]!,
      onTap: () => showHeroChoices(context),
    ),
    if (hero == HeroChoice.film)
      SettingsRow(
        icon: Icons.movie_outlined,
        title: 'Choose the film',
        value: homeFilmName(d),
        onTap: () => showFilmSearch(context),
      ),
    SettingsRow(
      icon: Icons.format_size,
      title: 'Display size',
      value: displaySizeName(displaySize.step),
      onTap: () => showDisplaySizes(context),
    ),
    SettingsRow(
      icon: Icons.fast_forward_outlined,
      title: 'Intros',
      value: introChoices[prefs.intros],
      onTap: () => showChoices<String>(
        context,
        title: 'Intros',
        lede: 'Where an intro’s or a recap’s times are known.',
        choices: introChoices,
        chosen: prefs.intros,
        onChoose: (v) => prefs.set({'intros': v}),
      ),
    ),
    SettingsRow(
      icon: Icons.forward_10,
      title: 'Skip by',
      value: skipChoices[prefs.skipSeconds],
      onTap: () => showChoices<int>(
        context,
        title: 'Skip by',
        lede: 'How far a double tap, the arrow keys and a remote’s Left and Right skip.',
        choices: skipChoices,
        chosen: prefs.skipSeconds,
        onChoose: (v) => prefs.set({'skipBy': v}),
      ),
    ),
    SettingsRow(
      icon: Icons.record_voice_over_outlined,
      title: 'Sound language first',
      value: soundFirstChoices[prefs.get<String>('soundFirst')] ?? soundFirstChoices['hin'],
      onTap: () => showChoices<String>(
        context,
        title: 'Sound language first',
        lede: 'Copies and sound tracks in this language come first, then Hindi, then English.',
        choices: soundFirstChoices,
        chosen: prefs.get<String>('soundFirst'),
        onChoose: (v) => prefs.set({'soundFirst': v}),
      ),
    ),
    if (onComputer)
      SettingsRow(
        icon: Icons.fullscreen,
        title: 'Open films in fullscreen',
        on: full,
        onTap: () => prefs.set({'openFullscreen': !full}),
      ),
    // Watch together: a friend's room, by the code they read out (player/join_room.dart).
    SettingsRow(
      icon: Icons.group_outlined,
      title: 'Join a room',
      value: 'Watch together with a friend’s code',
      onTap: () => showJoinRoom(context, open: (href) => RouterScope.of(context)?.go(href)),
    ),
  ];
}

// Downloads and data: the download settings (the only place they are; the gear on Downloads
// opens here), and what may use mobile data (phones). While Android's Data Saver is on for
// Watcher, a line says so and what Watcher does about it.
List<Widget> dataRows(BuildContext context, SettingsData d) {
  final prefs = d.prefs;
  final saver = network.value.dataSaver;
  final phone = Platform.isAndroid && !onTv;
  final downloads = d.downloads;
  final own = downloads.folder.isEmpty;
  final morePeers = prefs.get<bool>('morePeers');
  return [
    // A computer picks any folder with its own picker. An Android phone chooses between
    // Watcher's own storage and a folder picked with Android's; a TV has no picker, so it only
    // says where they go.
    SettingsRow(
      icon: Icons.folder_outlined,
      title: 'Download folder',
      value: onComputer
          ? (own ? 'Watcher, in your Downloads folder' : downloads.folder)
          : (own ? 'Watcher’s own storage' : downloads.folder),
      valueLines: 1,
      onTap: onComputer
          ? () => unawaited(changeDownloadFolder(context, downloads))
          : phone
          ? () => showChoices<bool>(
              context,
              title: 'Download folder',
              lede: 'Where new downloads are saved. Ones already saved can move with them.',
              choices: {
                false: 'Watcher’s own storage',
                true: own ? 'A folder you choose…' : 'Another folder…',
              },
              lines: {
                false: 'Only Watcher can reach them',
                true: own ? 'Other apps can reach them too' : 'Now ${downloads.folder}',
              },
              chosen: !own,
              onChoose: (pick) => unawaited(
                pick ? changeDownloadFolder(context, downloads) : useOwnStorage(context, downloads),
              ),
            )
          : null,
    ),
    SettingsRow(
      icon: Icons.hub_outlined,
      title: 'More torrent peers',
      value: 'Public torrents only; trackers see your IP and torrent ID',
      on: morePeers,
      onTap: () {
        final enabled = !morePeers;
        prefs.set({'morePeers': enabled});
        Torrents.morePeers = enabled;
      },
    ),
    if (phone) ...[
      SettingsRow(
        icon: Icons.signal_cellular_alt,
        title: 'Mobile data',
        value: saver
            ? '${mobileDataNames[downloads.mobileData]}, but Data Saver is on'
            : mobileDataNames[downloads.mobileData],
        onTap: () => showChoices<MobileData>(
          context,
          title: 'Mobile data',
          lede: 'What Watcher may do when there’s no Wi-Fi.',
          choices: mobileDataNames,
          lines: mobileDataLines,
          chosen: downloads.mobileData,
          onChoose: (m) => downloads.setSettings(mobileData: m),
        ),
      ),
      if (saver)
        const SettingsRow(
          icon: Icons.data_saver_on,
          title: 'Data Saver is on',
          value:
              'Watcher uses as little data as it can: films load only a little ahead, smaller '
              'copies come first, and nothing downloads or loads by itself',
        ),
    ],
  ];
}

// Said as a person would: whether downloads wait for Wi-Fi (a phone), and where they go.
String downloadSummary(Downloads d) => _capital(
  [
    if (Platform.isAndroid && !onTv) d.wifiOnly ? 'on Wi-Fi only' : 'on Wi-Fi and mobile data',
    'where they’re saved',
  ].join(', '),
);

// A short list to choose one from, the chosen one ticked; a sheet on a phone, a box elsewhere.
Future<void> showChoices<T>(
  BuildContext context, {
  required String title,
  required String lede,
  required Map<T, String> choices,
  Map<T, String> lines = const {},
  required T chosen,
  required void Function(T) onChoose,
}) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  // Scrolls when it's taller than the room it has: large text on a phone, a short window.
  Widget body(BuildContext context) => SingleChildScrollView(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s1),
          child: Text(title, style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s3),
          child: Text(
            lede,
            style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
          ),
        ),
        for (final e in choices.entries)
          Semantics(
            selected: e.key == chosen,
            child: Tap(
              onTap: () {
                onChoose(e.key);
                Navigator.of(context).pop();
              },
              label: e.value,
              ring: 0,
              autofocus: e.key == chosen && !phone,
              builder: (_, hover) => Container(
                constraints: const BoxConstraints(minHeight: 48),
                color: hover ? Tone.surface3 : null,
                padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s2),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(e.value, style: textStyle(size: TypeSize.fs15, height: 1.2)),
                          if (lines[e.key] case final line?)
                            Text(
                              line,
                              style: textStyle(
                                size: TypeSize.fs13,
                                color: Tone.silver,
                                height: 1.4,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (e.key == chosen) const Icon(Icons.check, size: 20, color: Tone.print),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: Space.s4),
      ],
    ),
  );
  if (phone) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      // As tall as it needs, up to most of the screen, then it scrolls.
      isScrollControlled: true,
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
      builder: (sheet) => SafeArea(child: body(sheet)),
    );
  }
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Padding(
      padding: onTv ? tvOverscan : EdgeInsets.zero,
      child: Center(
        child: Container(
          width: dialogWidth(dialog),
          // A short window: the box keeps clear of its edges and scrolls.
          constraints: BoxConstraints(maxHeight: max(160.0, MediaQuery.sizeOf(dialog).height - 32)),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Tone.surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Tone.edgeSide),
          ),
          child: Material(type: MaterialType.transparency, child: body(dialog)),
        ),
      ),
    ),
  );
}

// Watcher's own updates: where it's at, and a tap for the next step (look now, fetch, install).
class UpdatesCard extends StatefulWidget {
  const UpdatesCard({super.key, required this.updates});

  final Updater updates;

  @override
  State<UpdatesCard> createState() => _UpdatesCardState();
}

class _UpdatesCardState extends State<UpdatesCard> {
  bool checking = false;

  Future<void> look() async {
    setState(() => checking = true);
    await widget.updates.check();
    if (mounted) setState(() => checking = false);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<UpdateState>(
    valueListenable: widget.updates.state,
    builder: (context, now, _) {
      final v = now.update?.version;
      final phone = Platform.isAndroid;
      final updates = widget.updates;
      void install() => unawaited(updates.install());
      final (String said, VoidCallback? tap) = updates.kind == null
          ? ('This copy can’t update itself', null)
          : switch (now.stage) {
              UpdateStage.none when checking => ('Looking for a newer version…', null),
              UpdateStage.none => (
                now.checkMessage.isEmpty
                    ? 'Watcher $appVersion is the newest. $pressWord to look again'
                    : '${now.checkMessage} $pressWord to try again',
                look,
              ),
              UpdateStage.found => (
                'Watcher $v is out${updates.sizeToFetch}. $pressWord to update',
                install,
              ),
              UpdateStage.downloading => (
                'Downloading Watcher $v… ${(now.progress * 100).round()}%',
                null,
              ),
              UpdateStage.ready => (
                phone
                    ? 'Watcher $v is ready. $pressWord to install'
                    : 'Watcher $v is ready. $pressWord to restart and update',
                install,
              ),
              UpdateStage.installing => ('Updating Watcher…', null),
              UpdateStage.waiting || UpdateStage.failed => (now.message, install),
            };
      return SettingsCard(
        rows: [
          SettingsRow(
            icon: Icons.system_update_outlined,
            title: 'Updates',
            value: said,
            onTap: tap,
          ),
        ],
      );
    },
  );
}

// The notices the engine's licence and the data's providers ask for. They head the Licences
// page, one tap from Settings, rather than filling Settings itself.
const credits =
    'Video plays through FFmpeg and mpv, used under the GNU Lesser General Public License, '
    'version 2.1 or later. Their sources, with the recipes to rebuild them or put in your own '
    'build, come with Watcher’s download as Watcher-engine-sources.zip; ask whoever shared '
    'Watcher with you if it wasn’t included.\n\n'
    'Information courtesy of IMDb (www.imdb.com). Used with permission.\n\n'
    'Art and ratings from TMDB (www.themoviedb.org). This product uses the TMDB API but is not endorsed or '
    'certified by TMDB.\n\n'
    'Anime from the anime offline database (github.com/manami-project/anime-offline-database), '
    'under the ODbL.';

// About Watcher, under its updates: its version, the controls it answers here, and the licences
// with the credits on top.
class AboutCard extends StatefulWidget {
  const AboutCard({super.key, this.version, this.router});

  // Stands in for the installed version in tests.
  final String? version;
  final AppRouter? router;

  @override
  State<AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<AboutCard> {
  String version = '';

  @override
  void initState() {
    super.initState();
    version = widget.version ?? '';
    if (widget.version == null) {
      PackageInfo.fromPlatform().then((info) {
        if (mounted) setState(() => version = info.version);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsCard(
      rows: [
        SettingsRow(
          icon: Icons.info_outline,
          title: version.isEmpty ? 'Version' : 'Version $version',
        ),
        if (widget.router case final router?)
          SettingsRow(
            icon: Icons.keyboard_outlined,
            title: 'Controls',
            value: controlsSummary(controlsHere, pad: Controllers.shared.seen),
            onTap: () => router.go('/controls'),
          ),
        SettingsRow(
          icon: Icons.description_outlined,
          title: 'Licences',
          value: 'Credits, and everything Watcher is built with',
          onTap: () => showLicences(context, version: version),
        ),
      ],
    );
  }
}

// A group of rows on a raised surface, divided by hairlines.
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: Tone.surface1,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: Tone.rule),
    ),
    child: Column(
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0)
            Container(height: 1, margin: const EdgeInsets.only(left: 56), color: Tone.rule),
          row,
        ],
      ],
    ),
  );
}

// One setting: its icon, its name, what it's set to, and an arrow when it opens something, or a
// switch when it's on or off.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.icon,
    required this.title,
    this.value,
    this.valueLines = 3,
    this.on,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? value;
  // Room for a whole error message, which says what to do; a summary on Settings' main page
  // keeps to one.
  final int valueLines;
  // A switch's state: the row turns it over.
  final bool? on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget row(bool hover) => Container(
      // Rows with room to breathe, a little more on a TV, seen from across the room.
      constraints: BoxConstraints(minHeight: onTv ? 64 : 60),
      color: hover ? Tone.surface3 : null,
      padding: EdgeInsets.symmetric(horizontal: Space.s4, vertical: onTv ? Space.s4 : Space.s3),
      child: Row(
        children: [
          SizedBox(width: 24, child: Icon(icon, size: 22, color: Tone.print)),
          const SizedBox(width: Space.s4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.3)),
                if (value != null)
                  Text(
                    value!,
                    maxLines: valueLines,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
                  ),
              ],
            ),
          ),
          if (on case final on?) ...[
            const SizedBox(width: Space.s3),
            SettingSwitch(on: on),
          ] else if (onTap != null)
            const Icon(Icons.chevron_right, size: 22, color: Tone.silver),
        ],
      ),
    );
    if (onTap == null) return row(false);
    return Tap(
      onTap: onTap!,
      // What it's set to read out with its name, as the tap stands for what's drawn in it.
      label: value == null ? title : '$title, $value',
      toggled: on,
      ring: 0,
      builder: (_, hover) => row(hover),
    );
  }
}

// A switch drawn in Watcher's own colours: a light track with a dark knob at the right when on,
// a grey track with a lighter knob at the left when off. Its row does the pressing.
class SettingSwitch extends StatelessWidget {
  const SettingSwitch({super.key, required this.on});

  final bool on;

  static const width = 44.0, height = 24.0, _knob = 18.0;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      width: width,
      height: height,
      padding: const EdgeInsets.all((height - _knob) / 2),
      alignment: on ? Alignment.centerRight : Alignment.centerLeft,
      decoration: BoxDecoration(
        color: on ? Tone.print : Tone.ruleStrong,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: Container(
        width: _knob,
        height: _knob,
        decoration: BoxDecoration(
          color: on ? Tone.onSelected : Tone.silver,
          shape: BoxShape.circle,
        ),
      ),
    ),
  );
}

// "Recommended, 85%": the step and how big it draws here.
String displaySizeName(int step) =>
    '${displaySteps[step]}, ${(displaySize.factorFor(step) * 100).round()}%';

// What the top of Home shows (ui_memory.dart's HeroChoice), one of the short lists, as the others
// are: a sheet on a phone, a box elsewhere.
Future<void> showHeroChoices(BuildContext context) {
  final d = settingsData();
  return showChoices<HeroChoice>(
    context,
    title: 'Top of Home',
    lede:
        'The big picture at the top of Home. “Show on my Home” on a poster or a title’s page '
        'makes that title the one film.',
    choices: {for (final c in HeroChoice.values) c: heroChoiceNames[c]!},
    lines: {
      HeroChoice.film: '${homeFilmName(d)}, until you choose another',
      HeroChoice.pick: 'From For you, leaving out what you’ve watched',
      HeroChoice.random: 'Any title that’s out, new each time you open Home',
    },
    chosen: heroChoiceIn(d.memory),
    onChoose: (c) => d.memory.set('hero', c.name),
  );
}

// The one film's name: the person's, or Interstellar.
String homeFilmName(SettingsData d) {
  final slug = d.store.homeFilm ?? defaultHomeFilm;
  return d.nameOf(slug) ?? (slug == defaultHomeFilm ? 'Interstellar' : slug);
}

// How big Watcher draws everything: the steps around this screen's recommended size, the one in
// use ticked. A choice applies at once.
Future<void> showDisplaySizes(BuildContext context) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  Widget body(BuildContext context) => ListenableBuilder(
    listenable: displaySize,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s1),
          child: Text(
            'Display size',
            style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s3),
          child: Text(
            'How big text, pictures and buttons are drawn. Your device’s own text size still '
            'applies on top.',
            style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
          ),
        ),
        for (final step in displaySteps.keys)
          Semantics(
            selected: step == displaySize.step,
            child: Tap(
              onTap: () {
                displaySize.choose(step);
                Navigator.of(context).pop();
              },
              label: displaySteps[step],
              ring: 0,
              // The size in use takes the remote's focus, as in the other lists of choices.
              autofocus: step == displaySize.step && !phone,
              builder: (_, hover) => Container(
                height: 48,
                color: hover ? Tone.surface3 : null,
                padding: const EdgeInsets.symmetric(horizontal: Space.s5),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        displaySizeName(step),
                        style: textStyle(size: TypeSize.fs15, height: 1.2),
                      ),
                    ),
                    if (step == displaySize.step)
                      const Icon(Icons.check, size: 20, color: Tone.print),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: Space.s4),
      ],
    ),
  );
  if (phone) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      builder: (sheet) => SafeArea(child: body(sheet)),
    );
  }
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: dialogWidth(dialog),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(type: MaterialType.transparency, child: body(dialog)),
      ),
    ),
  );
}

// The country lists are ranked for: a searchable list with the chosen one ticked.
Future<void> showCountryPicker(BuildContext context) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  Widget body(BuildContext context) => const _CountryList();
  if (phone) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      // The search box's keyboard pushes the sheet up rather than covering the list.
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(sheet).height * 0.75,
          child: SafeArea(child: body(sheet)),
        ),
      ),
    );
  }
  // A TV keeps it clear of the edges it may crop, and a short screen makes it shorter.
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Padding(
      padding: onTv ? tvOverscan : EdgeInsets.zero,
      child: Center(
        child: Container(
          width: dialogWidth(dialog),
          height: 560,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Tone.surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Tone.edgeSide),
          ),
          child: Material(type: MaterialType.transparency, child: body(dialog)),
        ),
      ),
    ),
  );
}

class _CountryList extends StatefulWidget {
  const _CountryList();

  @override
  State<_CountryList> createState() => _CountryListState();
}

class _CountryListState extends State<_CountryList> {
  final query = TextEditingController();
  // Opened at the country chosen, a few rows down, so on a TV its row is built and takes the
  // remote's focus (each row is 48 high).
  late final scroll = ScrollController(
    initialScrollOffset:
        max(0, _sorted(app.catalogue.regions).indexOf(app.store.region) - 3) * 48.0,
  );

  static List<String> _sorted(Iterable<String> codes) =>
      [...codes]..sort((a, b) => regionName(a).compareTo(regionName(b)));

  @override
  void dispose() {
    query.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final words = query.text.trim().toLowerCase();
    final codes = _sorted([
      for (final c in app.catalogue.regions)
        if (words.isEmpty || regionName(c).toLowerCase().contains(words)) c,
    ]);
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // In line with the countries under it.
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s3),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: Space.s3),
            decoration: BoxDecoration(
              color: Tone.control,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Tone.controlEdge),
            ),
            child: Row(
              children: [
                const Icon(Icons.search, size: 20, color: Tone.silver),
                const SizedBox(width: Space.s2),
                Expanded(
                  child: ArrowsLeave(
                    child: TextField(
                      controller: query,
                      // Not on a TV, where the focus in it brings up the keyboard at once.
                      autofocus: !phoneLayout(MediaQuery.sizeOf(context)) && !onTv,
                      onChanged: (_) => setState(() {}),
                      style: style,
                      cursorColor: Tone.print,
                      decoration: InputDecoration(
                        isCollapsed: true,
                        border: InputBorder.none,
                        hintText: 'Search countries',
                        hintStyle: style.copyWith(color: Tone.silver),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          // Built as the rows come into view, not all at once.
          child: ListView.builder(
            controller: scroll,
            padding: const EdgeInsets.only(bottom: Space.s4),
            itemExtent: 48,
            itemCount: codes.length,
            itemBuilder: (context, i) {
              final c = codes[i];
              return Semantics(
                selected: c == app.store.region,
                child: Tap(
                  onTap: () {
                    app.store.setRegion(c);
                    app.library.rank(c);
                    Navigator.of(context).pop();
                  },
                  label: regionName(c),
                  ring: 0,
                  // On a TV the search box takes no focus (it'd bring up the keyboard): the
                  // country chosen has it.
                  autofocus: onTv && c == app.store.region,
                  builder: (_, hover) => Container(
                    height: 48,
                    color: hover ? Tone.surface3 : null,
                    padding: const EdgeInsets.symmetric(horizontal: Space.s5),
                    child: Row(
                      children: [
                        Expanded(child: Text(regionName(c), style: style)),
                        if (c == app.store.region)
                          const Icon(Icons.check, size: 20, color: Tone.print),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

// The one film at the top of Home: type to search the titles, and pick one. A sheet on a phone,
// a box elsewhere, as the countries are.
Future<void> showFilmSearch(BuildContext context) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  if (phone) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      // The search box's keyboard pushes the sheet up rather than covering the list.
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(sheet).height * 0.75,
          child: const SafeArea(child: FilmSearch()),
        ),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Padding(
      padding: onTv ? tvOverscan : EdgeInsets.zero,
      child: Center(
        child: Container(
          width: dialogWidth(dialog),
          height: min(560.0, MediaQuery.sizeOf(dialog).height - 32),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Tone.surface2,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Tone.edgeSide),
          ),
          child: const Material(type: MaterialType.transparency, child: FilmSearch()),
        ),
      ),
    ),
  );
}

// The search and what it finds: before anything is typed, the film chosen now and the most
// popular titles. Picking one makes it the film, and One film the choice.
class FilmSearch extends StatefulWidget {
  const FilmSearch({super.key});

  @override
  State<FilmSearch> createState() => _FilmSearchState();
}

class _FilmSearchState extends State<FilmSearch> {
  final query = TextEditingController();
  final d = settingsData();
  // Null until the titles have been read.
  List<data.Title>? titles;
  List<data.Title> popular = const [];
  bool failed = false;
  // The words searched for: in a long catalogue, once the typing rests for a quarter second and
  // the search has been worked out a piece at a time (filters.dart's searchAhead), so a phone or
  // TV doesn't stop at every key.
  String words = '';
  Timer? wait;
  var turn = 0;

  void typed(String value) {
    final all = titles;
    wait?.cancel();
    final mine = ++turn;
    if (all == null || all.length < aheadFrom || value.trim().isEmpty) {
      setState(() => words = value.trim());
      return;
    }
    wait = Timer(const Duration(milliseconds: 250), () async {
      await searchAhead(value, all, 'all');
      if (mounted && mine == turn) setState(() => words = value.trim());
    });
  }

  @override
  void initState() {
    super.initState();
    d.titles().then(
      (all) {
        if (!mounted) return;
        // Not one marked Not for me, which Home never shows there.
        final films = [
          for (final m in all)
            if (!m.folder && d.store.rating(m.slug) >= 0) m,
        ];
        final chosen = d.store.homeFilm ?? defaultHomeFilm;
        final ranked = [...films]..sort((a, b) => a.rank.compareTo(b.rank));
        setState(() {
          titles = films;
          popular = [
            ...films.where((m) => m.slug == chosen),
            ...ranked.where((m) => m.slug != chosen).take(30),
          ];
        });
      },
      onError: (Object _) {
        if (mounted) setState(() => failed = true);
      },
    );
  }

  @override
  void dispose() {
    wait?.cancel();
    query.dispose();
    super.dispose();
  }

  void choose(data.Title m) {
    d.store.setHomeFilm(m.slug);
    d.memory.set('hero', HeroChoice.film.name);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final all = titles;
    final found = all == null
        ? const <data.Title>[]
        : words.isEmpty
        ? popular
        : bestMatches(words, all, 30);
    final chosen = d.store.homeFilm ?? defaultHomeFilm;
    final listed = found.any((m) => m.slug == chosen);
    final style = textStyle(size: TypeSize.fs15, height: 1.2);
    final quiet = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4);
    final say = failed
        ? 'The titles couldn’t be read just now. Try again in a moment.'
        : all == null
        ? 'Finding the titles…'
        : found.isEmpty
        ? 'Nothing found for “$words”.'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // In line with the titles under it.
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s3),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: Space.s3),
            decoration: BoxDecoration(
              color: Tone.control,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Tone.controlEdge),
            ),
            child: Row(
              children: [
                const Icon(Icons.search, size: 20, color: Tone.silver),
                const SizedBox(width: Space.s2),
                Expanded(
                  child: ArrowsLeave(
                    child: TextField(
                      controller: query,
                      // Not on a TV, where the focus in it brings up the keyboard at once.
                      autofocus: !phoneLayout(MediaQuery.sizeOf(context)) && !onTv,
                      onChanged: typed,
                      style: style,
                      cursorColor: Tone.print,
                      decoration: InputDecoration(
                        isCollapsed: true,
                        border: InputBorder.none,
                        hintText: 'Search titles',
                        hintStyle: style.copyWith(color: Tone.silver),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (say != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
            child: Text(say, style: quiet),
          )
        else
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: Space.s4),
              children: [
                for (final (i, m) in found.indexed)
                  Semantics(
                    selected: m.slug == chosen,
                    child: Tap(
                      onTap: () => choose(m),
                      label: [m.title, if (m.year != null) '${m.year}'].join(', '),
                      ring: 0,
                      // On a TV the search box takes no focus (it'd bring up the keyboard): the
                      // film chosen has it, listed first, or the first film found.
                      autofocus: onTv && (listed ? m.slug == chosen : i == 0),
                      builder: (_, hover) => Container(
                        constraints: const BoxConstraints(minHeight: 52),
                        color: hover ? Tone.surface3 : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.s5,
                          vertical: Space.s2,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    m.title,
                                    style: style,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (m.shortCredit.isNotEmpty)
                                    Text(m.shortCredit, style: quiet, maxLines: 1),
                                ],
                              ),
                            ),
                            if (m.slug == chosen)
                              const Icon(Icons.check, size: 20, color: Tone.print),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
