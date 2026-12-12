// Every key and button Watcher answers on this device, by what it's pressed on: a computer's
// keyboard (the player's keyboard shortcuts among them) and headphones; a TV's remote; a phone's
// touches in the player, and its headphones; a game controller on Android and a TV, once one has
// been used or connected here. A Mac's keys are shown as a Mac's: ⌘ for Ctrl, ⌥ for Alt. Opened
// from Settings.
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'page_frame.dart';
import '../browse/browse_page.dart' show PageColumn, PageHeading;
import '../design/tokens.dart';
import '../input/controller.dart' show Controllers;
import '../player/player_menu.dart' show playerKeys;

const _browsing = [
  ('Arrows or Tab', 'Move between posters, rows and links'),
  ('Enter', 'Open'),
  ('/', 'Search'),
  ('Esc', 'In search: close the suggestions, then clear the words, then go back'),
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

// A phone's player, by touch (watch_page.dart's onTouchTap, onHoldStart, the swipes and the
// touch lock).
const _touch = [
  ('Tap', 'Show or hide the controls'),
  ('Double tap left or right', 'Skip back or forward; tap again to go further'),
  ('Touch and hold', 'Play at 2× while you hold'),
  ('Swipe sideways', 'Move through the film'),
  ('Swipe up or down on the right', 'Volume'),
  ('Swipe up or down on the left', 'Brightness'),
  ('Pinch', 'Make the picture larger, to fill the screen'),
  ('Lock', 'Touches do nothing until you tap the screen, then Unlock'),
];

const _headphones = [
  ('One press', 'Play or pause'),
  ('Two presses', 'Next episode'),
  ('Three presses', 'Previous episode, where the headphones send it'),
  ('Taken out', 'Pauses the film. It doesn’t start again by itself'),
  ('Lock screen, watch, car', 'Play, pause and skip from there too'),
];

// A controller's buttons, by an Xbox controller's names. The same as the remote's keys.
const _padBrowsing = [
  ('D-pad or Left stick', 'Move between posters, rows and links'),
  ('A', 'Open'),
  ('Hold A or Y', 'A poster’s options'),
  ('B', 'Back, or close what’s open'),
  ('X', 'Play or pause the mini player'),
  ('LB, RB', 'The section before or after'),
  ('LT, RT', 'A screen up or down'),
  ('Start', 'Filters, on a page that lists titles'),
  ('View', 'Search'),
  ('R3', 'Back to the top'),
  ('Right stick', 'Scroll the page'),
];

const _padPlayer = [
  ('In the player', ''),
  ('A', 'Play or pause, or the button showing, such as Skip intro'),
  ('X', 'Play or pause'),
  ('LB, RB', 'Skip back or forward; hold to keep going'),
  ('Left, Right', 'Skip back or forward'),
  ('Up or Start', 'The player’s menu'),
  ('Down', 'Show the time and the controls'),
  ('B', 'Close the menu, then leave the film'),
  ('Y', 'Subtitles on or off'),
  ('LT, RT', 'Previous or next episode'),
  ('View', 'What’s playing'),
  ('L3', 'The next sound language'),
];

const padKeys = [..._padBrowsing, ..._padPlayer];

// How the keys of a part are shown: drawn as keys, or said in words.
enum Caps { keys, words }

// The kinds of device whose inputs the page shows.
enum ControlsFor { tv, phone, computer }

ControlsFor get controlsHere => onTv
    ? ControlsFor.tv
    : Platform.isAndroid
    ? ControlsFor.phone
    : ControlsFor.computer;

// What Settings' Controls row says the page holds; [pad]: a controller has been seen here.
String controlsSummary(ControlsFor here, {bool pad = false}) => switch (here) {
  ControlsFor.tv => pad ? 'The remote and game controllers' : 'The remote',
  ControlsFor.phone =>
    pad ? 'Touch, headphones and game controllers' : 'Touch in the player, and headphones',
  ControlsFor.computer => 'Keyboard shortcuts, headphones and media keys',
};

// A key as a Mac's keyboard names it: ⌘ for Ctrl, ⌥ for Alt, and back and forward as ⌘[ and ⌘].
String macKeys(String keys) {
  if (keys == 'Alt + Left, Right') return '⌘ + [, ]';
  return keys
      .replaceAll(RegExp(r'\bCtrl\b'), '⌘')
      .replaceAll(RegExp(r'\bAlt\b'), '⌥')
      .replaceAll(RegExp(r'\bCmd\b'), '⌘');
}

// The parts shown on [here], in order; [mac] names the keys as a Mac does; [pad]: a game
// controller has been seen on this device (Android), so its part shows too.
List<(String, List<(String, String)>, Caps)> controlParts(
  ControlsFor here, {
  bool mac = false,
  bool pad = false,
}) {
  List<(String, String)> keys(List<(String, String)> list) =>
      mac ? [for (final (k, what) in list) (macKeys(k), what)] : list;
  return [
    ...switch (here) {
      ControlsFor.tv => [('TV remote', _remote, Caps.keys)],
      // Presses of a button, not keys: said in words.
      ControlsFor.phone => [
        ('Touch, in the player', _touch, Caps.words),
        ('Headphones', _headphones, Caps.words),
      ],
      ControlsFor.computer => [
        ('Keyboard, while browsing', keys(_browsing), Caps.keys),
        ('Keyboard, in the player', keys([...playerKeys]), Caps.keys),
        ('Headphones and media keys', _headphones, Caps.words),
      ],
    },
    // A phone's player sets the volume with the right stick too; a TV's leaves that to the TV.
    if (pad && here != ControlsFor.computer)
      (
        'Game controller',
        here == ControlsFor.phone ? [...padKeys, ('Right stick', 'Volume up or down')] : padKeys,
        Caps.words,
      ),
  ];
}

class ControlsPage extends StatelessWidget {
  const ControlsPage({super.key, this.here, this.mac, this.pad});

  // Stand in for this device in tests.
  final ControlsFor? here;
  final bool? mac;
  // Stand in for the controllers seen here.
  final bool? pad;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Controllers.shared,
    builder: (context, _) {
      final where = here ?? controlsHere;
      return SingleColumnPage(
        child: Padding(
          padding: const EdgeInsets.only(bottom: Space.s24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const PageHeading(title: 'Controls'),
              PageColumn(
                width: singleColumnWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (title, keys, caps) in controlParts(
                      where,
                      mac: mac ?? Platform.isMacOS,
                      pad: pad ?? Controllers.shared.seen,
                    ))
                      _Part(title: title, keys: keys, caps: caps),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

// A heading, then one line per key: what's pressed on the left, what it does on the right. A
// line with nothing on the right is a smaller heading inside the part.
class _Part extends StatelessWidget {
  const _Part({required this.title, required this.keys, this.caps = Caps.keys});

  final String title;
  final List<(String, String)> keys;
  // Whether what's pressed is drawn as keys (Keys), or said in words.
  final Caps caps;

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
                      child: switch (caps) {
                        Caps.keys => Keys(key),
                        Caps.words => Text(
                          key,
                          style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.35),
                        ),
                      },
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
      decoration: BoxDecoration(
        color: Tone.surface3,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: Tone.ruleStrong),
        // Raised a little off the page, as a key is.
        boxShadow: const [BoxShadow(color: Color(0xCC000000), offset: Offset(0, 2))],
      ),
      // As wide as its name: centred without taking all the width a line of keys offers.
      child: Center(
        widthFactor: 1,
        child: arrow != null
            ? Icon(arrow, size: 14, color: Tone.print)
            : Text(name, style: textStyle(size: TypeSize.fs13, weight: 600, height: 1)),
      ),
    );
  }
}
