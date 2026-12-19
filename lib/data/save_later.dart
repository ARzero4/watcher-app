// A file saved often (ui.json, sources.json, hidden.json and the like), written a moment after
// the last change rather than at each one, and away from the screen's thread: the text is made
// from a copy of what's kept (in a thread of its own when it's large), then written beside the
// old file and swapped in (safe_write.dart), so a crash still can't leave half a file. Whatever is
// waiting is written at once as the app goes to the background or closes ([flushAll]), and before
// an account's files are put aside ([flushAllNow]).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'safe_write.dart';

class SaveLater {
  // [snapshot]: a copy of what's to be saved, taken as the write starts, made of maps, lists,
  // strings and numbers only. [wait]: how long after the last change it's written. [large]: from
  // how many entries the text is made in a thread of its own ([size] counts them). [restart]:
  // each change starts the wait again; without, a file changed every moment (the downloads list
  // as films download) is still written once each [wait].
  SaveLater(
    this.file,
    this.snapshot, {
    this.wait = const Duration(seconds: 1),
    this.size,
    this.large = 2000,
    this.restart = true,
  }) {
    _addTo(this);
  }

  File? file;
  final Object? Function() snapshot;
  final Duration wait;
  final int Function()? size;
  final int large;
  final bool restart;

  Timer? _timer;
  // A write that failed (a full disk, a file another program holds) is tried again by itself, a
  // little later each time up to a minute, so a change isn't left only in memory while nothing
  // else changes.
  Duration _failWait = _firstFailWait;
  static const _firstFailWait = Duration(seconds: 2), _mostFailWait = Duration(minutes: 1);
  bool _dirty = false;
  Future<void>? _writing;
  // Goes up with each write begun and each one made directly: a write overtaken by a newer one
  // isn't swapped in over it.
  int _turn = 0;

  // Every one made, so all can be written as the app goes. Weak, so one no longer used goes.
  static final _all = <WeakReference<SaveLater>>[];
  static void _addTo(SaveLater s) => _all.add(WeakReference(s));

  // Tests and the closing step wait on these.
  bool get pending => _dirty || _writing != null;

  // Whether saving waits: tests of other things write at once, so their folders can be cleared
  // straight after and no timer is left running (as Store does).
  @visibleForTesting
  static bool later = !Platform.environment.containsKey('FLUTTER_TEST');

  // Something changed: written [wait] after the last change.
  void soon() {
    if (file == null) return;
    _dirty = true;
    if (!later) return flushNow();
    if (!restart && (_timer?.isActive ?? false)) return;
    _timer?.cancel();
    _timer = Timer(wait, () => unawaited(flush()));
  }

  void _failed() {
    _dirty = true;
    if (file == null || (_timer?.isActive ?? false)) return;
    final at = _failWait;
    final grow = at * 2;
    _failWait = grow > _mostFailWait ? _mostFailWait : grow;
    _timer = Timer(at, () => unawaited(flush()));
  }

  void _written() => _failWait = _firstFailWait;

  // Written now (away from the screen's thread), and done once it's on the disk.
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    // One write at a time; a change made meanwhile is written after it.
    while (_writing != null) {
      await _writing;
    }
    final f = file;
    if (!_dirty || f == null) return;
    _dirty = false;
    final turn = ++_turn;
    final done = Completer<void>();
    _writing = done.future;
    try {
      final data = snapshot();
      final text = (size?.call() ?? 0) >= large
          ? await Isolate.run(_encoder(data))
          : jsonEncode(data);
      // Written directly meanwhile (flushNow) or let go: that one stands.
      bool still() => turn == _turn && identical(file, f);
      var failed = false;
      if (still()) {
        failed = !await writeSafelyAsync(f, text, aside: '.saving', still: still);
      }
      if (failed) {
        _dirty = true;
      } else {
        _written();
      }
    } on Object {
      _dirty = true;
    } finally {
      _writing = null;
      done.complete();
    }
    // Tried again a while on (and at the next change).
    if (_dirty && !(_timer?.isActive ?? false)) _failed();
  }

  // Written now, on this thread: for the moment an account's files are moved, and the window
  // closing, when there's no waiting for a write away from it.
  void flushNow() {
    _timer?.cancel();
    _timer = null;
    final f = file;
    // Written also while a write away from here is still under way (encoding, or not yet
    // renamed in): the app may be gone before it lands.
    if ((!_dirty && _writing == null) || f == null) return;
    _dirty = false;
    // Any write under way isn't swapped in over this one.
    _turn++;
    try {
      if (writeSafely(f, jsonEncode(snapshot()))) return _written();
    } on Object {
      // Tried again below.
    }
    if (later) {
      _failed();
    } else {
      _dirty = true;
    }
  }

  // What's waiting isn't written: the file now holds another account's, or it's read again.
  void drop() {
    _timer?.cancel();
    _timer = null;
    _dirty = false;
    _turn++;
  }

  // Every file waiting to be written, written: as the app goes to the background or closes.
  static Future<void> flushAll() async {
    _all.removeWhere((r) => r.target == null);
    await Future.wait([
      for (final r in [..._all])
        if (r.target case final s?) s.flush(),
    ]);
  }

  static void flushAllNow() {
    _all.removeWhere((r) => r.target == null);
    for (final r in [..._all]) {
      r.target?.flushNow();
    }
  }

  @visibleForTesting
  static int get count => _all.length;
}

// Made outside the class, so all the thread is sent is [data] itself.
String Function() _encoder(Object? data) =>
    () => jsonEncode(data);
