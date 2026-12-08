// Settings, laid out as streaming apps do: grouped cards of rows, each with an icon, its name,
// what it's set to and an arrow to open it. Country, add-ons and downloads first, then updates,
// then about Watcher: its version, and the licence page, which opens with the LGPL notice for
// the engine and the credits for the film data and art.
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../app.dart';
import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../data/library.dart' show regionName;
import '../data/ui_memory.dart';
import '../data/series_alerts.dart';
import '../design/picture.dart' show NetPicture;
import '../design/display_size.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../downloads/downloads.dart' show Downloads;
import '../downloads/downloads_page.dart' show showDownloadSettings;
import '../main.dart' show tvOverscan;
import '../player/net_speed.dart' show dataSaverOn, network;
import 'account_card.dart';
import 'router.dart';
import 'update_check.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.router});

  final AppRouter router;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const PageHeading(title: 'Settings'),
          PageColumn(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListenableBuilder(
                  listenable: Listenable.merge([
                    app.store,
                    app.downloads,
                    displaySize,
                    app.playerPrefs,
                    dataSaverOn,
                    SeriesAlerts.shared,
                    app.memory,
                  ]),
                  builder: (context, _) => SettingsCard(
                    rows: [
                      SettingsRow(
                        icon: Icons.public,
                        title: 'Country',
                        value: regionName(app.store.region),
                        onTap: () => showCountryPicker(context),
                      ),
                      SettingsRow(
                        icon: Icons.keyboard_outlined,
                        title: 'Controls',
                        value: onTv
                            ? 'The remote and game controllers'
                            : 'Keys, remotes, headphones and controllers',
                        onTap: () => router.go('/controls'),
                      ),
                      SettingsRow(
                        icon: Icons.format_size,
                        title: 'Display size',
                        value: displaySizeName(displaySize.step),
                        onTap: () => showDisplaySizes(context),
                      ),
                      SettingsRow(
                        icon: Icons.star_outline,
                        title: 'Top of Home',
                        value: heroChoiceNames[heroChoice]!,
                        onTap: () => showHeroChoices(context),
                      ),
                      SettingsRow(
                        icon: Icons.extension_outlined,
                        title: 'Add-ons',
                        value: 'Where streams come from',
                        onTap: () => router.go('/addons'),
                      ),
                      SettingsRow(
                        icon: Icons.download_outlined,
                        title: 'Download settings',
                        value: downloadSummary(app.downloads),
                        onTap: () => showDownloadSettings(context),
                      ),
                      // The bell on a series' page follows or stops one series (series_alerts.dart).
                      SettingsRow(
                        icon: Icons.notifications_none,
                        title: 'New episodes',
                        value: SeriesAlerts.shared.on
                            ? 'Told for series in My list or watched lately'
                            : 'Off: only in Coming soon',
                        onTap: () => SeriesAlerts.shared.setOn(!SeriesAlerts.shared.on),
                      ),
                      ...streamingRows(),
                    ],
                  ),
                ),
                const SizedBox(height: Space.s4),
                const UpdatesCard(),
                const SizedBox(height: Space.s4),
                const AccountCard(),
                const SizedBox(height: Space.s8),
                const AboutCard(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// How films load: on through a pause, and (on a phone) at full speed on mobile data too. Each
// row turns its setting on or off. While Android's Data Saver is on for Watcher, a line says so
// and what Watcher does about it; the two switches below it count again once it's off.
List<Widget> streamingRows() {
  final prefs = app.playerPrefs;
  final ahead = prefs.get<bool>('loadPaused'), mobile = prefs.get<bool>('mobileFull');
  final saver = network.value.dataSaver;
  return [
    if (saver)
      const SettingsRow(
        icon: Icons.data_saver_on,
        title: 'Data Saver is on',
        value:
            'Watcher uses as little data as it can: films load only a little ahead, smaller '
            'copies come first, and nothing downloads or loads by itself',
      ),
    SettingsRow(
      icon: Icons.pause_circle_outline,
      title: 'Load ahead while paused',
      value: !ahead
          ? 'Off'
          : saver
          ? 'On, but not under Data Saver'
          : Platform.isAndroid && !mobile
          ? 'On, on Wi-Fi'
          : 'On',
      onTap: () => prefs.set({'loadPaused': !ahead}),
    ),
    if (Platform.isAndroid)
      SettingsRow(
        icon: Icons.signal_cellular_alt,
        title: 'Use full speed on mobile data',
        value: !mobile
            ? 'Off, full speed only on Wi-Fi'
            : saver
            ? 'On, but not under Data Saver'
            : 'On, using more data',
        onTap: () => prefs.set({'mobileFull': !mobile}),
      ),
  ];
}

// Said as a person would: how many films come down together, how many pieces each is fetched in
// (boost), and how fast.
String downloadSummary(Downloads d) => [
  d.atOnce == 1 ? '1 download at a time' : '${d.atOnce} downloads at a time',
  if (d.boost > 1) 'each in ${d.boost} parts',
  if (d.limit > 0) 'up to ${d.limit ~/ (1024 * 1024)} MB/s' else 'no speed limit',
].join(', ');

// Watcher's own updates: where it's at, and a tap for the next step (look now, fetch, install).
class UpdatesCard extends StatefulWidget {
  const UpdatesCard({super.key});

  @override
  State<UpdatesCard> createState() => _UpdatesCardState();
}

class _UpdatesCardState extends State<UpdatesCard> {
  bool checking = false;

  Future<void> look() async {
    setState(() => checking = true);
    await app.updates.check();
    if (mounted) setState(() => checking = false);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<UpdateState>(
    valueListenable: app.updates.state,
    builder: (context, now, _) {
      final v = now.update?.version;
      final phone = Platform.isAndroid;
      void install() => unawaited(app.updates.install());
      final (String said, VoidCallback? tap) = app.updates.kind == null
          ? ('This copy can’t update itself', null)
          : switch (now.stage) {
              UpdateStage.none when checking => ('Looking for a newer version…', null),
              UpdateStage.none => (
                'Watcher $appVersion is the newest. $pressWord to look again',
                look,
              ),
              UpdateStage.found => (
                'Watcher $v is out${app.updates.sizeToFetch}. $pressWord to update',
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
          const CatalogueRow(),
        ],
      );
    },
  );
}

// The film catalogue on this device: which version, and a tap to fetch a newer one and use it at
// once. Newer ones also arrive on their own and take over at the next start.
class CatalogueRow extends StatefulWidget {
  const CatalogueRow({super.key});

  @override
  State<CatalogueRow> createState() => _CatalogueRowState();
}

class _CatalogueRowState extends State<CatalogueRow> {
  String? version;
  bool busy = false;
  double? progress;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final v = await app.file.version;
    if (mounted) setState(() => version = v);
  }

  Future<void> update() async {
    app.catalogueNote.value = null;
    setState(() {
      busy = true;
      progress = null;
    });
    String? problem;
    if (!app.file.ready) {
      problem = await app.file.update(
        onProgress: (p) {
          if (mounted) setState(() => progress = p);
        },
      );
    }
    var took = false;
    if (problem == null && app.file.ready) {
      // Never under a film that's open (the mini player too): it reads the catalogue for its
      // episodes and skip times. It takes over once the film closes.
      if (app.playersOpen.value > 0) {
        problem = 'The new catalogue will be used once the film closes.';
      } else {
        took = await app.useNewCatalogue();
        if (!took) problem = 'The new catalogue will be used from the next start.';
      }
    }
    // Said on the app rather than this row: taking a new catalogue over rebuilds the page, and
    // the row that shows it is a new one.
    app.catalogueNote.value =
        problem ?? (took ? 'Updated to the newest catalogue.' : 'This is the newest catalogue.');
    await _read();
    if (!mounted) return;
    setState(() {
      busy = false;
      progress = null;
    });
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
    valueListenable: app.catalogueNote,
    builder: (context, said, _) {
      final p = progress;
      final value = p != null
          ? 'Downloading the new catalogue… ${(p * 100).round()}%'
          : busy
          ? 'Looking for a newer catalogue…'
          : said ??
                (app.file.ready
                    ? 'A newer catalogue is ready. $pressWord to use it now'
                    : version == null
                    ? '$pressWord to look for a newer one'
                    : 'Version $version. $pressWord to look for a newer one');
      return SettingsRow(
        icon: Icons.movie_filter_outlined,
        title: 'Catalogue',
        value: value,
        onTap: busy ? null : () => unawaited(update()),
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

// About Watcher: its version, and the licences with the credits on top.
class AboutCard extends StatefulWidget {
  const AboutCard({super.key, this.version});

  // Stands in for the installed version in tests.
  final String? version;

  @override
  State<AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<AboutCard> {
  String version = '';
  bool showTimings = false;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: Space.s3),
          child: Text('About Watcher', style: textStyle(size: TypeSize.fs15, weight: 600)),
        ),
        SettingsCard(
          rows: [
            // A tap shows how pictures have been arriving this run, for checking speed on a phone.
            SettingsRow(
              icon: Icons.info_outline,
              title: version.isEmpty ? 'Version' : 'Version $version',
              value: showTimings ? NetPicture.timings.summary : null,
              onTap: () => setState(() => showTimings = !showTimings),
            ),
            SettingsRow(
              icon: Icons.description_outlined,
              title: 'Licences',
              value: 'Credits, and everything Watcher is built with',
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'Watcher',
                applicationVersion: version,
                applicationLegalese: credits,
              ),
            ),
          ],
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

// One setting: its icon, its name, what it's set to, and an arrow when it opens something.
class SettingsRow extends StatelessWidget {
  const SettingsRow({super.key, required this.icon, required this.title, this.value, this.onTap});

  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget row(bool hover) => Container(
      constraints: const BoxConstraints(minHeight: 60),
      color: hover ? Tone.surface3 : null,
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s3),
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
                    // Room for a whole error message, which says what to do.
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
                  ),
              ],
            ),
          ),
          if (onTap != null) const Icon(Icons.chevron_right, size: 22, color: Tone.silver),
        ],
      ),
    );
    if (onTap == null) return row(false);
    return Tap(onTap: onTap!, label: title, ring: 0, builder: (_, hover) => row(hover));
  }
}

// "Recommended, 85%": the step and how big it draws here.
String displaySizeName(int step) =>
    '${displaySteps[step]}, ${(displaySize.factorFor(step) * 100).round()}%';

// How big Watcher draws everything: the steps around this screen's recommended size, the one in
// use ticked. A choice applies at once.
// What the top of Home shows: the person's favourites (chosen with "Show on my Home" in a
// poster's options), a pick for them each day, or something new.
HeroChoice get heroChoice =>
    HeroChoice.values.asNameMap()[app.memory.get<String>('hero')] ?? HeroChoice.favourites;

Future<void> showHeroChoices(BuildContext context) => showDialog<void>(
  context: context,
  barrierColor: Tone.veil,
  builder: (dialog) => Padding(
    padding: onTv ? tvOverscan : EdgeInsets.zero,
    child: Center(
      child: Container(
        width: 420,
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
                padding: const EdgeInsets.fromLTRB(Space.s5, Space.s4, Space.s5, Space.s1),
                child: Text(
                  'Top of Home',
                  style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s3),
                child: Text(
                  'Choose "Show on my Home" in a title’s options to make it one of your '
                  'favourites. With several, they take turns, a day each.',
                  style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.4),
                ),
              ),
              for (final choice in HeroChoice.values)
                Tap(
                  onTap: () {
                    app.memory.set('hero', choice.name);
                    Navigator.of(dialog).pop();
                  },
                  label: heroChoiceNames[choice],
                  ring: 0,
                  builder: (_, hover) => Container(
                    height: 48,
                    color: hover ? Tone.surface3 : null,
                    padding: const EdgeInsets.symmetric(horizontal: Space.s5),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            heroChoiceNames[choice]!,
                            style: textStyle(size: TypeSize.fs15, height: 1.2),
                          ),
                        ),
                        if (choice == heroChoice)
                          const Icon(Icons.check, size: 20, color: Tone.print),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: Space.s4),
            ],
          ),
        ),
      ),
    ),
  ),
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
        width: 420,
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
          width: 420,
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
        Padding(
          padding: const EdgeInsets.all(Space.s4),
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
