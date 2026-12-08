// Android's back button and gesture. Whatever is open on the page closes first (the newest
// first), then the app goes back through its own history, and only Home leaves the app. Menus
// and dialogs that are routes close by themselves before any of this is asked.
import '../shell/router.dart';

abstract final class BackSteps {
  static final _steps = <bool Function()>[];

  // `step` returns true if it closed something.
  static void add(bool Function() step) => _steps.add(step);

  static void remove(bool Function() step) => _steps.remove(step);

  static bool closeOne() {
    for (final step in _steps.reversed.toList()) {
      if (step()) return true;
    }
    return false;
  }

  // One press of back. `leave` closes the app.
  static void press(AppRouter router, {required void Function() leave}) =>
      back(router, leave: leave);

  // The same for any Back, such as a controller's B: with no [leave] (a computer, where Back
  // never closes Watcher), Home stays. Returns whether it went anywhere.
  static bool back(AppRouter router, {void Function()? leave}) {
    if (closeOne()) return true;
    if (router.canGoBack) {
      router.back();
    } else if (router.path != '/') {
      router.go('/', replace: true);
    } else if (leave != null) {
      leave();
    } else {
      return false;
    }
    return true;
  }
}
