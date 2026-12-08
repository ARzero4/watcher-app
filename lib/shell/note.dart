// A short note along the bottom of the window ("Removed from my list", "Added to Downloads"),
// the same everywhere. On a phone it floats clear of the tab bar along the bottom, which sits
// over the pages rather than in the Scaffold's own place for one, so it would hide the tabs.
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../design/tokens.dart';
import 'header.dart' show phoneNavHeight;

// Whether the phone's tab bar is showing now: set by the shell as it draws the pages.
bool phoneNavShown = false;

SnackBar note(
  String text, {
  Duration duration = const Duration(milliseconds: 4000),
  String? action,
  VoidCallback? onAction,
  // How wide it is on a larger screen; a phone's runs the screen's width.
  double? width,
}) {
  final above = phoneNavShown;
  return SnackBar(
    content: noteText(
      Text(text, style: textStyle(size: TypeSize.fs15, height: 1.3)),
      action: action,
      width: above ? null : width,
    ),
    backgroundColor: Tone.surface3,
    behavior: SnackBarBehavior.floating,
    duration: duration,
    // Flutter's own margin, raised by the tab bar's height.
    margin: above ? const EdgeInsets.fromLTRB(15, 5, 15, 10 + phoneNavHeight) : null,
    width: above ? null : width,
    action: action == null
        ? null
        : SnackBarAction(label: action, textColor: Tone.print, onPressed: onAction ?? () {}),
  );
}

// A note's text, kept clear of the right side when the action drops below it. An action too
// wide to sit beside the text (over a quarter of the note) goes underneath; material_ui then
// keeps 16 px beside the text, where the SDK's Material, which the notes were made with, kept
// 40% of the note's width. The rest is kept here, so the text wraps where it did.
Widget noteText(Widget text, {required String? action, double? width}) {
  if (action == null) return text;
  return Builder(
    builder: (context) {
      // Measured as SnackBar measures it, with half its 16 px padding.
      final label = TextPainter(
        text: TextSpan(text: action, style: Theme.of(context).textTheme.labelLarge),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final needs = label.width + 8;
      label.dispose();
      // A phone's note runs the width less Flutter's 15 px margin either side.
      final noteWidth = width ?? MediaQuery.widthOf(context) - 30;
      if (needs / noteWidth <= 0.25) return text;
      return Padding(
        padding: EdgeInsets.only(right: max(0, noteWidth * 0.4 - 16)),
        child: text,
      );
    },
  );
}

// Shown in place of any note already up.
void showNote(
  BuildContext context,
  String text, {
  Duration duration = const Duration(milliseconds: 4000),
  String? action,
  VoidCallback? onAction,
  double? width,
}) => showNoteWith(
  ScaffoldMessenger.maybeOf(context),
  text,
  duration: duration,
  action: action,
  onAction: onAction,
  width: width,
);

void showNoteWith(
  ScaffoldMessengerState? messenger,
  String text, {
  Duration duration = const Duration(milliseconds: 4000),
  String? action,
  VoidCallback? onAction,
  double? width,
}) => messenger
  ?..hideCurrentSnackBar()
  ..showSnackBar(note(text, duration: duration, action: action, onAction: onAction, width: width));
