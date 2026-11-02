// The site's addresses, kept so Watcher's links and history work the same way.
import 'package:flutter/foundation.dart';

class AppRouter extends ChangeNotifier {
  final List<Uri> _entries = [Uri.parse('/')];
  int _at = 0;

  Uri get here => _entries[_at];
  String get path => here.path;
  bool get canGoBack => _at > 0;
  bool get canGoForward => _at < _entries.length - 1;
  // True when the last move refined the same page, which keeps the scroll position.
  bool refined = false;

  void go(String to, {bool replace = false}) {
    final uri = Uri.parse(to);
    if (uri == here) return;
    refined = replace;
    if (replace) {
      _entries[_at] = uri;
    } else {
      _entries
        ..removeRange(_at + 1, _entries.length)
        ..add(uri);
      _at++;
    }
    notifyListeners();
  }

  void back() {
    if (!canGoBack) return;
    refined = false;
    _at--;
    notifyListeners();
  }

  void forward() {
    if (!canGoForward) return;
    refined = false;
    _at++;
    notifyListeners();
  }
}
