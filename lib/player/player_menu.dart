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
import 'lane_worker.dart';
import 'decoders.dart';
import 'menu_parts.dart';
import 'prefs.dart';
import 'remote_sheet.dart';
import 'room_link.dart' show roomShareText;
import 'stream_info.dart';
import 'streams.dart';
import 'together.dart';
import 'volume_boost.dart' show volumeStep;
import 'watch_page.dart';

const _titles = {
  'main': 'Settings',
  'speed': 'Speed',
  'quality': 'Resolution',
  'audio': 'Audio',
  'stream': 'Quality',
  'episodes': 'Episodes',
  'sleep': 'Sleep timer',
  'marks': 'Skip times',
  'subtitles': 'Subtitles',
  'versions': 'Version',
  'sublang': 'Subtitle language',
  'sublang2': 'Second language',
  'timing': 'Subtitle timing',
  'style': 'Subtitle style',
  'picture': 'Picture',
  'fit': 'Fit',
  'aspect': 'Aspect ratio',
  'rotate': 'Rotate',
  'sound': 'Sound',
  'speakers': 'Speakers',
  'outside': 'Open in another player',
  'together': 'Watch together',
  'chapters': 'Chapters',
  'more': 'More',
  'skip': 'Skip by',
  'info': 'Stream details',
  'keys': 'Keyboard shortcuts',
};
const menuParent = {
  'speed': 'main',
  'quality': 'main',
  'audio': 'main',
  'stream': 'main',
  'episodes': 'main',
  'sleep': 'main',
  'marks': 'main',
  'subtitles': 'main',
  'picture': 'main',
  'sound': 'main',
  'more': 'main',
  'outside': 'main',
  'together': 'main',
  'chapters': 'main',
  'versions': 'subtitles',
  'sublang': 'subtitles',
  'sublang2': 'subtitles',
  'timing': 'subtitles',
  'style': 'subtitles',
  'fit': 'picture',
  'aspect': 'picture',
  'rotate': 'picture',
  'speakers': 'sound',
  'skip': 'more',
  'info': 'more',
  'keys': 'more',
};
const _fits = {
  'auto': 'Best for this screen',
  'contain': 'Whole picture',
  'cover': 'Crop to fill',
  'fill': 'Stretch',
};
// The speeds offered, in the menu and by the < and > keys.
const playerSpeeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0];
const _skips = [5, 10, 30, 60];
const _sleeps = [0, WatchPageState.endOfEpisode, 15, 30, 60, 90];
const aspects = <Object>['', '16:9', '4:3', '21:9', '1:1'];
// The zoom's range everywhere (the Z key, the menu, a pinch): half size to three times.
const zoomLeast = 0.5, zoomMost = 3.0;
const zooms = <Object>[1.0, 1.25, 1.5, 2.0, 3.0];
const _speakers = {
  Surround.automatic: ('Automatic', 'Fits the sound to this device’s speakers'),
  Surround.stereo: ('Stereo', 'Two speakers or headphones'),
  Surround.surround51: ('5.1 surround', 'Six speakers'),
  Surround.surround71: ('7.1 surround', 'Eight speakers'),
  Surround.receiver: ('Send to my receiver', 'Dolby and DTS pass untouched, including Atmos'),
};
// The player's keys, also listed in Settings > Controls.
const playerKeys = [
  ('Space or K', 'Play or pause'),
  ('Enter', 'The button on screen, or play or pause'),
  ('F, F11 or Alt + Enter', 'Fullscreen'),
  ('M', 'Mute'),
  ('P', 'Mini player'),
  ('Left, Right', 'Skip back or forward; held, further the longer'),
  ('J and L', 'Skip 10 seconds'),
  ('Shift + Left, Right', 'Skip 3 seconds'),
  ('Ctrl + Left, Right', 'Skip 1 minute'),
  ('Page Up, Page Down', 'Previous or next chapter'),
  ('0 to 9', 'Jump to that tenth of the film'),
  ('Home, End', 'Start or end'),
  ('Up, Down', 'Volume'),
  ('[ and ], < and >', 'Slower or faster'),
  ('=', 'Normal speed'),
  (', and . or W and E', 'Previous or next frame'),
  ('C or V', 'Subtitles on or off'),
  ('G and H', 'Subtitles earlier or later'),
  ('{ and }', 'Subtitles smaller or larger'),
  ('- and +', 'Sound earlier or later'),
  ('A', 'Aspect ratio'),
  ('Z', 'Zoom'),
  ('B', 'Loop between two points'),
  ('S', 'Skip intro or recap, when offered'),
  ('N, Shift + N', 'Next episode'),
  ('Shift + P', 'Previous episode'),
  ('T or Info', 'Show the time'),
  ('Media keys', 'Play, pause, skip, next episode'),
  ('Right click', 'This menu'),
  ('?', 'This list'),
  ('Esc', 'Close the menu, leave fullscreen or the small window'),
  ('Backspace', 'Leave the player'),
];

String _percent(double v) => '${(v * 100).round()}%';

String? _detail(List<String> parts) => parts.isEmpty ? null : parts.join(', ');

// "Hindi, 5.1" or "Stereo": the track's name or language, and its speakers. The format (aac, eac3)
// says nothing to most people, so it shows only to tell two otherwise alike tracks apart.
String _audioLabel(dynamic t) {
  final words = [
    t.title ?? (t.language == null ? null : languageName(t.language as String)),
    speakersName(t.channelscount as int?, t.channels as String?),
  ].nonNulls.join(', ');
  return words.isEmpty ? 'Track ${t.id}' : words;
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
  static int get held => _down.length;
  static bool _watching = false;

  static void watch() {
    if (_watching) return;
    _watching = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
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
  final jump = TextEditingController();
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
    jump.dispose();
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
    if (page.autoQuality) return now == null ? 'Auto' : 'Auto ($now)';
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
        if (videos.length > 1)
          MenuRow(
            label: 'Resolution',
            value: page.player.state.track.video.h == null
                ? 'Auto'
                : '${page.player.state.track.video.h}p',
            onTap: () => open('quality'),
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
        if (page.order.length > 1)
          MenuRow(
            label: 'Quality',
            value: stream == null ? null : streamQuality(stream),
            onTap: () => open('stream'),
          ),
        if (page.seasons.isNotEmpty) MenuRow(label: 'Episodes', onTap: () => open('episodes')),
        if (page.chapterList.isNotEmpty)
          MenuRow(
            label: 'Chapters',
            value: '${page.chapterList.length}',
            onTap: () => open('chapters'),
          ),
        if (page.printable != null) MenuRow(label: 'Skip times', onTap: () => open('marks')),
        const MenuLine(),
        MenuRow(label: 'Picture', onTap: () => open('picture')),
        MenuRow(label: 'Sound', value: presetName(p.eq), onTap: () => open('sound')),
        MenuRow(label: 'Sleep timer', value: page.sleepLeft, onTap: () => open('sleep')),
        // Another of the person's devices that's on (a TV, the computer) plays it from here, and
        // this one becomes its remote (remote_sheet.dart).
        if (page.movie != null && Live.shared.devices.value.isNotEmpty)
          MenuRow(
            label: 'Play on another device',
            opens: false,
            onTap: () {
              close();
              unawaited(
                showPlayOn(
                  page.context,
                  slug: page.widget.slug,
                  ep: page.ep,
                  title: page.heading,
                  position: page.player.state.position.inMilliseconds / 1000,
                  sent: () {
                    unawaited(page.player.pause());
                    // Its place is the other device's now.
                    page.handedOff = true;
                  },
                ),
              );
            },
          ),
        // The remote for the device this one handed the film to, while it's on.
        if (Live.shared.devices.value.where((d) => d.id == Live.shared.remoteFor).firstOrNull
            case final d?)
          MenuRow(
            label: 'Remote for ${d.name}',
            opens: false,
            onTap: () {
              close();
              unawaited(showRemote(page.context, d));
            },
          ),
        if (page.movie != null)
          MenuRow(
            label: 'Watch together',
            value: Live.shared.room.value == null ? null : 'In a room',
            onTap: () => open('together'),
          ),
        // A phone can't hand a stream to another player by path.
        if (stream != null && !Platform.isAndroid && !Platform.isIOS)
          MenuRow(label: 'Open in another player', onTap: () => open('outside')),
        // The whole window made small, with only the film, staying on top of other apps.
        if (!Platform.isAndroid && !Platform.isIOS)
          MenuRow(
            label: 'Small window on top of other apps',
            opens: false,
            onTap: () {
              close();
              unawaited(page.toggleSmallWindow());
            },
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

  Widget get qualityList {
    final current = page.player.state.track.video;
    return Column(
      children: [
        for (final t in page.videoTracks)
          MenuOption(
            label: t.h == null ? 'Track ${t.id}' : '${t.h}p',
            chosen: t.id == current.id,
            onTap: () {
              page.player.setVideoTrack(t);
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
        waiting: (s) => !page.answered.containsKey(s.url),
      );
      final waiting = page.order.where((s) => !page.answered.containsKey(s.url)).length;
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
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MenuOption(
            label: 'Auto',
            detail: 'Moves to the sharpest copy your speed can play without pausing',
            chosen: auto,
            onTap: page.chooseAuto,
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

  // The copy's chapters, each going to its start.
  Widget get chapterList {
    final at = page.player.state.position.inMilliseconds / 1000;
    final list = page.chapterList;
    final current = list.lastIndexWhere((c) => c.start <= at + 0.5);
    return Column(
      children: [
        for (final (i, c) in list.indexed)
          MenuOption(
            label: c.title.isEmpty ? 'Chapter ${i + 1}' : c.title,
            detail: formatClock(c.start.round()),
            chosen: i == current,
            onTap: () {
              page.seekTo(Duration(milliseconds: (c.start * 1000).round()));
              close();
            },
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
          label: 'Second language',
          value: prefs.get<String>('subLang2').isEmpty
              ? 'Off'
              : languageName(prefs.get<String>('subLang2')),
          onTap: () => open('sublang2'),
        ),
        MenuRow(
          label: 'Timing',
          value: delay != 0 ? '${delay > 0 ? '+' : ''}${delay.toStringAsFixed(1)} s' : 'In sync',
          onTap: () => open('timing'),
        ),
        MenuRow(label: 'Style', onTap: () => open('style')),
        MenuRow(label: 'Add your own file', opens: false, onTap: addFile),
      ],
    );
  }

  // Marking this episode's intro and credits by hand, for series with no skip times: the
  // marks go to every device (skip_store.dart's report).
  Widget get marksList => _Pad(
    children: [
      Text(
        page.markNote.isNotEmpty
            ? page.markNote
            : 'Press as the intro starts, then as it ends. Watcher also finds intros by itself '
                  'once two episodes of a season have played.',
        style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
      ),
      Row(
        children: [
          Expanded(
            child: MenuButton(
              label: 'Intro starts now',
              on: page.introStartMark != null,
              onTap: page.markIntroStart,
            ),
          ),
          const SizedBox(width: Space.s2),
          Expanded(
            child: MenuButton(label: 'Intro ends now', onTap: page.markIntroEnd),
          ),
        ],
      ),
      MenuButton(label: 'Credits start now', onTap: page.markCreditsStart),
    ],
  );

  // The subtitle language page of a short screen: choosing one goes back to the settings.
  Widget get languageList => languages(false);

  // A second language under the first: Off, or any language on offer other than the first.
  Widget get secondLanguageList {
    final now = prefs.get<String>('subLang2');
    void choose(String lang) {
      change({'subLang2': lang});
      unawaited(page.showSecondSubtitles());
      open('subtitles');
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MenuOption(label: 'Off', chosen: now.isEmpty, onTap: () => choose('')),
        for (final g in page.groups)
          if (g.lang != page.chosen?.lang && g.lang != 'file' && g.lang != 'own')
            MenuOption(label: g.name, chosen: g.lang == now, onTap: () => choose(g.lang)),
      ],
    );
  }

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

  Future<void> addFile() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Subtitles', extensions: ['srt', 'vtt', 'ass', 'ssa']),
      ],
    );
    if (file != null) page.addOwnSubtitle(file.path, file.name);
  }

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

  Widget get timingList {
    final delay = prefs.delayOf(page.delayKey);
    final auto = prefs.get<bool>('syncSubtitles');
    return _Pad(
      children: [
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
              : 'Listens to the film and moves the subtitles to when its lines are spoken.',
          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
        ),
        MenuButton(
          label: auto ? 'Sync by itself: on' : 'Sync by itself: off',
          on: auto,
          onTap: () {
            change({'syncSubtitles': !auto});
            unawaited(page.engine.applySound().then((_) => page.startListening()));
          },
        ),
        Row(
          children: [
            Expanded(
              child: MenuButton(label: '−0.5', onTap: () => page.moveSubtitles(-0.5)),
            ),
            const SizedBox(width: Space.s1),
            Expanded(
              child: MenuButton(label: '−0.1', onTap: () => page.moveSubtitles(-0.1)),
            ),
            SizedBox(
              width: 64,
              child: Text(
                '${delay > 0 ? '+' : ''}${delay.toStringAsFixed(1)} s',
                textAlign: TextAlign.center,
                style: textStyle(size: TypeSize.fs15, weight: 600, height: 1.3),
              ),
            ),
            Expanded(
              child: MenuButton(label: '+0.1', onTap: () => page.moveSubtitles(0.1)),
            ),
            const SizedBox(width: Space.s1),
            Expanded(
              child: MenuButton(label: '+0.5', onTap: () => page.moveSubtitles(0.5)),
            ),
          ],
        ),
        Text(
          'Or press one as you hear a line and the other as its subtitle appears.',
          style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
        ),
        Row(
          children: [
            Expanded(
              child: MenuButton(
                label: 'I heard the line',
                on: page.heard != null,
                onTap: () => page.hearSee(line: true),
              ),
            ),
            const SizedBox(width: Space.s2),
            Expanded(
              child: MenuButton(
                label: 'I saw the subtitle',
                on: page.saw != null,
                onTap: () => page.hearSee(line: false),
              ),
            ),
          ],
        ),
        MenuLink(
          label: 'Reset timing',
          onTap: delay == 0 ? null : () => page.moveSubtitles(-delay),
        ),
      ],
    );
  }

  Widget get styleList => _Pad(
    children: [
      MenuSlider(
        label: 'Size',
        value: prefs.number('subSize'),
        min: 60,
        max: 250,
        step: 10,
        onChange: (v) => change({'subSize': v.round()}),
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
        label: 'Colour',
        value: prefs.get<String>('subColor'),
        options: const ['ffffff', 'ffe066', '7fffd4'],
        onChange: (c) => change({'subColor': c}),
        show: (c) => const {'ffffff': 'White', 'ffe066': 'Yellow', '7fffd4': 'Aqua'}[c]!,
      ),
      MenuSegments<String>(
        label: 'Background',
        value: prefs.get<String>('subBack'),
        options: const ['none', 'soft', 'solid'],
        onChange: (b) => change({'subBack': b}),
        show: (b) => const {'none': 'None', 'soft': 'Soft', 'solid': 'Solid'}[b]!,
      ),
    ],
  );

  Widget get pictureList => Column(
    children: [
      MenuRow(label: 'Fit', value: _fits[prefs.get<String>('fit')], onTap: () => open('fit')),
      MenuRow(
        label: 'Aspect ratio',
        value: prefs.get<String>('aspect').isEmpty ? 'Original' : prefs.get<String>('aspect'),
        onTap: () => open('aspect'),
      ),
      MenuRow(label: 'Rotate', value: '${prefs.get<num>('rotate')}°', onTap: () => open('rotate')),
      MenuRow(
        label: 'Flip sideways',
        value: prefs.get<bool>('flipX') ? 'On' : 'Off',
        opens: false,
        onTap: () => change({'flipX': !prefs.get<bool>('flipX')}),
      ),
      MenuRow(
        label: 'Flip upside down',
        value: prefs.get<bool>('flipY') ? 'On' : 'Off',
        opens: false,
        onTap: () => change({'flipY': !prefs.get<bool>('flipY')}),
      ),
      // Banding smoothed, and low-resolution and anime copies sharpened (engine.dart's
      // enhanceFor). Off unless chosen, as it works the graphics chip harder: on a phone it's
      // offered as "High quality", which costs battery. Not on a TV, whose chip is too weak, nor
      // where the phone's chip draws straight onto the screen, which takes no shaders.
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
          MenuSlider(
            label: 'Zoom',
            value: prefs.number('zoom').clamp(zoomLeast, zoomMost),
            min: zoomLeast,
            max: zoomMost,
            step: 0.05,
            onChange: (v) => change({'zoom': v}),
            show: _percent,
          ),
          for (final (label, key, low, high) in const [
            ('Brightness', 'brightness', 0.3, 2.0),
            ('Contrast', 'contrast', 0.3, 2.0),
            ('Colour', 'saturate', 0.0, 2.0),
            ('Gamma', 'gamma', 0.4, 2.0),
          ])
            MenuSlider(
              label: label,
              value: prefs.number(key),
              min: low,
              max: high,
              step: 0.05,
              onChange: (v) => changePicture({key: v}),
              show: _percent,
            ),
          MenuLink(label: 'Reset the picture', onTap: () => changePicture(pictureDefaults)),
        ],
      ),
    ],
  );

  Widget get soundList {
    final eq = prefs.eq;
    return _Pad(
      children: [
        _SpeakersRow(value: _speakers[prefs.surround]!.$1, onTap: () => open('speakers')),
        // The player's own volume, up to 200%, a step at a time, as the keys step it
        // (volume_boost.dart): only at its ends the device's.
        Row(
          children: [
            Expanded(
              child: Text(
                'Volume ${(page.engine.volume * 100).round()}%',
                style: textStyle(size: TypeSize.fs15, height: 1.3),
              ),
            ),
            MenuButton(label: '−', onTap: () => page.nudgeVolume(-volumeStep)),
            const SizedBox(width: Space.s2),
            MenuButton(label: '+', onTap: () => page.nudgeVolume(volumeStep)),
          ],
        ),
        MenuSegments<bool>(
          label: 'Clearer voices',
          value: prefs.get<bool>('voiceBoost'),
          options: const [false, true],
          onChange: (on) => changeSound({'voiceBoost': on}),
          show: (on) => on ? 'On' : 'Off',
        ),
        MenuSegments<bool>(
          label: 'Night mode',
          value: prefs.get<bool>('nightMode'),
          options: const [false, true],
          onChange: (on) => changeSound({'nightMode': on}),
          show: (on) => on ? 'On' : 'Off',
        ),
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
        MenuSegments<String>(
          label: 'Equaliser',
          value: presetName(eq),
          options: eqPresets.keys.toList(),
          onChange: (name) => changeSound({'eq': eqPresets[name]}),
          show: (name) => name,
        ),
        for (final (i, (_, name)) in bands.indexed)
          MenuSlider(
            label: name,
            value: eq[i],
            min: -12,
            max: 12,
            step: 1,
            onChange: (gain) => changeSound({
              'eq': [for (final (n, old) in eq.indexed) n == i ? gain : old],
            }),
            show: (db) => '${db > 0 ? '+' : ''}${db.round()} dB',
          ),
      ],
    );
  }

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
  // room, its code to pass on, who's there, reactions, and leaving.
  Widget get togetherList => ValueListenableBuilder<Room?>(
    valueListenable: Live.shared.room,
    builder: (_, room, _) {
      if (room == null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const MenuHelp(
              'Watch with friends, each on their own copy, kept at the same place: when anyone '
              'plays, pauses or skips, everyone does. Start a room and send them its code.',
            ),
            MenuRow(label: 'Start a room', opens: false, onTap: roomBusy ? null : startRoom),
            Padding(
              padding: const EdgeInsets.only(left: Space.s4),
              child: Row(
                children: [
                  Text('Join with a code', style: textStyle(size: TypeSize.fs15, height: 1.3)),
                  const Spacer(),
                  SizedBox(
                    width: 150,
                    child: _Field(controller: roomCode, hint: 'ABC234', onSubmit: joinRoom),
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
              Text(room.code, style: textStyle(size: TypeSize.fs28, weight: 700, height: 1.1)),
              Text(
                'Send this link to friends: it opens Watcher and joins the room. They can also '
                'type the code in Settings, Watch together.',
                style: textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.45),
              ),
            ],
          ),
          MenuRow(
            label: 'Copy the link',
            opens: false,
            onTap: () {
              unawaited(Clipboard.setData(ClipboardData(text: roomShareText(room.code))));
              page.flash('Link copied');
            },
          ),
          const MenuLine(),
          for (final m in room.members)
            MenuOption(
              label: m.name,
              tag: m.name == room.host ? 'Started it' : null,
              detail: m.on ? null : 'Away',
              chosen: false,
              onTap: () {},
            ),
          const MenuLine(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2),
            child: Wrap(
              spacing: Space.s2,
              children: [
                for (final r in roomReactions)
                  MenuButton(label: r, onTap: () => unawaited(Live.shared.react(r))),
              ],
            ),
          ),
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

  Future<void> joinRoom(String code) async {
    if (code.trim().isEmpty) return;
    setState(() => roomNote = 'Joining…');
    final joined = await Live.shared.join(code);
    if (!mounted) return;
    setState(() => roomNote = joined.error ?? '');
    if (joined.room != null) {
      roomCode.clear();
      page.flash(
        joined.room!.host == null
            ? 'You joined the room'
            : 'You joined ${joined.room!.host}’s room',
      );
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
            onTap: () {
              page.player.pause();
              o.open(url);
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

  Widget get moreList {
    final a = page.loopA, b = page.loopB;
    final touch = touchOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MenuRow(label: 'Skip by', value: '${prefs.get<num>('skip')} s', onTap: () => open('skip')),
        // A computer: each film opens filling the screen.
        if (!Platform.isAndroid && !Platform.isIOS)
          MenuRow(
            label: 'Open films in fullscreen',
            value: prefs.get<bool>('openFullscreen') ? 'On' : 'Off',
            opens: false,
            onTap: () => change({'openFullscreen': !prefs.get<bool>('openFullscreen')}),
          ),
        MenuRow(
          label: 'Skip intro and next episode',
          value: prefs.get<bool>('skipButtons') ? 'On' : 'Off',
          opens: false,
          onTap: () => change({'skipButtons': !prefs.get<bool>('skipButtons')}),
        ),
        // Intros and recaps skipped without a press, where their times are known; a moment to
        // undo each.
        MenuRow(
          label: 'Skip intros by themselves',
          value: prefs.get<bool>('autoSkip') ? 'On' : 'Off',
          opens: false,
          onTap: () => change({'autoSkip': !prefs.get<bool>('autoSkip')}),
        ),
        // Copies this phone dropped frames on are left out for a few days; this tries them again
        // at once, after a phone that was hot or busy has cooled down.
        if (Platform.isAndroid)
          MenuRow(
            label: 'Forget copies that stuttered',
            opens: false,
            onTap: () {
              Decoders.forget(prefs);
              page.flash('They’ll be tried again');
            },
          ),
        if (Platform.isAndroid)
          MenuRow(
            label: 'Direct to screen (weak phones)',
            value: prefs.get<bool>('directToScreen') ? 'On' : 'Off',
            opens: false,
            onTap: () {
              final on = !prefs.get<bool>('directToScreen');
              change({'directToScreen': on});
              page.flash(
                on
                    ? 'From the next film. Brightness and contrast won’t apply'
                    : 'From the next film',
              );
            },
          ),
        Padding(
          padding: const EdgeInsets.only(left: Space.s4),
          child: Row(
            children: [
              Text('Go to', style: textStyle(size: TypeSize.fs15, height: 1.3)),
              const Spacer(),
              SizedBox(
                width: 150,
                child: _Field(
                  controller: jump,
                  hint: '1:02:03',
                  onSubmit: (text) {
                    final time = parseTime(text);
                    if (time == null) return page.flash('Use a time like 1:02:03');
                    page.seekTo(Duration(seconds: time));
                    jump.clear();
                  },
                ),
              ),
            ],
          ),
        ),
        MenuRow(
          label: 'Loop a section',
          opens: false,
          value: a == null
              ? 'Set start'
              : b == null
              ? 'From ${formatClock(a.inSeconds)}, set end'
              : '${formatClock(a.inSeconds)} to ${formatClock(b.inSeconds)}, clear',
          onTap: page.markLoop,
        ),
        MenuRow(
          label: 'Previous frame',
          opens: false,
          value: touch ? null : 'W',
          onTap: () => page.engine.stepFrame(-1),
        ),
        MenuRow(
          label: 'Next frame',
          opens: false,
          value: touch ? null : 'E',
          onTap: () => page.engine.stepFrame(1),
        ),
        MenuRow(label: 'Save a screenshot', opens: false, onTap: page.screenshot),
        const MenuLine(),
        MenuRow(label: 'Stream details', onTap: () => open('info')),
        // Keys mean nothing to a finger.
        if (!touch) MenuRow(label: 'Keyboard shortcuts', onTap: () => open('keys')),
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

  Widget get keysList => MenuFacts(facts: [for (final (key, what) in playerKeys) (what, key)]);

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
    'quality' => qualityList,
    'audio' => audioList,
    'stream' => streamList,
    'episodes' => episodeList,
    'marks' => marksList,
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
    'sublang2' => secondLanguageList,
    'timing' => timingList,
    'style' => styleList,
    'picture' => pictureList,
    'fit' => MenuChoice<String>(
      value: prefs.get<String>('fit'),
      options: _fits.keys.toList(),
      onChange: (fit) {
        change({'fit': fit});
        back();
      },
      show: (f) => _fits[f]!,
    ),
    'aspect' => MenuChoice<String>(
      value: prefs.get<String>('aspect'),
      options: aspects.cast<String>(),
      onChange: (aspect) {
        change({'aspect': aspect});
        back();
      },
      show: (a) => a.isEmpty ? 'Original' : a,
    ),
    'rotate' => MenuChoice<int>(
      value: prefs.get<num>('rotate').toInt(),
      options: const [0, 90, 180, 270],
      onChange: (rotate) {
        change({'rotate': rotate});
        back();
      },
      show: (r) => '$r°',
    ),
    'sound' => soundList,
    'speakers' => speakerList,
    'outside' => outsideList,
    'together' => togetherList,
    'chapters' => chapterList,
    'more' => moreList,
    'skip' => MenuChoice<int>(
      value: prefs.get<num>('skip').toInt(),
      options: _skips,
      onChange: (skip) {
        change({'skip': skip});
        back();
      },
      show: (s) => '$s seconds',
    ),
    'info' => infoList,
    'keys' => keysList,
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = phoneLayout(size);
    // A phone's menu rises from the bottom at the right edge, only as wide as its rows need: the
    // whole width only on a screen narrower than that. Narrower than the screen, it can stand
    // taller, as a phone held sideways has little height.
    // Clear of a phone's camera cutout and rounded corners (fullscreen leaves the picture under
    // them) and of a TV's cropped edges.
    final clear = MediaQuery.paddingOf(context) + (onTv ? tvOverscan : EdgeInsets.zero);
    final phoneWide = min(size.width - clear.horizontal, phoneMenuWidth);
    final fullWidth = phoneWide >= size.width - clear.horizontal;
    final parent = menuParent[page.tab];
    focusFirstRow();
    final panel = ClipRRect(
      borderRadius: phone
          ? const BorderRadius.vertical(top: Radius.circular(12))
          : BorderRadius.circular(10),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          width: phone ? phoneWide : menuWidth,
          constraints: BoxConstraints(
            maxHeight: phone
                ? (size.height - clear.vertical) * (fullWidth ? 0.72 : 0.92)
                : (size.height - 120 - clear.vertical).clamp(0, 560),
          ),
          decoration: BoxDecoration(
            color: const Color.fromRGBO(20, 20, 19, 0.92),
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
                      note: page.tab == 'stream' ? app.netSpeed.label : null,
                      onBack: parent == null ? null : () => open(parent),
                      onClose: close,
                      on: page.tab == 'subtitles' ? page.chosen != null : null,
                      onSwitch: page.setSubtitles,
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

// Where the menu sits off a phone: this wide, this far in from the right and up from the bottom.
// Skip intro and Next episode sit just left of it while it's open (watch_page.dart's _SkipCorner).
const menuWidth = 340.0;
const phoneMenuWidth = 360.0;
const menuRight = Space.s5;
const menuBottom = 84.0;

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
