// Watch together (together.dart): how a member's player keeps to the room's place. The room says
// where the film was at a moment of the service's clock, and whether it was playing; from that
// and the service's clock now, each player works out where it should be, and closes the gap
// quietly: under 0.3 s, nothing; up to 5 s, a little faster or slower (between 0.95 and 1.05,
// more for a larger gap) until it's caught up, unheard and unseen; over 5 s, a jump, to where the
// room will be once this copy has loaded there. At most two such jumps in 30 s: a copy that can't
// keep up after that is Behind, nudged only, until the viewer asks to catch up. Playing and
// pausing themselves aren't decided here: they follow each change the room makes, once, so a film
// paused here by itself (a sleep timer, the headphones taken out) isn't started again behind the
// viewer's back.
import 'dart:math' as math;

// Where the room's film is at [serverNow], in seconds: where it was at [at] (both the service's
// clock, in milliseconds), moved on while it plays.
double roomPlace({
  required bool playing,
  required double position,
  required int at,
  required int serverNow,
}) => playing ? position + (serverNow - at).clamp(0, 1 << 40) / 1000 : position;

// Gaps, in seconds: under [nearGap] left alone; to [farGap] nudged; past it, jumped.
const nearGap = 0.3;
const farGap = 5.0;
// The most a nudge changes the speed, and the least it does.
const nudgeMost = 0.05;
const nudgeLeast = 0.02;
// A jump lands this far past where the room will be once loaded, so it isn't behind at once.
const jumpLead = 0.5;
// Where the speed can't be changed, gaps up to this are left rather than jumped.
const jumpOnlyGap = 1.0;

// What a member's player does now: the speed to play at (1 when in step), and a place to jump to
// when it's far off. [rate] is the speed it plays at now, so a nudge carries on until the gap is
// nearly closed rather than stopping at its edge. [loadTime]: how long a jump takes to play here,
// in seconds. [canNudge] false: the speed can't be changed (sound passed to a receiver, or a
// player that ignores it), so only a jump closes a gap.
({double rate, double? seekTo}) keepInStep({
  required double expected,
  required double position,
  required bool playing,
  required double rate,
  bool canNudge = true,
  double loadTime = 0,
}) {
  final drift = position - expected;
  final gap = drift.abs();
  // Paused, a place is all there is: one more than half a second off goes there.
  if (!playing) return (rate: 1, seekTo: gap > 0.5 ? expected : null);
  final target = expected + loadTime + jumpLead;
  if (!canNudge) return (rate: 1, seekTo: gap > jumpOnlyGap ? target : null);
  if (gap > farGap) return (rate: 1, seekTo: target);
  final settle = rate != 1 ? 0.1 : nearGap;
  if (gap <= settle) return (rate: 1, seekTo: null);
  return (rate: nudgeFor(drift), seekTo: null);
}

// The speed that closes [drift] (here less the room's, in seconds): ahead plays a little slower,
// behind a little faster, more for a larger gap.
double nudgeFor(double drift) {
  final by = (drift.abs() / farGap * nudgeMost).clamp(nudgeLeast, nudgeMost);
  return drift > 0 ? 1 - by : 1 + by;
}

// One member's player keeping to the room over time: [keepInStep] with the jumps counted and the
// time each takes to load measured. [now]: a steady clock in milliseconds (never the wall clock).
class RoomPace {
  RoomPace({required this.now});

  final int Function() now;

  static const window = 30 * 1000;
  static const mostJumps = 2;
  // How long a jump is taken to load before any is measured here.
  static const firstLoad = 2.0;
  // A seek not seen to arrive in this long is let go.
  static const _seekMost = 30 * 1000;

  final _jumps = <int>[];
  final _loads = <double>[];
  int? _seekAt;
  double? _seekTo;
  double rate = 1;
  // Couldn't keep up (two jumps in 30 s, or still loading when the room went on without it):
  // only nudged now, until it's caught up or the viewer asks (catchUp).
  bool behind = false;

  // A seek under way: nothing else is done until it plays.
  bool get loading => _seekAt != null;

  // How long a jump takes here to play, in seconds: the average of the last few.
  double get loadTime =>
      _loads.isEmpty ? firstLoad : _loads.reduce((a, b) => a + b) / _loads.length;

  int get jumpsLately {
    final since = now() - window;
    _jumps.removeWhere((t) => t <= since);
    return _jumps.length;
  }

  // A seek to [to] began here (the room's change, a jump, catching up): timed until it plays
  // there.
  void seeking([double? to]) {
    _seekAt = now();
    _seekTo = to;
  }

  // The room went on while this copy still loaded.
  void missedWait() => behind = true;

  // Each tick, also while the room stands still: a seek under way is timed until it plays at its
  // place. False while it's still loading.
  bool watch({required double position, required bool buffering}) {
    final at = _seekAt;
    if (at == null) return true;
    final going = now() - at < _seekMost;
    final there = _seekTo == null || (position - _seekTo!).abs() < 2;
    if (going && (buffering || !there)) return false;
    if (going) {
      _loads.add((now() - at) / 1000);
      if (_loads.length > 5) _loads.removeAt(0);
    }
    _seekAt = _seekTo = null;
    return true;
  }

  // What to do now. [buffering]: the player waits for the film.
  ({double rate, double? seekTo}) step({
    required double expected,
    required double position,
    required bool playing,
    required bool buffering,
    bool canNudge = true,
  }) {
    // Nothing else while a seek loads; the jumps counted stay counted.
    if (!watch(position: position, buffering: buffering) || buffering) {
      return (rate: rate, seekTo: null);
    }
    var s = keepInStep(
      expected: expected,
      position: position,
      playing: playing,
      rate: rate,
      canNudge: canNudge,
      loadTime: loadTime,
    );
    final drift = position - expected;
    if (s.seekTo case final to? when playing) {
      if (behind || jumpsLately >= mostJumps) {
        // No more jumps: nudged, or left for the viewer to catch up.
        behind = true;
        s = (rate: canNudge && drift.abs() > 0.1 ? nudgeFor(drift) : 1.0, seekTo: null);
      } else {
        _jumps.add(now());
        seeking(to);
      }
    } else if (s.seekTo case final to?) {
      seeking(to);
    }
    if (behind && drift.abs() <= nearGap) behind = false;
    rate = s.rate;
    return s;
  }

  // The viewer asked to catch up: straight to where the room will be once loaded, and jumps
  // counted afresh.
  double catchUp(double expected) {
    behind = false;
    _jumps.clear();
    rate = 1;
    final to = expected + loadTime + jumpLead;
    seeking(to);
    return to;
  }

  // Out of the room.
  void reset() {
    _jumps.clear();
    _seekAt = _seekTo = null;
    rate = 1;
    behind = false;
  }
}

// The service's clock against this device's. Measured from round trips (an answer carrying the
// service's time, and GET /v1/time): the service read it about halfway between asking and the
// answer, so the shortest round trips say it best: the middle of the three shortest of the last
// five minutes is taken. The live stream's events, which carry its time as they left, are used
// only until a round trip is measured. Against a steady clock (Stopwatch): setting this device's
// date and time changes nothing.
class ServerClock {
  ServerClock({int Function()? elapsed}) : _elapsed = elapsed ?? _steady();

  static int Function() _steady() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  final int Function() _elapsed;
  static const keepMs = 5 * 60 * 1000;

  final _trips = <({int at, int offset, int rtt})>[];
  final _heard = <int>[];

  // This device's steady clock, in milliseconds.
  int get local => _elapsed();

  bool get measured {
    _forget();
    return _trips.isNotEmpty;
  }

  // A round trip asked at [sent] and answered at [received] (both [local]), the service saying
  // [serverNow].
  void trip({required int sent, required int received, required int serverNow}) {
    final rtt = received - sent;
    if (rtt < 0) return;
    _trips.add((at: received, offset: serverNow - (sent + rtt ~/ 2), rtt: rtt));
    _forget();
  }

  // The service's time as an event left it, heard now.
  void heard(int serverNow) {
    _heard.add(serverNow - local);
    if (_heard.length > 8) _heard.removeAt(0);
  }

  void _forget() {
    final since = local - keepMs;
    _trips.removeWhere((t) => t.at < since);
  }

  // How far the service's clock is ahead of [local], in milliseconds.
  int get offset {
    _forget();
    if (_trips.isNotEmpty) {
      final best = [..._trips]..sort((a, b) => a.rtt.compareTo(b.rtt));
      final offsets = [for (final t in best.take(3)) t.offset]..sort();
      return offsets.length == 2
          ? ((offsets[0] + offsets[1]) / 2).round()
          : offsets[offsets.length ~/ 2];
    }
    // An event arrives late, never early: the largest reading is the nearest.
    return _heard.isEmpty ? 0 : _heard.reduce(math.max);
  }

  // The service's clock now, in milliseconds.
  int now() => local + offset;

  // Back from the background (the device may have slept): measured afresh.
  void clear() {
    _trips.clear();
    _heard.clear();
  }
}
