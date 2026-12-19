// Titles the service says have no source now (server/src/hidden.js): the source check's latest
// results and the admin's "Hide (no source)", less the admin's "Show anyway". They behave exactly
// as the catalogue's own `unplayable` page does (Title.noSource): left out wherever titles are
// offered, kept in My list, Continue watching, history and downloads, with Play saying "No source
// right now". The list comes without waiting for the next daily catalogue: fetched at the start
// (once signed in), when the live stream says it changed (player/together.dart), on coming back
// to the app, and every 6 hours. The last one is kept on this device (hidden.json, beside the
// catalogue), so it holds offline.
//
// A title newly hidden while it's on screen (it came into view in the last few minutes,
// data/source_checks.dart) isn't taken out from under the person: it's [held] until the page's
// next rebuild ([settle]: a new page, or the search changing), and then goes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../access/access_client.dart' show Answer;
import 'save_later.dart';
import 'source_checks.dart';

// Asks the service for the list, with these headers (If-None-Match).
typedef HiddenFetch = Future<Answer> Function(Map<String, String> headers);

class HiddenTitles extends ChangeNotifier {
  HiddenTitles();

  // The one the app uses: Title.noSource and the catalogue read it.
  static final shared = HiddenTitles();

  static const every = Duration(hours: 6);

  // Hidden, and shown anyway, as the service last said (less those [held]).
  Set<String> slugs = const {};
  // Newly hidden while on screen: hidden at the next [settle].
  Set<String> held = const {};
  // Whether a title is on screen now. Tests set their own.
  bool Function(String slug) onScreen = SourceChecks.shared.onScreen;
  Set<String> shown = const {};
  // The service read the source check's results: [slugs] stand in for the catalogue's page.
  bool checked = false;
  // Null until the service has said anything: then the catalogue's page alone counts.
  String? version;
  // Goes up with each change, so what's worked out from the list is worked out again.
  int generation = 0;
  // The titles whose say changed with the last change, so what's offered is picked again for
  // those alone (Library.refilter); null when any title's may have (the first list, or the check
  // starting or stopping counting).
  Set<String>? changedSlugs;

  File? _file;
  // Written a moment after a new list, away from the screen's thread (save_later.dart).
  late final _saver = SaveLater(
    null,
    () => {
      'version': version,
      'slugs': {...slugs, ...held}.toList(),
      'shown': shown.toList(),
      'checked': checked,
    },
    size: () => slugs.length + held.length + shown.length,
  );
  HiddenFetch? _fetch;
  Timer? _timer;
  Future<void>? _fetching;
  bool _again = false;

  bool get known => version != null;

  // Whether [slug] has no source, given whether the catalogue's own page says so ([marked]).
  bool decide(String slug, bool marked) {
    if (version == null) return marked;
    if (shown.contains(slug)) return false;
    if (slugs.contains(slug)) return true;
    return !checked && marked;
  }

  // The list kept on this device, read once at the start.
  void open(File file) {
    if (_file != null) return;
    _file = file;
    _saver.file = file;
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map<String, dynamic>) _take(saved);
    } on Object {
      // None kept yet: the catalogue's page alone, until the service says.
    }
  }

  // Takes in a list as the service sends it: null when it's the one already here, or not one;
  // otherwise whether what's hidden now changed (not when all that's new is [held]).
  bool? _take(Map<String, dynamic> m) {
    final v = m['version'];
    if (v is! String || v.isEmpty || v == version) return null;
    final hidden = m['slugs'], anyway = m['shown'];
    if (hidden is! List) return null;
    final all = {...hidden.whereType<String>()};
    final nowShown = {...(anyway is List ? anyway : const []).whereType<String>()};
    final nowChecked = m['checked'] == true;
    // Newly hidden and on screen: held (never at the start, when nothing is on screen yet).
    final hold = {
      ...held.intersection(all),
      if (version != null)
        for (final slug in all.difference(slugs))
          if (onScreen(slug) && !nowShown.contains(slug)) slug,
    };
    final next = all.difference(hold);
    final changed = !setEquals(next, slugs) || !setEquals(nowShown, shown) || nowChecked != checked;
    changedSlugs = version == null || nowChecked != checked
        ? null
        : {
            ...next.difference(slugs),
            ...slugs.difference(next),
            ...nowShown.difference(shown),
            ...shown.difference(nowShown),
          };
    slugs = next;
    held = hold;
    shown = nowShown;
    checked = nowChecked;
    version = v;
    if (changed) generation++;
    return changed;
  }

  // A list from the service, used now (all but what's [held]) and kept whole.
  @visibleForTesting
  bool use(Map<String, dynamic> m) {
    final changed = _take(m);
    if (changed == null) return false;
    _saver.soon();
    if (changed) notifyListeners();
    return true;
  }

  // The page is being built afresh (a new page, or the search changed): titles held back while
  // they were on screen are hidden now.
  void settle() {
    if (held.isEmpty) return;
    changedSlugs = held;
    slugs = {...slugs, ...held};
    held = const {};
    generation++;
    notifyListeners();
  }

  // Once signed in: fetched now and every 6 hours from now on.
  void begin(HiddenFetch fetch) {
    _fetch = fetch;
    _timer ??= Timer.periodic(every, (_) => unawaited(refresh()));
    unawaited(refresh());
  }

  // Signed out, or refused: nothing more is asked until [begin] again. What's known stays.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _fetch = null;
  }

  // The live stream's word of the version now: fetched if it isn't the one here.
  void heard(String? latest) {
    if (latest == null || latest.isEmpty || latest == version) return;
    unawaited(refresh());
  }

  // Asks the service, sending the version here so an unchanged list costs nothing. One ask at a
  // time; asked again while one is under way, it asks once more after. A service from before the
  // list (404), or none reached, leaves things as they are.
  Future<void> refresh() {
    final fetch = _fetch;
    if (fetch == null) return Future.value();
    if (_fetching != null) {
      _again = true;
      return _fetching!;
    }
    return _fetching = () async {
      try {
        do {
          _again = false;
          final known = version;
          final answer = await fetch({if (known != null) 'if-none-match': '"$known"'});
          if (answer.ok) use(answer.data);
        } while (_again);
      } on Object {
        // Tried again at the next chance.
      } finally {
        _fetching = null;
      }
    }();
  }

  // For tests: back to nothing heard.
  @visibleForTesting
  void reset() {
    _timer?.cancel();
    _timer = null;
    _fetch = null;
    _file = null;
    _saver
      ..drop()
      ..file = null;
    slugs = const {};
    held = const {};
    shown = const {};
    checked = false;
    version = null;
    changedSlugs = null;
    onScreen = SourceChecks.shared.onScreen;
    generation++;
  }
}
