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
  static void press(AppRouter router, {required void Function() leave}) {
    if (closeOne()) return;
    if (router.canGoBack) return router.back();
    if (router.path != '/') return router.go('/', replace: true);
    leave();
  }
}
