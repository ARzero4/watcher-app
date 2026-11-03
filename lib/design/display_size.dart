// How big Watcher draws everything, as a phone's own Display size setting does: one factor that
// every size follows, type, spacing, buttons, bars and posters alike. A phone has a recommended
// size worked out from its screen's short side, since the design's sizes were set for a
// computer; tablets and computers keep 100%. A choice made in Settings is kept on this device
// only, and it multiplies with the system's text size rather than replacing it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../data/safe_write.dart';

// The steps Settings offers, each a tenth apart, around the recommended size.
const displaySteps = {-1: 'Smaller', 0: 'Recommended', 1: 'Larger', 2: 'Largest'};

class DisplaySize extends ChangeNotifier {
  File? _file;
  int _step = 0;
  // Whether this is a phone, whose recommended size is worked out from its screen.
  bool phone = false;
  // The screen's short side, unscaled, as last drawn.
  double _short = 0;

  int get step => _step;

  // A small phone (360 points across) a step tighter than a bigger one (412 and up); a tablet
  // or a computer as designed.
  double get recommended => !phone || _short >= 600
      ? 1
      : _short < 380
      ? 0.85
      : 0.9;

  double factorFor(int step) => recommended + step * 0.1;

  double get factor => factorFor(_step);

  Future<void> load(File file) async {
    _file = file;
    try {
      final saved = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final step = saved['step'];
      if (step is int && displaySteps.containsKey(step)) _step = step;
    } on Object {
      // Nothing saved yet, or unreadable: the recommended size.
    }
  }

  void choose(int step) {
    if (step == _step || !displaySteps.containsKey(step)) return;
    _step = step;
    notifyListeners();
    final file = _file;
    if (file != null) writeSafely(file, jsonEncode({'step': step}));
  }

  void _measure(Size screen) => _short = screen.shortestSide;
}

final displaySize = DisplaySize();

// The factor in use now, for sizes worked out away from a build, such as the least a tap target
// may be.
double get displayScale => displaySize.factor;

// Draws the app at the chosen size: it lays out on a screen 1/factor as big, then scales the
// whole of it to fit, so every page, menu and sheet follows. Taps land where they're drawn.
class DisplayScaled extends StatelessWidget {
  const DisplayScaled({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: displaySize,
    builder: (context, _) {
      final media = MediaQuery.of(context);
      displaySize._measure(media.size);
      final k = displaySize.factor;
      final logical = media.size / k;
      // The same shape at every size, so a change redraws in place rather than starting the
      // app's pages over.
      return FittedBox(
        fit: BoxFit.fill,
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: logical,
          child: MediaQuery(
            data: media.copyWith(
              size: logical,
              devicePixelRatio: media.devicePixelRatio * k,
              padding: media.padding / k,
              viewPadding: media.viewPadding / k,
              viewInsets: media.viewInsets / k,
              systemGestureInsets: media.systemGestureInsets / k,
            ),
            child: child,
          ),
        ),
      );
    },
  );
}
