// A mouse wheel's notch glides the page to where it would have jumped, in a short ease, rather
// than jumping there: the same distance a notch, and notches that follow add to where the page
// is going, so quick turns never fall behind. On Windows and Linux, whose wheels move by whole
// notches; a Mac smooths its own. Not when less motion is asked for, and not for fine steps
// (a high-resolution wheel or a touchpad sending wheel steps), which move the page as they come.
// A touchpad's pan doesn't come this way at all.
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

// How long a notch takes to arrive.
const wheelGlide = Duration(milliseconds: 110);

// Less than this is a fine step, moved at once. A notch on Windows is 100 at the usual 3 lines,
// 33 at one line; on Linux about 53.
const _fineStep = 30.0;

// Whether wheel steps glide; tests set it.
bool smoothWheel = Platform.isWindows || Platform.isLinux;

class SmoothWheelController extends ScrollController {
  SmoothWheelController({super.keepScrollOffset, super.debugLabel});

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _WheelPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _WheelPosition extends ScrollPositionWithSingleContext {
  _WheelPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  // Where the glide under way is going, and the glide itself: anything else that moves the page
  // (a drag, a jump, keeping a focused item in view) ends it, and the next notch starts afresh.
  double _target = 0;
  ScrollActivity? _glide;

  bool get _calm {
    final page = context.notificationContext;
    final asked = page == null ? null : MediaQuery.maybeDisableAnimationsOf(page);
    return asked ??
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
  }

  @override
  void pointerScroll(double delta) {
    if (!smoothWheel || delta.abs() < _fineStep || _calm) {
      _glide = null;
      super.pointerScroll(delta);
      return;
    }
    final from = identical(activity, _glide) ? _target : pixels;
    final to = (from + delta).clamp(minScrollExtent, maxScrollExtent);
    if (to == from) return;
    _target = to;
    animateTo(to, duration: wheelGlide, curve: Curves.easeOutCubic);
    _glide = activity;
    updateUserScrollDirection(delta > 0 ? ScrollDirection.reverse : ScrollDirection.forward);
  }
}
