// The site's addresses, kept so Watcher's links and history work the same way.
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show BuildContext, InheritedWidget;

// The top-level places. Back from the player goes to where Play was pressed, from a page to the
// page it was opened from (Coming soon, a franchise, the title before), back to the place the
// way started from, then Home, and from Home out of the app. The way between places isn't kept,
// films watched aren't stepped through again, and a page opened a second time cuts the way back
// to it.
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

// How many pages back the way is kept.
const _trailMost = 10;

class AppRouter extends ChangeNotifier {
  final List<Uri> _entries = [Uri.parse('/')];
  int _at = 0;

  Uri get here => _entries[_at];
  String get path => here.path;
  bool get canGoBack => _at > 0;
  bool get canGoForward => _at < _entries.length - 1;
  // The page just stepped back from, while Forward would open it again: Settings puts the focus
  // back on the row that opened it.
  Uri? get ahead => canGoForward ? _entries[_at + 1] : null;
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
      // Settings' own pages (Watching, Account and the rest) belong to it.
      if (p.startsWith('/settings/')) return '/settings';
      // Coming soon is opened from My list, and belongs to it.
      if (p == '/coming') return '/list';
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
      final kept = _entries.take(_at + 1).toList();
      final isPlace = uri.path == '/' || sections.contains(uri.path);
      // One of Settings' own pages sits on Settings, however it was reached, so Back goes there.
      final inSettings = uri.path.startsWith('/settings/');
      final placeAt = kept.lastIndexWhere((e) => sections.contains(e.path));
      final place = inSettings
          ? Uri.parse('/settings')
          : isPlace || placeAt < 0
          ? null
          : kept[placeAt];
      // The pages opened since that place, players left out.
      var trail = isPlace || inSettings
          ? <Uri>[]
          : [
              for (final e in kept.skip(placeAt + 1))
                if (e.path != '/' && !e.path.startsWith('/watch/')) e,
            ];
      final again = trail.indexWhere((e) => e.path == uri.path);
      if (again >= 0) trail = trail.sublist(0, again);
      if (trail.length > _trailMost) trail = trail.sublist(trail.length - _trailMost);
      _entries
        ..clear()
        ..add(Uri.parse('/'))
        ..addAll([?place, ...trail]);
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
