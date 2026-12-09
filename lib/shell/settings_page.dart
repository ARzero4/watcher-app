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
import '../data/library.dart' show regionName;
import '../data/store.dart';
import '../data/ui_memory.dart';
import '../data/series_alerts.dart';
import '../design/display_size.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/downloads.dart' show Downloads, MobileData, mobileDataLines, mobileDataNames;
import '../downloads/downloads_page.dart'
    show changeDownloadFolder, downloadLimits, showDownloadSettings;
import '../input/controller.dart' show Controllers;
import '../main.dart' show tvOverscan;
import '../player/net_speed.dart' show dataSaverOn, network;
import '../player/player_menu.dart' show LastInput;
import '../player/prefs.dart' show PlayerPrefs, introChoices;
import 'account_card.dart';
import 'controls_page.dart' show controlsHere, controlsSummary;
import 'licences_page.dart';
import 'page_frame.dart';
import 'router.dart';
import 'update_check.dart';
import 'year_page.dart' show yearReviewDue, yearReviewed;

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
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  final Store store;
  final UiMemory memory;
  final PlayerPrefs prefs;
  final Downloads downloads;
  final Updater updates;
  final String? username;
  // The installed version, for About; null asks the platform.
  final String? version;
  final DateTime Function() now;
}

SettingsData Function() settingsData = () => SettingsData(
  store: app.store,
  memory: app.memory,
  prefs: app.playerPrefs,
  downloads: app.downloads,
  updates: app.updates,
  username: app.api.username,
);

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

  // The section at an address such as /settings/watching, or null.
  static SettingsSection? at(String path) => path.startsWith('/settings/')
      ? values.asNameMap()[path.substring('/settings/'.length)]
      : null;
}

// What Settings' pages redraw for.
Listenable _changes(SettingsData d) => Listenable.merge([
  d.store,
  d.downloads,
  d.memory,
  d.prefs,
  d.updates.state,
  displaySize,
  dataSaverOn,
  SeriesAlerts.shared,
  NotifyAsk.shared.on,
  Controllers.shared,
]);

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
            for (final s in SettingsSection.values)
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
    rows: [...watchingRows(context, d), if (panes) ...notificationRows()],
  ),
  SettingsSection.data => SettingsCard(rows: dataRows(context, d)),
  SettingsSection.notifications => SettingsCard(rows: notificationRows()),
  SettingsSection.addons => const AddonsPage(inSettings: true),
  SettingsSection.account => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (panes) ...[AccountLine(username: d.username), const SizedBox(height: Space.s4)],
      AccountCard(router: router, now: d.now()),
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

// Notifications: new episodes (the bell on a series' page follows or stops one series,
// series_alerts.dart), and a way to Android's own switch while it keeps them off.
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
      seed: 3,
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
                    // Kept on the kind just chosen with a key, as the page is drawn afresh.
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
    if (phoneLayout(MediaQuery.sizeOf(context))) return column;
    return SingleColumnPage(seed: 3, width: settingsColumnWidth, child: column);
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
    SettingsSection.account => [
      'Password',
      'requests',
      if (yearReviewDue(d.now())) 'your ${yearReviewed(d.now())} in review',
      'sign out',
    ].join(', '),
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

// Where a computer runs Watcher (not a phone, tablet or TV).
bool get onComputer => !Platform.isAndroid && !Platform.isIOS;

// Watching: the country lists are ranked for, the top of Home, how big Watcher draws, and how
// films play: intros, opening in fullscreen (computers), drawing straight to the screen (Android
// phones), and a controller's vibration once one that can has been used here.
List<Widget> watchingRows(BuildContext context, SettingsData d) {
  final prefs = d.prefs;
  final phone = Platform.isAndroid && !onTv;
  final full = prefs.get<bool>('openFullscreen');
  final direct = prefs.get<bool>('directToScreen');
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
    if (onComputer)
      SettingsRow(
        icon: Icons.fullscreen,
        title: 'Open films in fullscreen',
        on: full,
        onTap: () => prefs.set({'openFullscreen': !full}),
      ),
    if (phone)
      SettingsRow(
        icon: Icons.memory_outlined,
        title: 'Direct to screen',
        value: 'For phones where films stutter or show no picture. Brightness doesn’t apply',
        on: direct,
        onTap: () => prefs.set({'directToScreen': !direct}),
      ),
    // Once a controller that can vibrate has been used or connected here (input/rumble.dart).
    if (Controllers.shared.canVibrate)
      SettingsRow(
        icon: Icons.vibration,
        title: 'Controller vibration',
        value: 'A light tick as you move, a pulse as you choose',
        on: Controllers.shared.vibration,
        onTap: () => Controllers.shared.vibration = !Controllers.shared.vibration,
      ),
  ];
}

// Downloads and data: the download settings, and what may use mobile data (phones). While
// Android's Data Saver is on for Watcher, a line says so and what Watcher does about it.
List<Widget> dataRows(BuildContext context, SettingsData d) {
  final saver = network.value.dataSaver;
  final phone = Platform.isAndroid && !onTv;
  final downloads = d.downloads;
  final limit = downloads.limit ~/ (1024 * 1024);
  return [
    // A computer has the download settings as rows of their own; elsewhere they open together.
    if (onComputer) ...[
      SettingsRow(
        icon: Icons.playlist_play,
        title: 'Next episodes by themselves',
        value: 'A series you’re watching downloads its next episodes, and watched ones go a week after',
        on: downloads.smart,
        onTap: () => downloads.setSettings(smart: !downloads.smart),
      ),
      SettingsRow(
        icon: Icons.speed,
        title: 'Speed limit',
        value: speedLimitName(limit),
        onTap: () => showChoices<int>(
          context,
          title: 'Speed limit',
          lede: 'For a connection shared with others: downloads keep under it.',
          choices: {for (final n in downloadLimits) n: speedLimitName(n)},
          chosen: limit,
          onChoose: (n) => downloads.setSettings(limit: n * 1024 * 1024),
        ),
      ),
      SettingsRow(
        icon: Icons.folder_outlined,
        title: 'Download folder',
        value: downloads.folder.isEmpty ? 'Watcher, in your Downloads folder' : downloads.folder,
        valueLines: 1,
        onTap: () => unawaited(changeDownloadFolder(context, downloads)),
      ),
    ] else
      SettingsRow(
        icon: Icons.download_outlined,
        title: 'Download settings',
        value: downloadSummary(downloads),
        onTap: () => showDownloadSettings(context),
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

// Said as a person would: whether downloads wait for Wi-Fi, and how fast they may go.
String downloadSummary(Downloads d) => _capital(
  [
    if (Platform.isAndroid && !onTv) d.wifiOnly ? 'on Wi-Fi only' : 'on Wi-Fi and mobile data',
    if (d.limit > 0) 'up to ${speedLimitName(d.limit ~/ (1024 * 1024))}' else 'no speed limit',
    if (d.smart) 'next episodes by themselves',
  ].join(', '),
);

String speedLimitName(int mb) => mb == 0 ? 'None' : '$mb MB/s';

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
  Widget body(BuildContext context) => Column(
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
        Tap(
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
                          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
                        ),
                    ],
                  ),
                ),
                if (e.key == chosen) const Icon(Icons.check, size: 20, color: Tone.print),
              ],
            ),
          ),
        ),
      const SizedBox(height: Space.s4),
    ],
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
    builder: (dialog) => Padding(
      padding: onTv ? tvOverscan : EdgeInsets.zero,
      child: Center(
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
                'Watcher $appVersion is the newest. $pressWord to look again',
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
      label: title,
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

// How big Watcher draws everything: the steps around this screen's recommended size, the one in
// use ticked. A choice applies at once.
// What the top of Home shows: the person's favourites (chosen with "Show on my Home" in a
// poster's options), a pick for them each day, or something new.
HeroChoice heroChoiceIn(UiMemory memory) =>
    HeroChoice.values.asNameMap()[memory.get<String>('hero')] ?? HeroChoice.favourites;

// One of the short lists, as the others are: a sheet on a phone, a box elsewhere.
Future<void> showHeroChoices(BuildContext context) => showChoices<HeroChoice>(
  context,
  title: 'Top of Home',
  lede:
      'Choose "Show on my Home" on a poster or a title’s page: it goes in My list, under On '
      'Home. With several, they take turns, a day each.',
  choices: {for (final c in HeroChoice.values) c: heroChoiceNames[c]!},
  chosen: heroChoiceIn(settingsData().memory),
  onChoose: (c) => settingsData().memory.set('hero', c.name),
);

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
          Tap(
            onTap: () {
              displaySize.choose(step);
              Navigator.of(context).pop();
            },
            label: displaySteps[step],
            ring: 0,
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

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final words = query.text.trim().toLowerCase();
    final codes = [
      for (final c in app.catalogue.regions)
        if (words.isEmpty || regionName(c).toLowerCase().contains(words)) c,
    ]..sort((a, b) => regionName(a).compareTo(regionName(b)));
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
                      autofocus: !phoneLayout(MediaQuery.sizeOf(context)),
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
          child: ListView(
            padding: const EdgeInsets.only(bottom: Space.s4),
            children: [
              for (final c in codes)
                Tap(
                  onTap: () {
                    app.store.setRegion(c);
                    app.library.rank(c);
                    Navigator.of(context).pop();
                  },
                  label: regionName(c),
                  ring: 0,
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
            ],
          ),
        ),
      ],
    );
  }
}
