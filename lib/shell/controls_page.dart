// Every key and button Watcher answers, by what it's pressed on: a keyboard, a TV remote,
// headphones, a game controller. Opened from Settings.
import 'package:flutter/material.dart';

import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../design/tokens.dart';
import '../player/player_menu.dart' show playerKeys;

const _browsing = [
  ('Arrows or Tab', 'Move between posters, rows and links'),
  ('Enter', 'Open'),
  ('/', 'Search'),
  ('Esc', 'Leave the search box'),
  ('Menu', 'Filters, on a page that lists titles'),
  ('Alt + Left, Right', 'Back or forward'),
];

const _remote = [
  ('Arrows', 'Move between posters, rows and links'),
  ('OK', 'Open'),
  ('Back', 'Back'),
  ('Menu', 'Filters, on a page that lists titles'),
  ('In the player', ''),
  ('OK', 'Play or pause, or the button showing, such as Skip intro'),
  ('Left, Right', 'Skip back or forward; hold to keep going'),
  ('Up', 'The player’s menu'),
  ('Down', 'Show the time and the controls'),
  ('Play, Pause', 'Play or pause'),
  ('Rewind, Fast forward', 'Skip back or forward'),
  ('Next, Previous', 'Next or previous episode'),
  ('Channel up, down', 'Next or previous episode'),
  ('Captions', 'Subtitles on or off'),
  ('Audio', 'The next sound language'),
  ('Info', 'What’s playing'),
  ('Volume', 'The TV’s own volume'),
];

const _headphones = [
  ('One press', 'Play or pause'),
  ('Two presses', 'Next episode'),
  ('Three presses', 'Previous episode, where the headphones send it'),
  ('Taken out', 'Pauses the film. It doesn’t start again by itself'),
  ('Lock screen, watch, car', 'Play, pause and skip from there too'),
];

const _controller = [
  ('A', 'Open, or play and pause'),
  ('B', 'Back'),
  ('X', 'Play or pause'),
  ('Shoulder buttons', 'Skip back or forward'),
  ('Start', 'The player’s menu'),
];

class ControlsPage extends StatelessWidget {
  const ControlsPage({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PageHeading(title: 'Controls'),
        PageColumn(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (onTv) ...[
                const _Part(title: 'TV remote', keys: _remote),
                const _Part(title: 'Game controller', keys: _controller),
              ] else ...[
                const _Part(title: 'Keyboard, while browsing', keys: _browsing),
                _Part(title: 'Keyboard, in the player', keys: [...playerKeys]),
                const _Part(title: 'Headphones and media keys', keys: _headphones),
                const _Part(title: 'TV remote', keys: _remote),
                const _Part(title: 'Game controller', keys: _controller),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

// A heading, then one line per key: what's pressed on the left, what it does on the right. A
// line with nothing on the right is a smaller heading inside the part.
class _Part extends StatelessWidget {
  const _Part({required this.title, required this.keys});

  final String title;
  final List<(String, String)> keys;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s3),
        for (final (key, what) in keys)
          if (what.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Space.s4, bottom: Space.s1),
              child: Text(key, style: textStyle(size: TypeSize.fs15, weight: 600)),
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(vertical: Space.s2),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Tone.rule)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 190,
                    child: Text(
                      key,
                      style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.35),
                    ),
                  ),
                  const SizedBox(width: Space.s4),
                  Expanded(
                    child: Text(
                      what,
                      style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
      ],
    ),
  );
}
