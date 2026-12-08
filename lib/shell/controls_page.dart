// Every key and button Watcher answers, by what it's pressed on: a keyboard, a TV remote,
// headphones, a game controller. Opened from Settings.
import 'package:material_ui/material_ui.dart';

import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../design/tokens.dart';
import '../player/player_menu.dart' show playerKeys;

const _browsing = [
  ('Arrows or Tab', 'Move between posters, rows and links'),
  ('Enter', 'Open'),
  ('/', 'Search'),
  ('Esc', 'Leave the search box'),
  ('Menu', 'Filters, on a page that lists titles'),
  ('Ctrl + F', 'Filters, from any page'),
  ('F11', 'Fill the screen, or leave it'),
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
  ('Channel up, Channel down', 'Next or previous episode'),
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
                // Presses of a button, not keys: said in words.
                const _Part(title: 'Headphones and media keys', keys: _headphones, caps: false),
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
  const _Part({required this.title, required this.keys, this.caps = true});

  final String title;
  final List<(String, String)> keys;
  // Whether what's pressed is drawn as keys (Keys), or said in words.
  final bool caps;

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width <= phoneWidth;
    return Padding(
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
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: narrow ? 150 : 230,
                      child: caps
                          ? Keys(key)
                          : Text(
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
}

// The words between keys: "Space or K", "Alt + Left, Right", ", and ." (where the first comma is
// a key). Something must come before each, so a key that is a comma isn't taken for one.
final _between = RegExp(r'(?<=\S)( or | and | to | \+ |, )');
// What's pressed that isn't a key, said in words.
const _notKeys = {'Arrows', 'Media keys', 'Right click', 'Shoulder buttons'};
const _arrows = {
  'Left': Icons.arrow_back,
  'Right': Icons.arrow_forward,
  'Up': Icons.arrow_upward,
  'Down': Icons.arrow_downward,
};

// "Alt + Left, Right" as its parts: the keys, and the words between them.
List<({String text, bool key})> keyParts(String keys) {
  final parts = <({String text, bool key})>[];
  var at = 0;
  for (final m in _between.allMatches(keys)) {
    parts.add((text: keys.substring(at, m.start), key: true));
    parts.add((text: m.group(0)!.trim(), key: false));
    at = m.end;
  }
  parts.add((text: keys.substring(at), key: true));
  return [
    for (final p in parts) p.key && _notKeys.contains(p.text) ? (text: p.text, key: false) : p,
  ];
}

// What's pressed, drawn as keys: "Alt + Left, Right" is [Alt] + [←], [→]. A screen reader reads
// the plain words.
class Keys extends StatelessWidget {
  const Keys(this.keys, {super.key});

  final String keys;

  @override
  Widget build(BuildContext context) {
    final word = textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.35);
    final items = <Widget>[];
    for (final p in keyParts(keys)) {
      if (p.text == ',' && !p.key && items.isNotEmpty) {
        // A comma keeps to the key before it.
        items.last = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            items.last,
            Text(',', style: word),
          ],
        );
        continue;
      }
      items.add(
        p.key
            ? KeyCap(p.text)
            : Text(
                p.text,
                style: _notKeys.contains(p.text)
                    ? textStyle(size: TypeSize.fs15, weight: 500, height: 1.35)
                    : word,
              ),
      );
    }
    return Semantics(
      label: keys,
      excludeSemantics: true,
      child: Wrap(
        spacing: Space.s1 + 2,
        runSpacing: Space.s1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: items,
      ),
    );
  }
}

// One key: a small raised cap with a thin edge, its name in the pages' own type, an arrow as a
// glyph.
class KeyCap extends StatelessWidget {
  const KeyCap(this.name, {super.key});

  final String name;

  static const height = 26.0;

  @override
  Widget build(BuildContext context) {
    final arrow = _arrows[name];
    return Container(
      height: height,
      constraints: const BoxConstraints(minWidth: height),
      padding: const EdgeInsets.symmetric(horizontal: Space.s2 - 1),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Tone.surface3,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: Tone.ruleStrong),
        // Raised a little off the page, as a key is.
        boxShadow: const [BoxShadow(color: Color(0xCC000000), offset: Offset(0, 2))],
      ),
      child: arrow != null
          ? Icon(arrow, size: 14, color: Tone.print)
          : Text(name, style: textStyle(size: TypeSize.fs13, weight: 600, height: 1)),
    );
  }
}
