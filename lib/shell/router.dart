// The site's addresses, kept so Watcher's links and history work the same way.
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext, InheritedWidget;

// The top-level places. History never retraces the way the viewer came: Back from the player
// goes to where Play was pressed, from a page to the place it was opened from, from a place to
// Home, and from Home out of the app. Films watched and pages passed on the way aren't stepped
// through again.
const sections = {'/movies', '/series', '/anime', '/all', '/list', '/downloads', '/settings'};

// The app's router, for a widget deep in a page that goes somewhere (a poster's options).
class RouterScope extends InheritedWidget {
  const RouterScope({super.key, required this.router, required super.child});

  final AppRouter router;

  static AppRouter? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RouterScope>()?.router;

  @override
  bool updateShouldNotify(RouterScope old) => old.router != router;
}

class AppRouter extends ChangeNotifier {
  final List<Uri> _entries = [Uri.parse('/')];
  int _at = 0;

  Uri get here => _entries[_at];
  String get path => here.path;
  bool get canGoBack => _at > 0;
  bool get canGoForward => _at < _entries.length - 1;
  // True when the last move refined the same page, which keeps the scroll position.
  bool refined = false;
  // Turns an address into the one to show instead, as a phone does with /movies and the like.
  Uri Function(Uri)? rewrite;

  // The top-level place this page belongs to: itself, or the one it was opened from, or Home.
  // A phone lights that place's tab.
  String get place {
    for (var i = _at; i >= 0; i--) {
      final p = _entries[i].path;
      if (p == '/' || sections.contains(p)) return p;
    }
    return '/';
  }

  void go(String to, {bool replace = false}) {
    final asked = Uri.parse(to);
    final uri = rewrite?.call(asked) ?? asked;
    if (uri == here) return;
    refined = replace;
    if (replace) {
      _entries[_at] = uri;
    } else if (uri.path == path && sections.contains(path)) {
      // A list narrowed to a genre, or opened in full, steps back to the list it came from.
      _entries
        ..removeRange(_at + 1, _entries.length)
        ..add(uri);
      _at++;
    } else {
      final from = here;
      final place = uri.path == '/' || sections.contains(uri.path)
          ? null
          : _entries.take(_at + 1).where((e) => sections.contains(e.path)).lastOrNull;
      final player = uri.path.startsWith('/watch/');
      _entries
        ..clear()
        ..add(Uri.parse('/'))
        ..addAll([?place])
        ..addAll([
          if (player && from.path != '/' && from != place && !from.path.startsWith('/watch/')) from,
        ]);
      if (uri.path != '/') _entries.add(uri);
      _at = _entries.length - 1;
    }
    notifyListeners();
  }

  void back() {
    if (!canGoBack) return;
    refined = false;
    // A player left is forgotten, so neither Back nor Forward opens it again.
    if (path.startsWith('/watch/')) _entries.removeRange(_at, _entries.length);
    _at--;
    notifyListeners();
  }

  // Out of the player to wherever Play was pressed: its title, Downloads, or Home's featured
  // title. Only a player with nothing before it goes to its title instead. Either way the
  // player isn't in the history afterwards.
  void leavePlayer(String title) {
    if (_at > 0) return back();
    refined = false;
    _entries
      ..removeRange(_at, _entries.length)
      ..add(Uri.parse(title));
    notifyListeners();
  }

  void forward() {
    if (!canGoForward) return;
    refined = false;
    _at++;
    notifyListeners();
  }
}
