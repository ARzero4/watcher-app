// A short note along the bottom of the window ("Removed from my list", "Added to Downloads"),
// the same everywhere: as wide as its words and no wider than [noteMostWidth], in the middle of
// the bottom on a computer or a TV; on a phone, clear of the screen's sides and above the tab bar,
// which sits over the pages rather than in the Scaffold's own place for one. Its action (Undo,
// Open) is inside it. It goes by itself after a few seconds, longer with an action, and waits
// while the pointer or the keyboard's focus is on it; it can still be swiped away, and the next
// note takes its place at once.
import 'dart:async';
import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../design/display_size.dart' show displayScale;
import '../design/tap.dart';
import '../design/tokens.dart';
import 'header.dart' show phoneNavHeight;

// Whether the phone's tab bar is showing now: set by the shell as it draws the pages.
bool phoneNavShown = false;

const noteMostWidth = 480.0;
// From the screen's sides on a phone, and from the bottom (or the tab bar). A TV may crop the
// picture's edges, so its notes sit higher, inside the 27 the pages keep clear.
const noteSide = 16.0, noteBottom = 16.0, _tvCrop = 27.0;
// How long a note stays: a plain one, and one with something to do (6 to 8 s).
const noteTime = Duration(seconds: 4);
const noteWithActionTime = Duration(seconds: 7);

// The newest note made: a note showing gives way as soon as a newer one is made, wherever that
// one is shown from.
final _latest = ValueNotifier<int>(0);

TextStyle get _textStyle => textStyle(size: TypeSize.fs15, height: 1.3);
TextStyle get _actionStyle => textStyle(size: TypeSize.fs15, weight: 600, height: 1.3);
const _padding = EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s3);
const _actionPadding = EdgeInsets.symmetric(horizontal: Space.s3, vertical: Space.s2);

// The note's width for these words: as wide as they are on one line, up to [most], where they
// wrap.
double noteWidth(String text, String? action, double most, TextScaler scale) {
  double measure(String s, TextStyle style) {
    final p = TextPainter(
      text: TextSpan(text: s, style: style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: scale,
    )..layout();
    final w = p.width;
    p.dispose();
    return w;
  }

  // A little spare, for the text size the page draws at being a touch larger than measured.
  var w = measure(text, _textStyle) + _padding.horizontal + 6;
  if (action != null) {
    w += Space.s2 + measure(action, _actionStyle) + _actionPadding.horizontal - Space.s2;
  }
  return min(w, most).ceilToDouble();
}

// The window's width in the app's own points (the display size scales the app), and its text
// size, for a note made without a context.
({double width, TextScaler scale}) _screen() {
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  final view = dispatcher.implicitView;
  final width = view == null
      ? noteMostWidth + 2 * noteSide
      : view.physicalSize.width / view.devicePixelRatio / displayScale;
  return (width: width, scale: TextScaler.linear(dispatcher.textScaleFactor));
}

SnackBar note(
  String text, {
  Duration? duration,
  String? action,
  VoidCallback? onAction,
  // The most it may be across; never more than [noteMostWidth].
  double? width,
}) {
  final screen = _screen();
  final most = min(
    min(width ?? noteMostWidth, noteMostWidth),
    max(120.0, screen.width - 2 * noteSide),
  );
  final serial = ++_latest.value;
  final stay = action == null
      ? (duration ?? noteTime)
      : Duration(milliseconds: (duration ?? noteWithActionTime).inMilliseconds.clamp(6000, 8000));
  return SnackBar(
    content: _Note(serial: serial, stay: stay, text: text, action: action, onAction: onAction),
    backgroundColor: Tone.surface3,
    behavior: SnackBarBehavior.floating,
    padding: EdgeInsets.zero,
    elevation: 6,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    // Its own clock (_Note), which waits while it's pointed at; the Scaffold's wouldn't.
    duration: const Duration(days: 1),
    persist: true,
    // Centred by its margins (a SnackBar takes a width or margins, not both), which also lift
    // it clear of a phone's tab bar.
    margin: () {
      final side = max(0.0, (screen.width - noteWidth(text, action, most, screen.scale)) / 2);
      return EdgeInsets.fromLTRB(
        side,
        5,
        side,
        noteBottom + (phoneNavShown ? phoneNavHeight : 0) + (onTv ? _tvCrop : 0),
      );
    }(),
    hitTestBehavior: HitTestBehavior.deferToChild,
  );
}

// A note's text, kept clear of the right side when the action drops below it, for a SnackBar
// made with Flutter's own action (the player's). An action too wide to sit beside the text (over
// a quarter of the note) goes underneath; material_ui then keeps 16 px beside the text, where the
// SDK's Material kept 40% of the note's width. The rest is kept here, so the text wraps where it
// did.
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
  Duration? duration,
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
  Duration? duration,
  String? action,
  VoidCallback? onAction,
  double? width,
}) => messenger
  ?..hideCurrentSnackBar()
  ..showSnackBar(note(text, duration: duration, action: action, onAction: onAction, width: width));

class _Note extends StatefulWidget {
  const _Note({
    required this.serial,
    required this.stay,
    required this.text,
    required this.action,
    required this.onAction,
  });

  final int serial;
  final Duration stay;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  State<_Note> createState() => _NoteState();
}

class _NoteState extends State<_Note> {
  Timer? timer;
  bool pointed = false, focused = false, gone = false, waited = false;

  @override
  void initState() {
    super.initState();
    _latest.addListener(onNewer);
    run();
  }

  // Its time runs while nothing is on it. Once something has been, it has half its time again
  // after that leaves, two seconds at least.
  void run() {
    timer?.cancel();
    if (pointed || focused) {
      waited = true;
      return;
    }
    final half = widget.stay ~/ 2;
    final again = half < const Duration(seconds: 2) ? const Duration(seconds: 2) : half;
    timer = Timer(waited ? again : widget.stay, () => hide(SnackBarClosedReason.timeout));
  }

  // Outside a frame's build: hiding it changes the Scaffold.
  void onNewer() {
    if (_latest.value == widget.serial) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      scheduleMicrotask(hide);
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) => hide());
    }
  }

  void hide([SnackBarClosedReason reason = SnackBarClosedReason.hide]) {
    if (!mounted || gone) return;
    // A screen reader's user gets the time they need for a note with something to do.
    if (reason == SnackBarClosedReason.timeout &&
        widget.action != null &&
        MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    gone = true;
    timer?.cancel();
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar(reason: reason);
  }

  @override
  void dispose() {
    _latest.removeListener(onNewer);
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final action = widget.action;
    final words = Text(widget.text, style: _textStyle);
    return MouseRegion(
      onEnter: (_) {
        pointed = true;
        run();
      },
      onExit: (_) {
        pointed = false;
        run();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (on) {
          focused = on;
          run();
        },
        child: Padding(
          padding: action == null ? _padding : _padding.copyWith(right: Space.s2),
          child: action == null
              ? words
              : Row(
                  children: [
                    Expanded(child: words),
                    const SizedBox(width: Space.s2),
                    Tap(
                      label: action,
                      onTap: () {
                        hide(SnackBarClosedReason.action);
                        widget.onAction?.call();
                      },
                      // A finger's or a remote's whole target (48 on a TV), not just its word.
                      builder: (_, hover) => Container(
                        constraints: BoxConstraints(minHeight: controlHeight),
                        alignment: Alignment.center,
                        padding: _actionPadding,
                        decoration: BoxDecoration(
                          color: hover ? Tone.controlHover : const Color(0x00000000),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(action, style: _actionStyle),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
