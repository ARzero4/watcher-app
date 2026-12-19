// An invite or reset code: 16 characters, shown as four boxes of four. One field takes the
// typing underneath them, so typing runs on from box to box, Backspace runs back, and a whole
// code pasted anywhere fills all four, with or without its dashes, in any case. Only the
// characters codes are made of can be typed: never I, L, O, 0 or 1, which read alike.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../design/tap.dart' show ArrowsLeave;
import '../design/tokens.dart';

// The characters the service makes codes from (server/src/accounts.js).
const codeAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const codeLength = 16;

// What's kept of anything typed or pasted: capitals, only the code's own characters, at most 16.
String cleanCode(String text) {
  final out = StringBuffer();
  for (final c in text.toUpperCase().split('')) {
    if (codeAlphabet.contains(c)) out.write(c);
    if (out.length == codeLength) break;
  }
  return out.toString();
}

// The code as people write it: K7QM-2HXP-9RTA-W4NC.
String showCode(String code) =>
    [for (var i = 0; i < code.length; i += 4) code.substring(i, (i + 4).clamp(0, code.length))]
        .join('-');

// A whole code inside pasted text, such as a message "Your invite code: K7QM-2HXP-9RTA-W4NC" or
// a link: its four groups of four, with or without dashes or spaces, standing on their own.
// Null when there's none, so a message's other words never end up in the boxes.
final _inText = RegExp(
  r'(?<![A-Za-z0-9])([A-HJKMNP-Za-hjkmnp-z2-9]{4})[-\s]?([A-HJKMNP-Za-hjkmnp-z2-9]{4})[-\s]?'
  r'([A-HJKMNP-Za-hjkmnp-z2-9]{4})[-\s]?([A-HJKMNP-Za-hjkmnp-z2-9]{4})(?![A-Za-z0-9])',
);

String? findCode(String text) {
  final m = _inText.firstMatch(text);
  return m == null ? null : [for (var i = 1; i <= 4; i++) m.group(i)!].join().toUpperCase();
}

class _CodeOnly extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue next) {
    // A paste (more than a few characters at once) that holds a whole code takes the boxes over,
    // whatever was in them and whatever words came with it.
    final added = next.text.length - old.text.length;
    final pasted = added > 3 ? findCode(next.text) : null;
    final clean = pasted ?? cleanCode(next.text);
    return TextEditingValue(
      text: clean,
      selection: TextSelection.collapsed(offset: clean.length),
    );
  }
}

class CodeField extends StatefulWidget {
  const CodeField({
    super.key,
    required this.controller,
    required this.label,
    this.onSubmit,
    this.autofocus = false,
  });

  final TextEditingController controller;
  // Read by screen readers: "Invite code" or "Reset code".
  final String label;
  final VoidCallback? onSubmit;
  final bool autofocus;

  @override
  State<CodeField> createState() => _CodeFieldState();
}

class _CodeFieldState extends State<CodeField> {
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() => setState(() {}));
    widget.controller.addListener(_changed);
  }

  void _changed() => setState(() {});

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.controller.text;
    return LayoutBuilder(
      builder: (_, box) {
        // Four boxes and three dashes across the column, never wider than looks right. On a
        // narrow phone at its largest display size even the smallest boxes don't fit: the row is
        // drawn smaller as a whole then, rather than running off the screen.
        final gap = box.maxWidth < 380 ? Space.s1 : Space.s2;
        final dash = box.maxWidth < 380 ? 8.0 : 12.0;
        final boxWidth = ((box.maxWidth - 3 * (dash + 2 * gap)) / 4).clamp(48.0, 104.0);
        final letter = (boxWidth / 3.4).clamp(18.0, 32.0);
        return Stack(
          children: [
            // The field that takes the typing, under the boxes and the same size, invisible.
            Positioned.fill(
              child: Opacity(
                opacity: 0,
                child: ArrowsLeave(
                  child: TextField(
                    controller: widget.controller,
                    focusNode: focus,
                    autofocus: widget.autofocus,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.visiblePassword,
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: [_CodeOnly()],
                    onSubmitted: (_) => widget.onSubmit?.call(),
                    showCursor: false,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      labelText: widget.label,
                      counterText: '',
                    ),
                  ),
                ),
              ),
            ),
            IgnorePointer(
              child: ExcludeSemantics(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var g = 0; g < 4; g++) ...[
                        if (g > 0)
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: gap),
                            child: Container(width: dash, height: 2, color: Tone.ruleStrong),
                          ),
                        _Group(
                          width: boxWidth,
                          letter: letter,
                          text: code.length > g * 4
                              ? code.substring(g * 4, (g * 4 + 4).clamp(0, code.length))
                              : '',
                          // The box the next character goes in, while the field has focus.
                          current:
                              focus.hasFocus &&
                              (code.length ~/ 4 == g || (code.length == codeLength && g == 3)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({
    required this.width,
    required this.letter,
    required this.text,
    required this.current,
  });

  final double width, letter;
  final String text;
  final bool current;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: letter * 2.1,
    decoration: BoxDecoration(
      color: Tone.control,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: current ? Tone.print : Tone.controlEdge, width: current ? 1.5 : 1),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        for (var i = 0; i < 4; i++)
          SizedBox(
            width: letter * 0.62,
            child: i < text.length
                ? Text(
                    text[i],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: Face.display,
                      fontSize: letter,
                      fontVariations: const [FontVariation.weight(700)],
                      height: 1,
                      color: Tone.print,
                    ),
                  )
                // An empty place: a short mark where its character will go.
                : Center(
                    child: Container(
                      height: 2,
                      width: letter * 0.4,
                      color: i == text.length && current ? Tone.print : Tone.ruleStrong,
                    ),
                  ),
          ),
      ],
    ),
  );
}
