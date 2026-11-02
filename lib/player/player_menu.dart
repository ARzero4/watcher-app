// The player's settings panel, as src/components/PlayerTools.jsx. mpv handles sound and picture
// itself, so what needed a special path in a browser here is one setting.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app.dart';
import '../design/tap.dart';
import '../downloads/downloads.dart';
import '../design/tokens.dart';
import '../title/title_page.dart' show formatClock;
import 'audio.dart';
import 'menu_parts.dart';
import 'prefs.dart';
import 'stream_info.dart';
import 'streams.dart';
import 'watch_page.dart';

const _titles = {
  'main': 'Settings',
  'speed': 'Speed',
  'quality': 'Resolution',
  'audio': 'Audio',
  'stream': 'Quality',
  'episodes': 'Episodes',
  'sleep': 'Sleep timer',
  'subtitles': 'Subtitles',
  'versions': 'Version',
  'timing': 'Subtitle timing',
  'style': 'Subtitle style',
  'picture': 'Picture',
  'fit': 'Fit',
  'aspect': 'Aspect ratio',
  'rotate': 'Rotate',
  'sound': 'Sound',
  'speakers': 'Speakers',
  'outside': 'Open in another player',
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
  'subtitles': 'main',
  'picture': 'main',
  'sound': 'main',
  'more': 'main',
  'outside': 'main',
  'versions': 'subtitles',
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
const _fits = {'contain': 'Whole picture', 'cover': 'Crop to fill', 'fill': 'Stretch'};
const _speeds = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0];
const _skips = [5, 10, 30, 60];
const _sleeps = [0, 15, 30, 60, 90];
const aspects = <Object>['', '16:9', '4:3', '21:9', '1:1'];
const zooms = <Object>[1.0, 1.25, 1.5, 2.0];
const _speakers = {
  Surround.automatic: ('Automatic', 'Fits the sound to this device’s speakers'),
  Surround.stereo: ('Stereo', 'Two speakers or headphones'),
  Surround.surround51: ('5.1 surround', 'Six speakers'),
  Surround.surround71: ('7.1 surround', 'Eight speakers'),
  Surround.receiver: ('Send to my receiver', 'Dolby and DTS pass untouched, including Atmos'),
};
const _keys = [
  ('Space or K', 'Play or pause'),
  ('F', 'Fullscreen'),
  ('M', 'Mute'),
  ('P', 'Picture in picture'),
  ('Left, Right', 'Skip back or forward'),
  ('Shift + Left, Right', 'Skip 3 seconds'),
  ('Ctrl + Left, Right', 'Skip 1 minute'),
  ('Up, Down', 'Volume'),
  ('[ and ]', 'Slower or faster'),
  ('=', 'Normal speed'),
  ('E and W', 'Next or previous frame'),
  ('V', 'Subtitles on or off'),
  ('G and H', 'Subtitles earlier or later'),
  ('A', 'Aspect ratio'),
  ('Z', 'Zoom'),
  ('L', 'Loop between two points'),
  ('N', 'Next episode'),
  ('T', 'Show the time'),
  ('?', 'This list'),
  ('Esc', 'Close, then leave the player'),
];

String _percent(double v) => '${(v * 100).round()}%';

String _audioLabel(dynamic t) {
  final words = [
    t.title ?? (t.language == null ? null : languageName(t.language as String)),
    t.codec,
    t.channels,
  ].nonNulls.join(', ');
  return words.isEmpty ? 'Track ${t.id}' : words;
}

class PlayerMenu extends StatefulWidget {
  const PlayerMenu({super.key, required this.page});

  final WatchPageState page;

  @override
  State<PlayerMenu> createState() => _PlayerMenuState();
}

class _PlayerMenuState extends State<PlayerMenu> {
  final search = TextEditingController();
  final jump = TextEditingController();

  WatchPageState get page => widget.page;
  PlayerPrefs get prefs => page.prefs;

  void open(String view) => page.refresh(() => page.tab = view);
  void close() => page.refresh(() => page.tab = '');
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
    search.dispose();
    jump.dispose();
    super.dispose();
  }

  Widget get mainList {
    final p = prefs;
    final speed = p.number('speed');
    final tracks = page.audioTracks;
    final videos = page.videoTracks;
    final current = page.player.state.track.audio;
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
          value: current.id == 'auto' || tracks.length < 2 ? 'Default' : _audioLabel(current),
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
            value: stream == null ? null : StreamInfo.of(stream).quality,
            onTap: () => open('stream'),
          ),
        if (page.seasons.isNotEmpty) MenuRow(label: 'Episodes', onTap: () => open('episodes')),
        const MenuLine(),
        MenuRow(label: 'Picture', onTap: () => open('picture')),
        MenuRow(label: 'Sound', value: presetName(p.eq), onTap: () => open('sound')),
        MenuRow(
          label: 'Sleep timer',
          value: page.sleep > 0 ? '${page.sleep} min' : 'Off',
          onTap: () => open('sleep'),
        ),
        // A phone can't hand a stream to another player by path.
        if (stream != null && !Platform.isAndroid && !Platform.isIOS)
          MenuRow(label: 'Open in another player', onTap: () => open('outside')),
        if (stream != null && Downloads.canSave(stream) && stream.addon != 'This device')
          MenuRow(
            label: app.downloads.has(stream.url) ? 'Saving to this device' : 'Download',
            opens: false,
            onTap: () async {
              await app.downloads.add(
                slug: page.widget.slug,
                title: page.movie!.title,
                stream: stream,
                ep: page.ep,
                year: page.movie!.year,
              );
              page.flash('Added to Downloads');
            },
          ),
        MenuRow(label: 'More', onTap: () => open('more')),
      ],
    );
  }

  Widget get audioList {
    final tracks = page.audioTracks;
    if (tracks.length < 2) return const MenuHelp('This stream has one sound track.');
    final current = page.player.state.track.audio;
    return Column(
      children: [
        for (final t in tracks)
          MenuOption(
            label: _audioLabel(t),
            chosen: t.id == current.id,
            onTap: () {
              page.player.setAudioTrack(t);
              if (t.language != null) change({'audioLang': t.language});
              page.refresh(() {});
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
              page.refresh(() {});
            },
          ),
      ],
    );
  }

  // Every stream that answered its check, sharpest first, by quality and size alone. Those that
  // didn't answer are left out; any still being checked show up as they answer.
  Widget get streamList {
    final viewing = page.viewing;
    final shown = [
      for (final (i, s) in page.order.indexed)
        if (i == page.at || (page.answered.containsKey(s.url) && page.answered[s.url] != false))
          (i, s, StreamInfo.of(s)),
    ]..sort((a, b) {
        // The one playing comes first among its equals, so a duplicate never hides it.
        if (a.$1 == page.at) return -1;
        if (b.$1 == page.at) return 1;
        final sharper = (b.$3.height ?? 0) - (a.$3.height ?? 0);
        return sharper != 0 ? sharper : bestScore(a.$3, viewing) - bestScore(b.$3, viewing);
      });
    // The same file offered by several add-ons is listed once; the others stay behind it in the
    // player's order, in case the one listed stops answering.
    final seen = <String>{};
    shown.retainWhere((e) => seen.add(sameStream(e.$2, e.$3)));
    shown.sort((a, b) {
      final sharper = (b.$3.height ?? 0) - (a.$3.height ?? 0);
      return sharper != 0 ? sharper : bestScore(a.$3, viewing) - bestScore(b.$3, viewing);
    });
    final waiting = page.order.where((s) => !page.answered.containsKey(s.url)).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, s, info) in shown)
          Row(
            children: [
              Expanded(
                child: MenuOption(
                  label: s.addon == 'This device' ? 'On this device' : info.quality,
                  detail: info.size,
                  chosen: i == page.at,
                  onTap: () => page.choose(i),
                ),
              ),
              if (Downloads.canSave(s) && s.addon != 'This device')
                Padding(
                  padding: const EdgeInsets.only(right: Space.s4),
                  child: FilterButton(
                    label: app.downloads.has(s.url) ? 'Downloading' : 'Download',
                    onTap: app.downloads.has(s.url) ? null : () => save(s),
                  ),
                ),
            ],
          ),
        if (waiting > 0) MenuHelp('Checking $waiting more…'),
      ],
    );
  }

  Future<void> save(Stream s) async {
    await app.downloads.add(
      slug: page.widget.slug,
      title: page.movie!.title,
      stream: s,
      ep: page.ep,
      year: page.movie!.year,
    );
    page.flash('Added to Downloads');
    if (mounted) setState(() {});
  }

  Widget get episodeList {
    final [season, ...] = page.ep!.split(':');
    final list =
        page.seasons.where((s) => '${s.number}' == season).firstOrNull?.episodes ?? const [];
    return Column(
      children: [
        for (final e in list)
          if (e.number != null && e.number != 0)
            MenuOption(
              label: '${e.number}. ${e.name ?? 'Episode ${e.number}'}',
              chosen: '$season:${e.number}' == page.ep,
              onTap: () => page.widget.router.go(
                watchHref(page.widget.slug, '$season:${e.number}'),
                replace: true,
              ),
            ),
      ],
    );
  }

  Widget get subtitleList {
    final groups = page.groups;
    final words = search.text.trim().toLowerCase();
    final shown = groups.where((g) => g.name.toLowerCase().contains(words)).toList();
    final chosen = page.chosen;
    final group = groups.where((g) => g.lang == chosen?.lang).firstOrNull;
    final delay = prefs.delayOf(page.saveAs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Field(
          controller: search,
          hint: 'Search ${groups.length} languages',
          onChanged: (_) => setState(() {}),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              if (words.isEmpty)
                MenuOption(label: 'Off', chosen: chosen == null, onTap: () => page.pick(null)),
              for (final g in shown)
                MenuOption(
                  label: g.name,
                  chosen: chosen?.lang == g.lang,
                  onTap: () => page.pick(chosen?.lang == g.lang ? chosen : g.items.first),
                ),
              if (shown.isEmpty) const MenuHelp('No language matches that.'),
            ],
          ),
        ),
        const MenuLine(),
        if ((group?.items.length ?? 0) > 1)
          MenuRow(
            label: 'Version',
            value: '${group!.items.length} available',
            onTap: () => open('versions'),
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
            onTap: () => page.pick(s),
          ),
      ],
    );
  }

  Widget get timingList {
    final delay = prefs.delayOf(page.saveAs);
    return _Pad(
      children: [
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
      const MenuLine(),
      _Pad(
        children: [
          MenuSlider(
            label: 'Zoom',
            value: prefs.number('zoom'),
            min: 1,
            max: 3,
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
        MenuSlider(
          label: 'Volume boost',
          value: prefs.number('boost'),
          min: 1,
          max: 2,
          step: 0.05,
          onChange: (v) {
            prefs.set({'boost': v});
            page.engine.applyVolume();
          },
          show: _percent,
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
            page.refresh(() {});
          },
        ),
    ],
  );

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
    final state = page.player.state;
    String value(String key, [String none = 'Unknown']) {
      final found = d[key] ?? '';
      return found.isEmpty ? none : found;
    }

    return MenuFacts(
      facts: [
        ('Stream', page.stream?.name ?? 'Watcher'),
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
      ],
    );
  }

  Widget get keysList => MenuFacts(facts: [for (final (key, what) in _keys) (what, key)]);

  Widget get body => switch (page.tab) {
    'main' => mainList,
    'speed' => MenuChoice<double>(
      value: prefs.number('speed'),
      options: _speeds,
      onChange: page.setSpeed,
      show: (v) => v == 1 ? 'Normal' : '$v×',
    ),
    'quality' => qualityList,
    'audio' => audioList,
    'stream' => streamList,
    'episodes' => episodeList,
    'sleep' => MenuChoice<int>(
      value: page.sleep,
      options: _sleeps,
      onChange: page.setSleep,
      show: (m) => m > 0 ? '$m minutes' : 'Off',
    ),
    'subtitles' => subtitleList,
    'versions' => versionList,
    'timing' => timingList,
    'style' => styleList,
    'picture' => pictureList,
    'fit' => MenuChoice<String>(
      value: prefs.get<String>('fit'),
      options: _fits.keys.toList(),
      onChange: (fit) => change({'fit': fit}),
      show: (f) => _fits[f]!,
    ),
    'aspect' => MenuChoice<String>(
      value: prefs.get<String>('aspect'),
      options: aspects.cast<String>(),
      onChange: (aspect) => change({'aspect': aspect}),
      show: (a) => a.isEmpty ? 'Original' : a,
    ),
    'rotate' => MenuChoice<int>(
      value: prefs.get<num>('rotate').toInt(),
      options: const [0, 90, 180, 270],
      onChange: (rotate) => change({'rotate': rotate}),
      show: (r) => '$r°',
    ),
    'sound' => soundList,
    'speakers' => speakerList,
    'outside' => outsideList,
    'more' => moreList,
    'skip' => MenuChoice<int>(
      value: prefs.get<num>('skip').toInt(),
      options: _skips,
      onChange: (skip) => change({'skip': skip}),
      show: (s) => '$s seconds',
    ),
    'info' => infoList,
    'keys' => keysList,
    _ => const SizedBox.shrink(),
  };

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = size.width <= phoneWidth;
    final parent = menuParent[page.tab];
    final panel = ClipRRect(
      borderRadius: phone
          ? const BorderRadius.vertical(top: Radius.circular(12))
          : BorderRadius.circular(10),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          width: phone ? size.width : 340,
          constraints: BoxConstraints(
            maxHeight: phone ? size.height * 0.72 : (size.height - 120).clamp(0, 560),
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
            child: ListenableBuilder(
              listenable: prefs,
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
    );
    return Positioned(right: phone ? 0 : Space.s5, bottom: phone ? 0 : 84, child: panel);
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
  );
}
