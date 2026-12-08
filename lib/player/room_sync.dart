// Watch together (together.dart): how a member's player keeps to the room's place. The room says
// where the film was at a moment of the service's clock, and whether it was playing; from that
// and the service's clock now, each player works out where it should be, and closes the gap
// gently: within a quarter of a second, nothing; a little more, a twentieth faster or slower
// until it's caught up (unheard, and unseen in the picture); over three seconds (a pause to load,
// a late joiner), a jump straight there. Playing and pausing themselves aren't decided here: they
// follow each change the room makes, once, so a film paused here by itself (a sleep timer, the
// headphones taken out) isn't started again behind the viewer's back.

// Where the room's film is at [serverNow], in seconds: where it was at [at] (both the service's
// clock, in milliseconds), moved on while it plays.
double roomPlace({
  required bool playing,
  required double position,
  required int at,
  required int serverNow,
}) => playing ? position + (serverNow - at).clamp(0, 1 << 40) / 1000 : position;

// What a member's player does now: the speed to play at (1 when in step), and a place to jump to
// when it's far off. [rate] is the speed it plays at now, so a nudge carries on until the gap is
// nearly closed rather than stopping at its edge.
({double rate, double? seekTo}) keepInStep({
  required double expected,
  required double position,
  required bool playing,
  required double rate,
  double near = 0.25,
  double far = 3,
  double nudge = 0.05,
}) {
  final drift = position - expected;
  // Paused, a place is all there is: one more than a second off goes there.
  if (!playing) return (rate: 1, seekTo: drift.abs() > 1 ? expected : null);
  if (drift.abs() > far) return (rate: 1, seekTo: expected);
  final nudging = rate != 1;
  final settle = nudging ? 0.1 : near;
  if (drift.abs() <= settle) return (rate: 1, seekTo: null);
  // Ahead plays a little slower, behind a little faster.
  return (rate: drift > 0 ? 1 - nudge : 1 + nudge, seekTo: null);
}

// The service's clock against this device's, from events that carry the service's time as they
// left it: each arrives a little late, so the largest of the last few readings is the nearest.
class ServerClock {
  final _readings = <int>[];
  static const _kept = 8;

  // How far ahead of this device's clock the service's is, in milliseconds.
  int get offset => _readings.isEmpty ? 0 : _readings.reduce((a, b) => a > b ? a : b);

  void heard(int serverNow, {DateTime? at}) {
    final local = (at ?? DateTime.now()).millisecondsSinceEpoch;
    _readings.add(serverNow - local);
    if (_readings.length > _kept) _readings.removeAt(0);
  }

  int now({DateTime? at}) => (at ?? DateTime.now()).millisecondsSinceEpoch + offset;
}
