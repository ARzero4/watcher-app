// Play on another of my devices (together.dart): choosing the device, and the remote that steers
// it afterwards from this one, a phone most often. Both rise from the bottom as sheets.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show LinkButton;
import '../title/title_page.dart' show formatClock;
import 'streams.dart' show episodeLabel;
import 'together.dart';

// "Play on…" beside Play on a title page, while another of the person's devices is on. [href] is
// the player's address Play would open (/watch/<slug>?ep=…).
class PlayOnButton extends StatelessWidget {
  const PlayOnButton({super.key, required this.href, this.title = ''});

  final String href;
  final String title;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<LiveDevice>>(
    valueListenable: Live.shared.devices,
    builder: (context, devices, _) {
      if (devices.isEmpty) return const SizedBox.shrink();
      final uri = Uri.parse(href);
      final slug = uri.pathSegments.length > 1 ? uri.pathSegments[1] : '';
      final ep = uri.queryParameters['ep'];
      return LinkButton(
        label: 'Play on…',
        onTap: () {
          // From where this device would resume it.
          final place = app.store.resumeOf(ep == null ? slug : '$slug/$ep');
          final at = (place?['time'] as num?)?.toDouble() ?? 0;
          unawaited(showPlayOn(context, slug: slug, ep: ep, title: title, position: at));
        },
      );
    },
  );
}

// Chooses one of the person's other devices and opens [slug] (and [ep]) there at [position]
// seconds, then shows the remote for it. [sent] is told once it's on its way (the player here
// pauses).
Future<void> showPlayOn(
  BuildContext context, {
  required String slug,
  String? ep,
  String title = '',
  double position = 0,
  VoidCallback? sent,
}) async {
  final chosen = await showModalBottomSheet<LiveDevice>(
    context: context,
    backgroundColor: Tone.surface2,
    builder: (context) => SafeArea(
      child: ValueListenableBuilder<List<LiveDevice>>(
        valueListenable: Live.shared.devices,
        builder: (context, devices, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _Heading('Play on'),
            if (devices.isEmpty)
              const _Note(
                'None of your other devices is on. Open Watcher on your TV or computer, '
                'signed in as you.',
              ),
            for (final d in devices)
              _Row(icon: _iconOf(d.kind), label: d.name, onTap: () => Navigator.of(context).pop(d)),
            const SizedBox(height: Space.s3),
          ],
        ),
      ),
    ),
  );
  if (chosen == null || !context.mounted) return;
  Live.shared.remoteFor = chosen.id;
  // Already playing this there: only its remote, rather than sending it back to this device's
  // place.
  final there = Live.shared.statuses.value[chosen.id];
  if (there != null && there.slug == slug && there.ep == ep) {
    sent?.call();
    return showRemote(context, chosen);
  }
  final ok = await Live.shared.send(chosen.id, {
    'type': 'open',
    'slug': slug,
    'ep': ?ep,
    'title': title,
    'position': position,
  });
  if (!context.mounted) return;
  if (!ok) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text('${chosen.name} couldn’t be reached. Is Watcher open on it?')),
    );
    return;
  }
  sent?.call();
  await showRemote(context, chosen);
}

IconData _iconOf(String kind) => switch (kind) {
  'tv' => Icons.tv,
  'phone' => Icons.smartphone,
  _ => Icons.computer,
};

// The remote for [device]: what it's playing and where, play and pause, skips, the next
// episode, its volume and subtitles. Its film's place moves on here by itself between the
// device's own word on it.
Future<void> showRemote(BuildContext context, LiveDevice device) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: Tone.surface2,
  isScrollControlled: true,
  builder: (_) => SafeArea(child: _Remote(device: device)),
);

class _Remote extends StatefulWidget {
  const _Remote({required this.device});

  final LiveDevice device;

  @override
  State<_Remote> createState() => _RemoteState();
}

class _RemoteState extends State<_Remote> {
  Timer? tick;
  double? dragging;

  @override
  void initState() {
    super.initState();
    tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && dragging == null) setState(() {});
    });
  }

  @override
  void dispose() {
    tick?.cancel();
    super.dispose();
  }

  void send(Map<String, Object?> command) {
    unawaited(
      Live.shared.send(widget.device.id, command).then((ok) {
        if (!ok && mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text('${widget.device.name} isn’t on any more.')));
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Map<String, DeviceStatus>>(
    valueListenable: Live.shared.statuses,
    builder: (context, statuses, _) {
      final s = statuses[widget.device.id];
      final at = s?.positionAt(Live.shared.clock.now()) ?? 0;
      final length = s?.duration ?? 0;
      // The other device's own "Skip by".
      final skip = s?.skip ?? 10;
      final what = s == null || s.slug == null
          ? 'Opening…'
          : [if (s.title.isNotEmpty) s.title, if (s.ep != null) episodeLabel(s.ep!)].join(', ');
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Heading('Playing on ${widget.device.name}'),
            Text(
              what.isEmpty ? 'Playing' : what,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
            ),
            const SizedBox(height: Space.s3),
            if (length > 0) ...[
              Material(
                type: MaterialType.transparency,
                // Up and Down leave the slider, as a remote's or a controller's arrows must;
                // only Left and Right move it.
                child: ArrowsLeave(
                  child: MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(navigationMode: NavigationMode.directional),
                    child: Slider(
                      value: (dragging ?? at).clamp(0, length),
                      max: length,
                      activeColor: Tone.print,
                      inactiveColor: Tone.ruleStrong,
                      onChanged: (v) => setState(() => dragging = v),
                      onChangeEnd: (v) {
                        setState(() => dragging = null);
                        send({'type': 'seek', 'at': v});
                      },
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  Text(formatClock((dragging ?? at).round()), style: _small),
                  const Spacer(),
                  Text(formatClock(length.round()), style: _small),
                ],
              ),
              const SizedBox(height: Space.s3),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _Button(
                  icon: Icons.fast_rewind,
                  label: 'Back $skip seconds',
                  onTap: () => send({'type': 'skip', 'by': -skip}),
                ),
                _Button(
                  icon: s?.playing ?? false ? Icons.pause : Icons.play_arrow,
                  label: s?.playing ?? false ? 'Pause' : 'Play',
                  big: true,
                  onTap: () => send({'type': 'toggle'}),
                ),
                _Button(
                  icon: Icons.fast_forward,
                  label: 'Forward $skip seconds',
                  onTap: () => send({'type': 'skip', 'by': skip}),
                ),
                if (s?.hasNext ?? false)
                  _Button(
                    icon: Icons.skip_next,
                    label: 'Next episode',
                    onTap: () => send({'type': 'next'}),
                  ),
              ],
            ),
            const SizedBox(height: Space.s3),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _Button(
                  icon: Icons.volume_down,
                  label: 'Quieter',
                  onTap: () => send({'type': 'volume', 'by': -0.1}),
                ),
                _Button(
                  icon: Icons.volume_up,
                  label: 'Louder',
                  onTap: () => send({'type': 'volume', 'by': 0.1}),
                ),
                _Button(
                  icon: s?.subtitles ?? false
                      ? Icons.closed_caption
                      : Icons.closed_caption_off_outlined,
                  label: s?.subtitles ?? false ? 'Subtitles off' : 'Subtitles on',
                  onTap: () => send({'type': 'subtitles', 'on': !(s?.subtitles ?? false)}),
                ),
              ],
            ),
            // Skip intro (or recap) while the device offers it.
            if (s?.skipOffer case final offer?) ...[
              const SizedBox(height: Space.s3),
              Center(
                child: LinkButton(
                  label: offer == 'recap' ? 'Skip recap' : 'Skip intro',
                  onTap: () => send({'type': 'skipPart'}),
                ),
              ),
            ],
            // The device's sound tracks and subtitle languages, to choose from here.
            if ((s?.sounds.length ?? 0) > 1)
              _Choices(
                label: 'Sound',
                choices: s!.sounds,
                chosen: s.sound,
                onChoose: (id) => send({'type': 'sound', 'id': id}),
              ),
            if (s != null && s.subtitleLangs.isNotEmpty)
              _Choices(
                label: 'Subtitles',
                choices: [(id: '', label: 'Off'), ...s.subtitleLangs],
                chosen: s.subtitleLang ?? '',
                onChoose: (lang) => send({'type': 'subtitleLang', 'lang': lang}),
              ),
          ],
        ),
      );
    },
  );
}

final _small = textStyle(size: TypeSize.fs13, color: Tone.silver, height: 1.2);

// A row of choices on the remote (sound tracks, subtitle languages), the one in use marked.
class _Choices extends StatelessWidget {
  const _Choices({
    required this.label,
    required this.choices,
    required this.chosen,
    required this.onChoose,
  });

  final String label;
  final List<({String id, String label})> choices;
  final String? chosen;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Space.s4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: _small),
        const SizedBox(height: Space.s2),
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final c in choices)
                Padding(
                  padding: const EdgeInsets.only(right: Space.s2),
                  child: Tap(
                    onTap: () => onChoose(c.id),
                    label: '$label: ${c.label}',
                    builder: (_, hover) => Container(
                      padding: const EdgeInsets.symmetric(horizontal: Space.s3),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.id == chosen
                            ? Tone.print
                            : hover
                            ? Tone.controlHover
                            : Tone.control,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        c.label,
                        style: textStyle(
                          size: TypeSize.fs13,
                          weight: 600,
                          height: 1.2,
                          color: c.id == chosen ? Tone.screen : Tone.print,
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
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.s5, Space.s5, Space.s5, Space.s3),
    child: Text(text, style: textStyle(size: TypeSize.fs17, weight: 600, height: 1.3)),
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s2),
    child: Text(
      text,
      style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.45),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: 'Play on $label',
    builder: (_, hover) => Container(
      color: hover ? Tone.controlHover : null,
      padding: const EdgeInsets.symmetric(horizontal: Space.s5, vertical: Space.s3),
      child: Row(
        children: [
          Icon(icon, size: 22, color: Tone.print),
          const SizedBox(width: Space.s3),
          Expanded(child: Text(label, style: textStyle(height: 1.3))),
        ],
      ),
    ),
  );
}

class _Button extends StatelessWidget {
  const _Button({required this.icon, required this.label, required this.onTap, this.big = false});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool big;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Container(
      width: big ? 64 : 52,
      height: big ? 64 : 52,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: big
            ? Tone.print
            : hover
            ? Tone.controlHover
            : Tone.control,
      ),
      child: Icon(icon, size: big ? 32 : 24, color: big ? Tone.screen : Tone.print),
    ),
  );
}
