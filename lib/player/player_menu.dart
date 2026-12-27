// The player's settings panel, as src/components/PlayerTools.jsx. mpv handles sound and picture
// itself, so what needed a special path in a browser here is one setting.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' show AudioTrack;

import '../android/background_sound.dart';
import '../app.dart';
import '../main.dart' show tvOverscan;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../title/title_page.dart' show formatClock;
import 'audio.dart';
import 'best_copies.dart' show Listed, Weighing, inBitrateOrder, shortList;
import 'engine.dart' show OutsidePlayer;
import 'lane_worker.dart';
import 'menu_parts.dart';
import 'prefs.dart';
import 'sound_order.dart' show nativeNames, soundCode;
import 'stream_info.dart';
import 'streams.dart';
import 'together.dart';
import 'watch_page.dart';

// The menu is "Options", so it isn't taken for the app's own Settings.
const _titles = {
  'main': 'Options',
  'speed': 'Speed',
  'audio': 'Audio',
  'stream': 'Quality',
  'episodes': 'Episodes',
  'sleep': 'Sleep timer',
  'subtitles': 'Subtitles',
  'versions': 'Version',
  'sublang': 'Subtitle language',
  'timing': 'Subtitle timing',
  'style': 'Subtitle style',
  'picture': 'Picture',
  'fit': 'Shape',
  'sound': 'Sound',
  'speakers': 'Speakers',
  'outside': 'Open in another player',
  'together': 'Watch together',
  'more': 'More',
  'info': 'Stream details',
};
const menuParent = {
  'speed': 'main',
  'audio': 'main',
  'stream': 'main',
  'episodes': 'main',
  'sleep': 'main',
  'subtitles': 'main',
  'picture': 'main',
  'sound': 'main',
  'more': 'main',
  'outside': 'main',
  'together': 'main',
  'versions': 'subtitles',
  'sublang': 'subtitles',
  'timing': 'subtitles',
  'style': 'subtitles',
  'fit': 'picture',
  'speakers': 'sound',
  'info': 'more',
};
// The speeds offered, in the menu and by the < and > keys.
const playerSpeeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0];
const _sleeps = [0, WatchPageState.endOfEpisode, 15, 30, 60, 90];
const _speakers = {
  Surround.automatic: ('Automatic', 'Fits the sound to this device’s speakers'),
  Surround.stereo: ('Stereo', 'Two speakers or headphones'),
  Surround.surround51: ('5.1 surround', 'Six speakers'),
  Surround.surround71: ('7.1 surround', 'Eight speakers'),
  Surround.receiver: ('Send to my receiver', 'Dolby and DTS pass untouched, including Atmos'),
};
// The player's keys, also listed in Settings > About > Controls.
const playerKeys = [
  ('Space or K', 'Play or pause'),
  ('Enter', 'The button on screen, or play or pause'),
  ('F, F11 or Alt + Enter', 'Fullscreen'),
  ('M', 'Mute'),
  ('P', 'Mini player'),
  ('Left, Right', 'Skip back or forward; held, further the longer'),
  ('J and L', 'Skip by the length set in Settings (10 seconds at first)'),
  ('Shift + Left, Right', 'Skip 3 seconds'),
  ('Ctrl + Left, Right', 'Skip 1 minute'),
  ('Page Up, Page Down', 'Previous or next chapter'),
  ('0 to 9', 'Jump to that tenth of the film'),
  (', and .', 'One frame back or forward, while paused'),
  ('Home, End', 'Start or end'),
  ('Up, Down', 'Volume'),
  ('[ and ], < and >', 'Slower or faster'),
  ('=', 'Normal speed'),
  ('C or V', 'Subtitles on or off'),
  ('G and H', 'Subtitles earlier or later'),
  ('{ and }', 'Subtitles smaller or larger'),
  ('- and +', 'Sound earlier or later'),
  ('A', 'Aspect ratio'),
  ('S', 'Skip intro or recap, when offered'),
  ('N, Shift + N', 'Next episode'),
  ('Shift + P', 'Previous episode'),
  ('T or Info', 'Show the time'),
  ('Media keys', 'Play, pause, skip, next episode'),
  ('Right click', 'Options'),
  ('?', 'These controls'),
  ('Esc', 'Close the menu; then pause, and press again to leave the player'),
  ('Backspace', 'Leave the player'),
];

String _percent(double v) => '${(v * 100).round()}%';

String? _detail(List<String> parts) => parts.isEmpty ? null : parts.join(', ');

// "Hindi, 5.1" or "Stereo": the track's name or language, and its speakers. The format (aac, eac3)
// says nothing to most people, so it shows only to tell two otherwise alike tracks apart.
String _audioLabel(dynamic t) {
  final words = [
    t.title ?? (t.language == null ? null : _languageWithScript(t.language as String)),
    speakersName(t.channelscount as int?, t.channels as String?),
  ].nonNulls.join(', ');
  return words.isEmpty ? 'Track ${t.id}' : words;
}

// "Tamil (தமிழ்)": an Indian language also in its own script.
String _languageWithScript(String language) {
  final name = languageName(language);
  final own = nativeNames[soundCode(language)];
  return own == null ? name : '$name ($own)';
}

class PlayerMenu extends StatefulWidget {
  const PlayerMenu({super.key, required this.page});

  final WatchPageState page;

  @override
  State<PlayerMenu> createState() => _PlayerMenuState();
}

// Whether the last thing done was a press of the mouse or the screen rather than a key. Flutter's
// own highlight mode counts a mouse with the keyboard, so it can't tell a menu opened by a click
// from one opened by a key. Watched for the whole app from the first menu on.
class LastInput {
  static bool pointer = false;
  // Mouse buttons and fingers down right now, by pointer, with the device each is on.
  static final _down = <int, int>{};
  // Counted only while pointer events still come: a press whose release never arrived (the
  // app left mid-touch, a window drag Windows took over) stops counting after a while, so it
  // can't keep the player's controls up for good.
  static int get held =>
      DateTime.now().difference(_lastAt) > const Duration(seconds: 20) ? 0 : _down.length;
  static DateTime _lastAt = DateTime.now();
  static bool _watching = false;

  static void watch() {
    if (_watching) return;
    _watching = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      _lastAt = DateTime.now();
      if (e is PointerDownEvent) {
        pointer = true;
        _down[e.pointer] = e.device;
      } else if (e is PointerUpEvent || e is PointerCancelEvent || e is PointerRemovedEvent) {
        _down.remove(e.pointer);
      } else if (e is PointerHoverEvent) {
        // A mouse moving with no button down has let go of any press, also one whose release
        // never came here (a press that began dragging the window, which Windows then takes
        // over): such a press would otherwise keep the player's controls up for good.
        _down.removeWhere((_, device) => device == e.device);
      }
    });
    HardwareKeyboard.instance.addHandler((e) {
      if (e is KeyDownEvent) pointer = false;
      return false;
    });
  }
}

class _PlayerMenuState extends State<PlayerMenu> {
  final search = TextEditingController();
  final roomCode = TextEditingController();
  // What starting or joining a room last said, and whether one is under way.
  String roomNote = '';
  bool roomBusy = false;
  // The menu's own focus: opened from a keyboard, a remote or a controller, the arrows move
  // through its rows straight away, and each page of it starts on its first row. Opened with
  // the mouse, the keyboard stays with the player: Space plays, the arrows seek, F, M and C work.
  final scope = FocusScopeNode(debugLabel: 'player menu');
  String? focusedTab;

  void focusFirstRow() {
    if (focusedTab == page.tab) return;
    focusedTab = page.tab;
    if (FocusManager.instance.highlightMode != FocusHighlightMode.traditional) return;
    if (LastInput.pointer) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      scope.requestFocus();
      scope.nextFocus();
    });
  }

  WatchPageState get page => widget.page;
  PlayerPrefs get prefs => page.prefs;

  void open(String view) {
    // The quality list shows how fast this connection is, measured against these hosts.
    if (view == 'stream') app.netSpeed.keepTesting(page, () => page.order);
    page.refresh(() => page.tab = view);
  }

  void close() => page.refresh(() => page.tab = '');

  // After a single choice, back to the page it was chosen from.
  void back() => open(menuParent[page.tab] ?? 'main');

  // The season the Episodes page shows: the one playing, until another is chosen there.
  String? episodeSeason;
  void change(Map<String, Object?> patch) => prefs.set(patch);
  void changeSound(Map<String, Object?> patch) {
    prefs.set(patch);
    page.engine.applySound();
  }

  void changePicture(Map<String, Object?> patch) {
    prefs.set(patch);
    page.engine.applyPicture();
  }

  @override
  void dispose() {
    scope.dispose();
    search.dispose();
    roomCode.dispose();
    super.dispose();
  }

  // The sound track playing now, whether chosen here or by the player itself.
  AudioTrack? get playingAudio {
    final tracks = page.audioTracks;
    final chosen = page.player.state.track.audio;
    return tracks.where((t) => t.id == page.playingAudio).firstOrNull ??
        tracks.where((t) => t.id == chosen.id).firstOrNull;
  }

  // "Auto (1080p)", or the copy chosen by hand ("4K HDR"). Where the copy's name says nothing,
  // the picture playing says it.
  String streamQuality(Stream stream) {
    final state = page.player.state;
    final info = StreamInfo.of(stream);
    final now = info.playingQuality(state.width, state.height);
    if (page.autoQuality) {
      final mode = page.maximumQuality ? 'Maximum quality' : 'Auto';
      return now == null ? mode : '$mode ($now)';
    }
    return now ?? info.quality;
  }

  Widget get mainList {
    final p = prefs;
    final speed = p.number('speed');
    final videos = page.videoTracks;
    final current = playingAudio;
    final stream = page.stream;
    final chosen = page.chosen;
    return Column(
      children: [
        MenuRow(
          label: 'Speed',
          value: speed == 1 ? 'Normal' : '$speed×',
          onTap: () => open('speed'),
        ),
        MenuRow(
          label: 'Audio',
          value: current == null ? 'Default' : _audioLabel(current),
          onTap: () => open('audio'),
        ),
        MenuRow(
          label: 'Subtitles',
          value: chosen == null ? 'Off' : (chosen.label ?? languageName(chosen.lang)),
          onTap: () => open('subtitles'),
        ),
        // The copies, and a copy's own picture sizes (an HLS stream's), on one page.
        if (page.order.length > 1 || videos.length > 1)
          MenuRow(
            label: 'Quality',
            value: stream == null ? null : streamQuality(stream),
            onTap: () => open('stream'),
          ),
        if (page.seasons.isNotEmpty) MenuRow(label: 'Episodes', onTap: () => open('episodes')),
        const MenuLine(),
        MenuRow(label: 'Picture', onTap: () => open('picture')),
        MenuRow(label: 'Sound', value: soundStyles[p.soundStyle], onTap: () => open('sound')),
        MenuRow(label: 'Sleep timer', value: page.sleepLeft, onTap: () => open('sleep')),
        if (page.movie != null)
          MenuRow(
            label: 'Watch together',
            value: switch (Live.shared.room.value) {
              final r? => 'Room ${roomCodeShown(r.code)}',
              null => null,
            },
            onTap: () => open('together'),
          ),
        MenuRow(label: 'More', onTap: () => open('more')),
      ],
    );
  }

  Widget get audioList {
    final tracks = page.audioTracks;
    if (tracks.isEmpty) return const MenuHelp('This stream has no sound.');
    if (tracks.length < 2) return const MenuHelp('This stream has one sound track.');
    final current = playingAudio;
    return Column(
      children: [
        for (final t in tracks)
          MenuOption(
            label: _audioLabel(t),
            detail: tracks.where((o) => _audioLabel(o) == _audioLabel(t)).length > 1
                ? t.codec?.toUpperCase()
                : null,
            chosen: t.id == current?.id,
            onTap: () {
              page.chooseSound(t);
              back();
            },
          ),
      ],
    );
  }

  // The rest of the Quality list, folded under "Show N more" until asked for.
  bool showMore = false;

  // The copies that would play well, highest bitrate first, "Best for you" on the one with the
  // best whole score (best_copies.dart). The rest (not answering, too slow here, cinema recordings, the same file from
  // another add-on) are folded away; any still being checked show up as they answer, and a
  // torrent nobody shares isn't listed. The one playing always shows. Redrawn as tests come in.
  Widget get streamList => ListenableBuilder(
    listenable: app.tester,
    builder: (_, _) {
      final viewing = page.viewing;
      final list = shortList(
        page.order,
        Weighing.here(page.widget.slug, page.ep, viewing: viewing),
        playing: page.at,
        gone: (s) => page.broken.contains(s.url) || page.answered[s.url] == false,
      );
      final waiting = page.checkingNow.length;
      final auto = page.autoQuality;
      final topPick = list.best.firstOrNull?.index;
      final best = inBitrateOrder(list.best), more = inBitrateOrder(list.more);
      Widget option(Listed c, {bool best = false}) => MenuOption(
        label: c.stream.addon == 'This device' ? 'On this device' : c.info.quality,
        tag: auto && c.index == page.at ? 'Playing' : c.why ?? (best ? 'Best for you' : null),
        detail: _detail([
          ?bitrateOf(c.info, viewing.minutes),
          ?c.info.size,
          // Only languages the stream's name says, each in one word.
          for (final l in c.info.languages) ?languageLabels[l],
        ]),
        chosen: !auto && c.index == page.at,
        onTap: () => page.choose(c.index),
      );
      final speed = app.netSpeed.value;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // How fast this connection is, measured against these hosts, which the copies are
          // weighed against.
          if (speed != null || app.netSpeed.testing)
            Padding(
              key: const Key('connection-speed'),
              padding: const EdgeInsets.only(top: Space.s1),
              child: MenuHelp(
                speed == null
                    ? 'Testing your connection…'
                    : 'Your connection: ${connectionMbps(speed)} Mbps',
              ),
            ),
          if (page.order.length > 1) ...[
            MenuOption(
              label: 'Auto',
              detail: 'Moves to the sharpest copy your speed can play without pausing',
              chosen: auto && !page.maximumQuality,
              onTap: () => page.chooseAuto(),
            ),
            MenuOption(
              label: 'Maximum quality',
              detail: 'Prioritizes the sharpest sustainable copy; may use more data',
              chosen: auto && page.maximumQuality,
              onTap: page.chooseMaximumQuality,
            ),
            const MenuLine(),
            for (final c in best) option(c, best: c.index == topPick),
            if (more.isNotEmpty)
              MenuRow(
                label: showMore ? 'Show fewer' : 'Show ${more.length} more',
                opens: false,
                onTap: () => setState(() => showMore = !showMore),
              ),
            if (showMore)
              for (final c in more) option(c),
            if (waiting > 0) MenuHelp('Checking $waiting more…'),
          ],
        ],
      );
    },
  );

  // The episodes of a season, the one playing's first; another season from the chips above.
  // An episode picked keeps the copy's release, as Next episode does (episodeHref).
  Widget get episodeList {
    final [playing, ...] = page.ep!.split(':');
    final seasons = [
      for (final s in page.seasons)
        if (s.number > 0) '${s.number}',
    ];
    final season = episodeSeason ?? playing;
    final list =
        page.seasons.where((s) => '${s.number}' == season).firstOrNull?.episodes ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (seasons.length > 1)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
            child: Wrap(
              spacing: Space.s2,
              runSpacing: Space.s2,
              children: [
                for (final n in seasons)
                  MenuButton(
                    label: 'Season $n',
                    on: n == season,
                    onTap: () => setState(() => episodeSeason = n),
                  ),
              ],
            ),
          ),
        for (final e in list)
          if (e.number != null && e.number != 0)
            MenuOption(
              label: '${e.number}. ${e.name ?? 'Episode ${e.number}'}',
              chosen: '$season:${e.number}' == page.ep,
              onTap: () => page.goEpisode(page.episodeHref('$season:${e.number}')),
            ),
      ],
    );
  }

  // A short screen (a phone, or one held sideways) can't show the languages and the subtitle
  // settings together, so the languages get a page of their own there.
  bool get shortScreen {
    final size = MediaQuery.sizeOf(context);
    return phoneLayout(size) || size.height < 640;
  }

  Widget get subtitleList {
    final groups = page.groups;
    final chosen = page.chosen;
    final group = groups.where((g) => g.lang == chosen?.lang).firstOrNull;
    final delay = prefs.delayOf(page.delayKey);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // On or off, keeping the language.
        _SwitchRow(label: 'Show subtitles', on: chosen != null, onChange: page.setSubtitles),
        const MenuLine(),
        if (shortScreen)
          MenuRow(
            label: 'Language',
            value:
                group?.name ??
                (groups.isEmpty ? 'None found' : languageName(prefs.get<String>('subLang'))),
            onTap: () => open('sublang'),
          )
        else ...[
          ConstrainedBox(constraints: const BoxConstraints(maxHeight: 260), child: languages(true)),
          const MenuLine(),
        ],
        if ((group?.items.length ?? 0) > 1)
          MenuRow(
            label: 'Version',
            value: '${group!.items.length} available',
            onTap: () => open('versions'),
          ),
        MenuRow(
          label: 'Timing',
          value: delay != 0 ? offsetText(delay) : 'In sync',
          onTap: () => open('timing'),
        ),
        MenuRow(label: 'Style', onTap: () => open('style')),
        // A TV has no files of its own to pick from, nor a way to pick them.
        if (!onTv) MenuRow(label: 'Add your own file', opens: false, onTap: addFile),
      ],
    );
  }

  // The subtitle language page of a short screen: choosing one goes back to the settings.
  Widget get languageList => languages(false);

  // Off and each language, with a search box once there are enough to need one. [inBox] when
  // it scrolls inside a box of its own; on its own page the menu's scrolling does.
  Widget languages(bool inBox) {
    final groups = page.groups;
    final words = search.text.trim().toLowerCase();
    final shown = groups.where((g) => g.name.toLowerCase().contains(words)).toList();
    final chosen = page.chosen;
    void pick(Subtitle s) {
      page.pick(s);
      if (page.tab == 'sublang') open('subtitles');
    }

    final options = [
      for (final g in shown)
        MenuOption(
          label: g.name,
          chosen: chosen?.lang == g.lang,
          onTap: () => pick(chosen != null && chosen.lang == g.lang ? chosen : g.items.first),
        ),
      if (groups.isEmpty)
        const MenuHelp('No subtitles were found for this stream. Add your own file instead.')
      else if (shown.isEmpty && words.isNotEmpty)
        const MenuHelp('No language matches that.'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (groups.length >= 6)
          _Field(
            controller: search,
            hint: 'Search ${groups.length} languages',
            onChanged: (_) => setState(() {}),
          ),
        if (inBox)
          Flexible(
            child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: options),
          )
        else
          ...options,
      ],
    );
  }

  Future<void> addFile() => addPicked(
    openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Subtitles', extensions: ['srt', 'vtt', 'ass', 'ssa']),
      ],
    ),
    still: () => mounted && page.mounted,
    add: page.addOwnSubtitle,
  );

  Widget get versionList {
    final chosen = page.chosen;
    final group = page.groups.where((g) => g.lang == chosen?.lang).firstOrNull;
    return Column(
      children: [
        for (final (i, s) in (group?.items ?? const <Subtitle>[]).indexed)
          MenuOption(
            label: s.release ?? s.label ?? 'Version ${i + 1}',
            tag: i == 0 && group!.matched ? 'Best match' : null,
            chosen: chosen?.id == s.id,
            onTap: () {
              page.pick(s);
              back();
            },
          ),
      ],
    );
  }

  // Subtitles moved by hand: − and + by a step (a tenth of a second, or more for a big gap),
  // saved for this title or episode ('delays'). Subtitles from an add-on or a file of the
  // viewer's own are also synced by ear by themselves (subtitle_sync.dart); this page asks for
  // that now, or undoes it.
  Widget get timingList {
    final delay = prefs.delayOf(page.delayKey);
    return _Pad(
      children: [
        MenuOffset(
          value: delay,
          step: prefs.number('subStep'),
          earlier: 'Subtitles earlier',
          later: 'Subtitles later',
          onMove: page.moveSubtitles,
          onStep: (v) => change({'subStep': v}),
          onReset: () => page.moveSubtitles(-delay),
        ),
        const MenuLine(),
        // Synced by ear (subtitle_sync.dart): to when the film's lines are spoken.
        Row(
          children: [
            Expanded(
              child: MenuButton(
                label: page.syncing ? 'Syncing…' : 'Sync to the voices',
                onTap: () => unawaited(page.syncSubtitles(asked: true)),
              ),
            ),
            if (page.beforeSync != null) ...[
              const SizedBox(width: Space.s2),
              Expanded(
                child: MenuButton(label: 'Undo sync', onTap: () => unawaited(page.undoSync())),
              ),
            ],
          ],
        ),
        Text(
          page.syncNote.isNotEmpty
              ? page.syncNote
              : 'Listens to the film as it plays and moves the subtitles to when its lines are '
                    'spoken.',
          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
        ),
      ],
    );
  }

  Widget get styleList => _Pad(children: styleSliders);

  List<Widget> get styleSliders => [
    MenuSlider(
      label: 'Size',
      value: prefs.number('subSize'),
      min: 60,
      max: 250,
      step: 10,
      onChange: (v) {
        change({'subSize': v.round()});
        // Subtitles mpv draws (picture and styled ones) at the same size.
        unawaited(page.scaleMpvSubtitles());
      },
      show: (v) => '${v.round()}%',
    ),
    MenuSlider(
      label: 'Height on screen',
      value: prefs.number('subLine'),
      min: 10,
      max: 95,
      step: 1,
      onChange: (v) => change({'subLine': v.round()}),
      show: (v) => '${v.round()}%',
    ),
    MenuSegments<String>(
      label: 'Background',
      value: prefs.get<String>('subBack'),
      options: const ['none', 'soft', 'solid'],
      onChange: (b) => change({'subBack': b}),
      show: (b) => const {'none': 'None', 'soft': 'Soft', 'solid': 'Solid'}[b]!,
    ),
    MenuSegments<String>(
      label: 'Colour',
      value: prefs.get<String>('subTint'),
      options: const ['white', 'yellow'],
      onChange: (c) => change({'subTint': c}),
      show: (c) => const {'white': 'White', 'yellow': 'Yellow'}[c]!,
    ),
    // Only without a background, which is edge enough.
    if (prefs.get<String>('subBack') == 'none')
      MenuSegments<String>(
        label: 'Edge',
        value: prefs.get<String>('subEdge'),
        options: const ['shadow', 'outline'],
        onChange: (e) => change({'subEdge': e}),
        show: (e) => const {'shadow': 'Shadow', 'outline': 'Outline'}[e]!,
      ),
  ];

  // The picture's shape (fit and ratio, as one list, as the A key goes through it), its
  // enhancement and brightness.
  Widget get pictureList {
    final frame = page.frameAt;
    return Column(
      children: [
        MenuRow(
          label: 'Shape',
          value: frame < 0 ? 'Custom' : WatchPageState.frames[frame].$1,
          onTap: () => open('fit'),
        ),
        // Banding smoothed, and low-resolution and anime copies sharpened (engine.dart's
        // enhanceFor). Off unless chosen, as it works the graphics chip harder: on a phone it's
        // offered as "High quality", which costs battery. Not on a TV, whose chip is too weak,
        // nor where the phone's chip draws straight onto the screen, which takes no shaders.
        if (!onTv && !page.engine.direct)
          MenuRow(
            label: Platform.isAndroid ? 'High quality picture' : 'Enhance picture',
            value: prefs.get<bool>('enhance') ? 'On' : 'Off',
            opens: false,
            onTap: () {
              final on = !prefs.get<bool>('enhance');
              change({'enhance': on});
              unawaited(page.applyEnhance());
              page.flash(
                !on
                    ? 'The picture as it comes'
                    : Platform.isAndroid
                    ? 'High quality: smoother and sharper, using more battery'
                    : 'Smoother, and sharper on low-resolution and anime copies',
              );
            },
          ),
        const MenuLine(),
        _Pad(
          children: [
            // For a dark film. Nothing to brighten where the phone's chip draws straight onto the
            // screen.
            if (!page.engine.direct)
              MenuSlider(
                label: 'Brightness',
                value: prefs.number('brightness'),
                min: 0.3,
                max: 2.0,
                step: 0.05,
                onChange: (v) => changePicture({'brightness': v}),
                show: _percent,
              ),
            MenuLink(label: 'Reset the picture', onTap: () => changePicture(pictureDefaults)),
          ],
        ),
      ],
    );
  }

  Widget get soundList => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // One style for the sound, in place of an equaliser: as made, speech lifted, loud parts
      // pressed down for the night, or fuller for music.
      const MenuHelp('Sound style'),
      MenuChoice<String>(
        value: prefs.soundStyle,
        options: soundStyles.keys.toList(),
        onChange: (style) => changeSound({'soundStyle': style}),
        show: (style) => soundStyles[style]!,
      ),
      const MenuLine(),
      _Pad(
        children: [
          // A phone fits the sound to itself: it never has 5.1 speakers or a receiver.
          if (!PlayerPrefs.phoneSpeakers)
            _SpeakersRow(value: _speakers[prefs.surround]!.$1, onTap: () => open('speakers')),
          if (BackgroundSound.offered)
            MenuSegments<bool>(
              label: 'Keep playing sound with the screen off',
              value: prefs.get<bool>('keepSound'),
              options: const [false, true],
              onChange: (on) {
                change({'keepSound': on});
                unawaited(BackgroundSound.allow(on));
              },
              show: (on) => on ? 'On' : 'Off',
            ),
          MenuSlider(
            label: 'Sound delay',
            value: prefs.number('audioDelay'),
            min: -1,
            max: 1,
            step: 0.05,
            onChange: (v) => changeSound({'audioDelay': (v * 100).round() / 100}),
            show: (v) => v == 0 ? 'None' : '${v > 0 ? '+' : ''}${v.toStringAsFixed(2)} s',
          ),
        ],
      ),
    ],
  );

  Widget get speakerList => Column(
    children: [
      for (final e in _speakers.entries)
        MenuOption(
          label: e.value.$1,
          detail: e.value.$2,
          chosen: prefs.surround == e.key,
          onTap: () {
            changeSound({'surround': e.key.name});
            back();
          },
        ),
    ],
  );

  // Watch together (together.dart): start a room for this film, or join one with a code; in a
  // room, its code to read out, who's there and how each is doing, and leaving. The top bar's
  // room chip opens this page too.
  Widget get togetherList => ValueListenableBuilder<Room?>(
    valueListenable: Live.shared.room,
    builder: (_, room, _) {
      if (room == null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const MenuHelp(
              'Watch with friends, each on their own copy, kept at the same place: when anyone '
              'plays, pauses, skips or changes the episode, everyone does. Start a room and read '
              'them its code.',
            ),
            MenuRow(label: 'Start a room', opens: false, onTap: roomBusy ? null : startRoom),
            Padding(
              padding: const EdgeInsets.only(left: Space.s4),
              child: Row(
                children: [
                  Text('Join a room', style: textStyle(size: TypeSize.fs15, height: 1.3)),
                  const Spacer(),
                  SizedBox(
                    width: 150,
                    child: _Field(controller: roomCode, hint: 'ABC 234', onSubmit: joinRoom),
                  ),
                ],
              ),
            ),
            if (roomNote.isNotEmpty) MenuHelp(roomNote),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Pad(
            children: [
              Text(
                roomCodeShown(room.code),
                style: textStyle(size: TypeSize.fs42, weight: 700, height: 1.1),
              ),
              Text(
                'Read this code out to friends. In Watcher they choose Join a room (in the menu, '
                'or a film’s Options, Watch together) and type it.',
                style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
              ),
            ],
          ),
          if (room.held.isNotEmpty) MenuHelp('Waiting for ${room.held.join(', ')}…'),
          if (page.roomPace.behind)
            MenuRow(
              label: 'Catch up',
              opens: false,
              onTap: () {
                page.catchUp();
                page.flash('Catching up');
                setState(() {});
              },
            ),
          const MenuLine(),
          for (final m in room.members) _MemberRow(member: m, room: room),
          const MenuLine(),
          MenuRow(
            label: 'Leave the room',
            opens: false,
            onTap: () {
              unawaited(Live.shared.leave());
              page.flash('You left the room');
            },
          ),
        ],
      );
    },
  );

  Future<void> startRoom() async {
    setState(() {
      roomBusy = true;
      roomNote = '';
    });
    final made = await Live.shared.start(
      slug: page.widget.slug,
      ep: page.ep,
      title: page.heading,
      position: page.player.state.position.inMilliseconds / 1000,
      playing: page.playing,
    );
    if (!mounted) return;
    setState(() {
      roomBusy = false;
      roomNote = made.error ?? '';
    });
  }

  Future<void> joinRoom(String typed) async {
    // Codes are capitals: typed in small letters or with spaces, still found.
    final code = roomCodeTyped(typed);
    if (code.isEmpty || roomBusy) return;
    if (!roomCodePattern.hasMatch(code)) {
      return setState(() => roomNote = 'A room’s code is six letters and digits, like ABC 234.');
    }
    setState(() {
      roomBusy = true;
      roomNote = 'Joining…';
    });
    final joined = await Live.shared.join(code);
    if (!mounted) return;
    setState(() {
      roomBusy = false;
      roomNote = joined.error ?? '';
    });
    if (joined.room != null) {
      roomCode.clear();
      page.flash('You joined room ${roomCodeShown(joined.room!.code)}');
    }
  }

  Widget get outsideList {
    final url = page.stream?.url ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final o in page.outside)
          MenuRow(
            label: o.name,
            opens: false,
            onTap: () async {
              if (!OutsidePlayer.takes(url)) {
                page.flash('${o.name} can’t open this copy');
                return;
              }
              page.player.pause();
              if (!await o.open(url)) page.flash('${o.name} couldn’t be started');
            },
          ),
        if (page.outside.isEmpty) const MenuHelp('No other player was found on this device.'),
        MenuRow(
          label: 'Copy the stream’s address',
          opens: false,
          onTap: () {
            Clipboard.setData(ClipboardData(text: url));
            page.flash('Address copied');
          },
        ),
      ],
    );
  }

  // Another player and the mini player on top (on a computer), what's playing in detail, and the
  // keys. Device settings (fullscreen, intros) are in the app's Settings.
  Widget get moreList {
    final touch = touchOf(context);
    final stream = page.stream;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // A phone can't hand a stream to another player by path.
        if (stream != null && onComputer)
          MenuRow(label: 'Open in another player', onTap: () => open('outside')),
        MenuRow(label: 'Stream details', onTap: () => open('info')),
        // Keys mean nothing to a finger. The Controls page, over the film.
        if (!touch)
          MenuRow(
            label: 'Keyboard shortcuts',
            opens: false,
            onTap: () => unawaited(page.showControls()),
          ),
      ],
    );
  }

  Widget get infoList {
    final d = page.details;
    final lane = Lane.shared.playing;
    final state = page.player.state;
    String value(String key, [String none = 'Unknown']) {
      final found = d[key] ?? '';
      return found.isEmpty ? none : found;
    }

    return MenuFacts(
      facts: [
        ('Stream', page.stream?.name ?? 'Watcher'),
        // From Play to the first frame drawn.
        ('Started in', page.startSummary),
        ('Add-on', page.stream?.addon ?? 'None'),
        ('Kind', page.stream?.kind ?? 'file'),
        ('Picture', state.width == null ? 'Sound only' : '${state.width} × ${state.height}'),
        ('Picture format', value('video-format')),
        ('Hardware decoding', value('hwdec-current', 'Off')),
        ('Sound format', value('audio-codec-name')),
        ('Sound channels', value('audio-params/hr-channels')),
        ('Sent to speakers', value('audio-out-params/hr-channels')),
        ('Sound tracks', '${page.audioTracks.length}'),
        ('Length', formatClock(state.duration.inSeconds)),
        ('Loaded to', formatClock(state.buffer.inSeconds)),
        ('Can skip', page.noSeek ? 'No' : 'Yes'),
        ('Frames dropped', value('frame-drop-count', '0')),
        // How the film is arriving, to tell a slow host from a slow app.
        if (page.arriving > 0)
          ('Arriving at', '${(page.arriving * 8 / 1e6).toStringAsFixed(1)} Mbps'),
        if (page.torrentWatch?.last case final h?)
          ('Peers', '${h.peers} sending (${h.seeders} with the whole film), ${h.seen} found'),
        if (page.throughLane && lane != null) ...[
          (
            'Connections',
            '${lane.fetching} of ${lane.connections}, from ${lane.hosts} host${lane.hosts == 1 ? '' : 's'}',
          ),
          ('Fetched ahead', '${(lane.ahead / (1024 * 1024)).round()} MB'),
        ],
      ],
    );
  }

  Widget get body => switch (page.tab) {
    'main' => mainList,
    'speed' => MenuChoice<double>(
      value: prefs.number('speed'),
      options: playerSpeeds,
      onChange: (v) {
        page.setSpeed(v);
        back();
      },
      show: (v) => v == 1 ? 'Normal' : '$v×',
    ),
    'audio' => audioList,
    'stream' => streamList,
    'episodes' => episodeList,
    'sleep' => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (page.sleep != 0) MenuHelp('${page.sleepLeft}. The sound fades out before it pauses.'),
        MenuChoice<int>(
          value: page.sleep,
          options: _sleeps,
          onChange: (v) {
            page.setSleep(v);
            back();
          },
          show: (m) => m == WatchPageState.endOfEpisode
              ? (page.ep != null ? 'End of this episode' : 'End of this film')
              : m > 0
              ? '$m minutes'
              : 'Off',
        ),
      ],
    ),
    'subtitles' => subtitleList,
    'versions' => versionList,
    'sublang' => languageList,
    'timing' => timingList,
    'style' => styleList,
    'picture' => pictureList,
    'fit' => MenuChoice<int>(
      value: page.frameAt,
      options: [for (var i = 0; i < WatchPageState.frames.length; i++) i],
      onChange: (i) {
        final (_, fit, aspect) = WatchPageState.frames[i];
        change({'fit': fit, 'aspect': aspect});
        back();
      },
      show: (i) => WatchPageState.frames[i].$1,
    ),
    'sound' => soundList,
    'speakers' => speakerList,
    'outside' => outsideList,
    'together' => togetherList,
    'more' => moreList,
    'info' => infoList,
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // A window too short for the panel at the right (under about 300 high) has the phone's,
    // rising from the bottom, which takes the height there is.
    final phone = menuFromBottom(size);
    // A phone's menu rises from the bottom at the right edge, only as wide as its rows need: the
    // whole width only on a screen narrower than that. Narrower than the screen, it can stand
    // taller, as a phone held sideways has little height.
    // Clear of a phone's camera cutout and rounded corners (fullscreen leaves the picture under
    // them) and of a TV's cropped edges.
    final clear = MediaQuery.paddingOf(context) + (onTv ? tvOverscan : EdgeInsets.zero);
    // A phone held upright has it across the whole width, with no sliver of the film beside it.
    final phoneWide = size.height > size.width
        ? size.width - clear.horizontal
        : min(size.width - clear.horizontal, phoneMenuWidth);
    final fullWidth = phoneWide >= size.width - clear.horizontal;
    final parent = menuParent[page.tab];
    focusFirstRow();
    final panel = ClipRRect(
      borderRadius: phone
          ? const BorderRadius.vertical(top: Radius.circular(12))
          : BorderRadius.circular(10),
      // A phone's or TV's graphics chip redraws a blur under the panel every frame the film moves:
      // there the panel is solid instead (lowPower).
      child: _Frost(
        child: Container(
          width: phone ? phoneWide : menuWidth,
          constraints: BoxConstraints(
            maxHeight: phone
                ? (size.height - clear.vertical) * (fullWidth ? 0.72 : 0.92)
                : (size.height - 120 - clear.vertical).clamp(0, 560),
          ),
          decoration: BoxDecoration(
            color: lowPower
                ? const Color.fromRGBO(20, 20, 19, 0.97)
                : const Color.fromRGBO(20, 20, 19, 0.92),
            border: Border.all(color: Tone.edgeTop),
            borderRadius: phone
                ? const BorderRadius.vertical(top: Radius.circular(12))
                : BorderRadius.circular(10),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: FocusScope(
              node: scope,
              child: ListenableBuilder(
                listenable: Listenable.merge([prefs, app.netSpeed]),
                builder: (_, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MenuHead(
                      title: _titles[page.tab] ?? '',
                      onBack: parent == null ? null : () => open(parent),
                      onClose: close,
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(vertical: Space.s1),
                        child: body,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Positioned(
      right: (phone ? 0 : menuRight) + clear.right,
      bottom: (phone ? 0 : menuBottom) + clear.bottom,
      child: panel,
    );
  }
}

// A subtitle file of the viewer's own, once [picking] gives it: added only while the menu and its
// player are still open ([still]), as the picker can stay up while the film is closed.
Future<void> addPicked(
  Future<XFile?> picking, {
  required bool Function() still,
  required void Function(String path, String name) add,
}) async {
  final file = await picking;
  if (file != null && still()) add(file.path, file.name);
}

// Whether the menu rises from the bottom, as on a phone: also in a window under 300 high, too
// short for the panel at the right. The player's bottom bar makes way for it then.
bool menuFromBottom(Size size) => phoneLayout(size) || size.height < 300;

// Where the menu sits off a phone: this wide, this far in from the right and up from the bottom.
// Skip intro and Next episode sit just left of it while it's open (watch_page.dart's _SkipCorner).
const menuWidth = 340.0;
const phoneMenuWidth = 360.0;
const menuRight = Space.s5;
const menuBottom = 84.0;

// "105" or "8.5": a connection's speed in megabits a second, as net_speed.dart's label says it.
String connectionMbps(double bytesPerSecond) {
  final mbps = bytesPerSecond * 8 / 1e6;
  return mbps.toStringAsFixed(mbps < 10 ? 1 : 0);
}

// A row that is on or off: the whole row turns it, the switch at its end.
class _SwitchRow extends StatelessWidget {
  const _SwitchRow({required this.label, required this.on, required this.onChange});

  final String label;
  final bool on;
  final ValueChanged<bool> onChange;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: () => onChange(!on),
    label: label,
    toggled: on,
    ring: 0,
    builder: (_, hover) => Container(
      constraints: BoxConstraints(minHeight: menuRowHeight),
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
      color: hover ? menuHover : null,
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: textStyle(size: TypeSize.fs15, height: 1.3)),
          ),
          const SizedBox(width: Space.s3),
          MenuSwitch(on: on, label: label),
        ],
      ),
    ),
  );
}

// One person in the room, with how their copy is doing: a dot and a word (Playing or Paused,
// Loading, Behind and by how much, Away).
class _MemberRow extends StatelessWidget {
  const _MemberRow({required this.member, required this.room});

  final RoomMember member;
  final Room room;

  static const _ready = Color(0xFF7BC67B);
  static const _loading = Color(0xFFFFC266);
  static const _behind = Color(0xFFE5806B);

  @override
  Widget build(BuildContext context) {
    final m = member;
    final (word, tone) = !m.on
        ? ('Away', Tone.controlEdge)
        : room.held.contains(m.name) || m.state == 'loading'
        ? ('Loading', _loading)
        : m.state == 'behind'
        ? (m.behindBy >= 1 ? 'Behind ${m.behindBy.round()} s' : 'Behind', _behind)
        : (room.held.isNotEmpty ? 'Ready' : (room.playing ? 'Playing' : 'Paused'), _ready);
    return Semantics(
      label: '${m.name}, $word',
      excludeSemantics: true,
      child: Container(
        constraints: BoxConstraints(minHeight: menuRowHeight),
        padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              child: Center(
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
                ),
              ),
            ),
            const SizedBox(width: Space.s2),
            Expanded(
              child: Text(
                m.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle(size: TypeSize.fs15, height: 1.3),
              ),
            ),
            Text(
              word,
              style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
            ),
          ],
        ),
      ),
    );
  }
}

class _Pad extends StatelessWidget {
  const _Pad({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s3),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, c) in children.indexed) ...[if (i > 0) const SizedBox(height: Space.s4), c],
      ],
    ),
  );
}

class _SpeakersRow extends StatelessWidget {
  const _SpeakersRow({required this.value, required this.onTap});

  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, _) => Row(
      children: [
        Expanded(
          child: Text('Speakers', style: textStyle(size: TypeSize.fs15, height: 1.3)),
        ),
        Text(
          value,
          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.3),
        ),
        const SizedBox(width: Space.s2),
        const Icon(Icons.chevron_right, size: 16, color: Tone.silver),
      ],
    ),
  );
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.hint, this.onChanged, this.onSubmit});

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged, onSubmit;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
    padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
    decoration: BoxDecoration(
      color: const Color.fromRGBO(255, 255, 255, 0.05),
      border: Border.all(color: Tone.ruleStrong),
      borderRadius: BorderRadius.circular(6),
    ),
    child: ArrowsLeave(
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        onSubmitted: onSubmit,
        cursorColor: Tone.print,
        cursorWidth: 1,
        style: textStyle(size: TypeSize.fs15, height: 1.3),
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: hint,
          hintStyle: textStyle(size: TypeSize.fs15, height: 1.3, color: Tone.silver),
        ),
      ),
    ),
  );
}

// The blur behind the menu's panel, only where the graphics chip has room for it every frame.
class _Frost extends StatelessWidget {
  const _Frost({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => lowPower
      ? child
      : BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: child);
}
