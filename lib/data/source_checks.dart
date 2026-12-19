// Asks the service to check titles for a source as they're about to be shown (POST
// /v1/sources/check, server/src/sources.js), so a title is hidden (data/hidden.dart) when its
// add-ons have nothing, and comes back when they do, without a daily check of every title.
//
// What asks: a title coming into view ([seen]: Home's shelves and conveyor, search, Browse and
// the kinds' grids, person and franchise pages, More like this, the hero), and a hidden title a
// shelf, search or list would have offered ([hiddenNear]), a few at a time, so one that has
// gained a source comes back. Slugs are collected for [gather] and sent at most [most] at once,
// never more often than one ask each [gap] nor more than [perWindow] in [window]; a 429 waits
// out its Retry-After (or [busyWait]). A service from before this (404) isn't asked again for
// [goneFor], however often the app comes back to the front.
//
// Only titles whose result is unknown or old: the service says when each was checked, kept here
// (sources.json beside the catalogue), and a title isn't asked about again until its result is
// [fresh] old (14 days with a source, 3 with none, as the service rechecks), a title not to be
// checked (not out yet) for 3 days, and one being checked or unknown for an hour.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../access/access_client.dart' show Answer;
import 'save_later.dart';

// Sends the slugs to the service.
typedef SourceAsk = Future<Answer> Function(List<String> slugs);

class SourceChecks {
  SourceChecks({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static final shared = SourceChecks();

  static const gather = Duration(seconds: 1);
  static const most = 50;
  static const gap = Duration(seconds: 3);
  static const window = Duration(minutes: 10);
  static const perWindow = 20;
  static const busyWait = Duration(minutes: 5);
  static const fresh = (withSource: Duration(days: 14), without: Duration(days: 3));
  static const skipFor = Duration(days: 3);
  static const waitFor = Duration(hours: 1);
  // Hidden titles one list may add to an ask.
  static const hiddenEach = 10;
  // How long a title counts as on screen once it came into view ([onScreen]).
  static const onScreenFor = Duration(minutes: 10);
  // How long a service that answered 404 is left alone.
  static const goneFor = Duration(hours: 6);
  static const _kept = 20000;
  // A title's slug as the service takes it: not a franchise folder's.
  static final _slug = RegExp(r'^[a-z0-9][a-z0-9-]{0,150}$');

  final DateTime Function() _clock;
  File? _file;
  SourceAsk? _ask;
  // Until when the service is left alone, after a 404.
  DateTime? _goneUntil;
  bool get _gone {
    final until = _goneUntil;
    if (until == null) return false;
    if (_clock().isBefore(until)) return true;
    _goneUntil = null;
    return false;
  }

  // What the service said of each title: [ok (1, 0, or 2: not one to check), when, in seconds].
  final _known = <String, List<int>>{};
  // Asked about and not answered with a result (queued or unknown): not asked again until then.
  final _waiting = <String, DateTime>{};
  // Titles that came into view, and when: [onScreen].
  final _seenAt = <String, DateTime>{};
  final _shown = <String>{};
  final _hidden = <String>{};
  final _sent = <DateTime>[];
  Timer? _timer;
  DateTime _notBefore = DateTime(2000);
  bool _sending = false;
  // Written half a minute after the last result came, and as the app goes to the background
  // (save_later.dart): shelves bring titles in all the time, and the file is large.
  late final _saver = SaveLater(
    null,
    _toSave,
    wait: const Duration(seconds: 30),
    size: () => _known.length,
  );

  // The results kept on this device, read once at the start.
  void open(File file) {
    if (_file != null) return;
    _file = file;
    _saver.file = file;
    try {
      final saved = jsonDecode(file.readAsStringSync());
      if (saved is Map<String, dynamic>) {
        for (final e in saved.entries) {
          final v = e.value;
          if (v is List && v.length == 2 && v[0] is int && v[1] is int) {
            _known[e.key] = [v[0] as int, v[1] as int];
          }
        }
      }
    } on Object {
      // Nothing kept yet.
    }
  }

  // Once signed in, and again on each return to the app: what came into view before is asked
  // about now.
  void begin(SourceAsk ask) {
    _ask = ask;
    if (_shown.isNotEmpty || _hidden.isNotEmpty) _soon();
  }

  // Signed out, or refused: nothing is asked until [begin] again. What came into view stays.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _ask = null;
  }

  // Whether [slug] came into view in the last [onScreenFor]: a check that hides it then waits for
  // the list's next rebuild (data/hidden.dart).
  bool onScreen(String slug) {
    final at = _seenAt[slug];
    return at != null && _clock().difference(at) < onScreenFor;
  }

  // A title about to be shown.
  void seen(String slug) {
    if (_gone || !_slug.hasMatch(slug)) return;
    final now = _clock();
    final last = _seenAt[slug];
    // Built again and again while it's in view: taken once a minute at most.
    if (last != null && now.difference(last) < const Duration(minutes: 1)) return;
    // Moved to the newest end, so the oldest seen is the one let go.
    _seenAt
      ..remove(slug)
      ..[slug] = now;
    if (_seenAt.length > 2000) _seenAt.remove(_seenAt.keys.first);
    if (!due(slug)) return;
    // Scrolled past faster than it's asked: the newest go first, the oldest are let go.
    if (_shown.length >= 500) _shown.remove(_shown.first);
    _shown.add(slug);
    _soon();
  }

  // Titles a list would have offered, but hidden for having no source: the first few that are
  // due are asked about, so one that has gained a source comes back.
  void hiddenNear(Iterable<String> slugs) {
    if (_gone) return;
    var added = 0;
    for (final slug in slugs) {
      if (added >= hiddenEach || _hidden.length >= most) break;
      if (!_slug.hasMatch(slug) || _shown.contains(slug) || _hidden.contains(slug)) continue;
      if (!due(slug)) continue;
      _hidden.add(slug);
      added++;
    }
    if (added > 0) _soon();
  }

  // Whether the service should be asked about [slug] now.
  bool due(String slug) {
    final now = _clock();
    final waiting = _waiting[slug];
    if (waiting != null) {
      if (now.isBefore(waiting)) return false;
      _waiting.remove(slug);
    }
    final known = _known[slug];
    if (known == null) return true;
    final at = DateTime.fromMillisecondsSinceEpoch(known[1] * 1000);
    final good = switch (known[0]) {
      1 => fresh.withSource,
      0 => fresh.without,
      _ => skipFor,
    };
    return now.difference(at) >= good;
  }

  // Tests send by hand.
  @visibleForTesting
  bool timers = true;
  // What's waiting to be sent: titles shown, and hidden ones near them.
  @visibleForTesting
  (Set<String>, Set<String>) get pending => (_shown, _hidden);

  void _soon() {
    if (_ask == null || !timers || (_timer?.isActive ?? false)) return;
    final now = _clock();
    var wait = gather;
    final until = _notBefore.difference(now);
    if (until > wait) wait = until;
    _timer = Timer(wait, () => unawaited(send()));
  }

  // Sends what's waiting (the shown first), within the limits; what's left goes next time.
  @visibleForTesting
  Future<void> send() async {
    final ask = _ask;
    if (ask == null || _gone || _sending) return;
    final now = _clock();
    _sent.removeWhere((t) => now.difference(t) >= window);
    // As many as [perWindow] in the last [window]: the next once the oldest of them is out of it.
    if (_sent.length >= perWindow) {
      final free = _sent.first.add(window);
      if (free.isAfter(_notBefore)) _notBefore = free;
    }
    if (now.isBefore(_notBefore)) {
      if (_shown.isNotEmpty || _hidden.isNotEmpty) _soon();
      return;
    }
    final slugs = <String>[..._shown.take(most)];
    for (final s in _hidden) {
      if (slugs.length >= most) break;
      if (!slugs.contains(s)) slugs.add(s);
    }
    if (slugs.isEmpty) return;
    _shown.removeAll(slugs);
    _hidden.removeAll(slugs);
    _sent.add(now);
    _notBefore = now.add(gap);
    _sending = true;
    try {
      // Not asked again until it's answered, or for the hour if it isn't.
      for (final s in slugs) {
        _waiting[s] = now.add(waitFor);
      }
      final answer = await ask(slugs);
      if (answer.http == 404) {
        _goneUntil = _clock().add(goneFor);
      } else if (answer.http == 429) {
        _notBefore = _clock().add(busyWait);
      } else if (answer.ok) {
        _take(answer.data['titles']);
      } else {
        // Not reached: these may be asked about again shortly.
        for (final s in slugs) {
          _waiting[s] = _clock().add(const Duration(minutes: 1));
        }
      }
    } on Object {
      for (final s in slugs) {
        _waiting.remove(s);
      }
    } finally {
      _sending = false;
    }
    if (_shown.isNotEmpty || _hidden.isNotEmpty) _soon();
  }

  // What the service said of some titles, as [send] takes it.
  @visibleForTesting
  void take(Object? titles) => _take(titles);

  void _take(Object? titles) {
    if (titles is! Map) return;
    final now = _clock();
    var changed = false;
    for (final e in titles.entries) {
      final slug = e.key, r = e.value;
      if (slug is! String || r is! Map) continue;
      final ok = r['ok'], at = DateTime.tryParse('${r['at']}');
      if (r['skip'] == true) {
        _known[slug] = [2, now.millisecondsSinceEpoch ~/ 1000];
        _waiting.remove(slug);
        changed = true;
      } else if (ok is bool && at != null && r['queued'] != true) {
        _known[slug] = [ok ? 1 : 0, at.millisecondsSinceEpoch ~/ 1000];
        _waiting.remove(slug);
        changed = true;
      } else if (ok is bool && at != null) {
        // Old, and being checked again: kept, and not asked again for the hour.
        _known[slug] = [ok ? 1 : 0, at.millisecondsSinceEpoch ~/ 1000];
        changed = true;
      }
    }
    if (changed) _saver.soon();
  }

  // What's kept on the device: the newest [_kept], as a copy taken now, so the text can be made
  // away from the screen's thread.
  Map<String, List<int>> _toSave() {
    if (_known.length > _kept) {
      final oldest = _known.entries.toList()..sort((a, b) => a.value[1].compareTo(b.value[1]));
      for (final e in oldest.take(_known.length - _kept)) {
        _known.remove(e.key);
      }
    }
    return {
      for (final e in _known.entries) e.key: [...e.value],
    };
  }

  // Written now, on this thread.
  @visibleForTesting
  void save() {
    _saver
      ..soon()
      ..flushNow();
  }

  // Anything waiting, written now away from the screen's thread: done once it's on the disk.
  Future<void> flush() => _saver.flush();

  // For tests: back to nothing known or asked.
  @visibleForTesting
  void reset() {
    _timer?.cancel();
    _saver
      ..drop()
      ..file = null;
    _timer = null;
    _ask = null;
    _file = null;
    _goneUntil = null;
    _sending = false;
    _known.clear();
    _waiting.clear();
    _seenAt.clear();
    _shown.clear();
    _hidden.clear();
    _sent.clear();
    _notBefore = DateTime(2000);
    timers = true;
  }
}
