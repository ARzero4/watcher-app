// A game controller's vibration, as feedback for what its buttons do: a light tick as the focus
// moves, a firmer bump when it can't go further, a pulse for OK, two for holding OK, ticks for
// seeking. Only the controller that was pressed, only for its own presses, and only while
// Watcher's window has the focus. During a film only what was meant (play, pause, seeking, OK),
// never the passing things (moving about the menu). At most 8 effects a second, and the motors
// are stopped whenever the window loses the focus, a controller goes or Watcher closes.
import 'dart:async';
import 'dart:collection';

// What a buzz is for.
enum Buzz { tick, bump, ok, hold, back, seek, play }

// One effect: the low-frequency (left, heavy) and high-frequency (right, light) motors, 0 to 1,
// for a time.
typedef Effect = ({double low, double high, int ms});

const buzzEffects = <Buzz, Effect>{
  Buzz.tick: (low: 0, high: 0.15, ms: 15),
  Buzz.bump: (low: 0.45, high: 0, ms: 50),
  Buzz.ok: (low: 0.3, high: 0.3, ms: 28),
  Buzz.hold: (low: 0.35, high: 0.35, ms: 20),
  Buzz.back: (low: 0, high: 0.2, ms: 15),
  Buzz.seek: (low: 0, high: 0.2, ms: 15),
  Buzz.play: (low: 0.3, high: 0.3, ms: 25),
};

// The passing ones, which stay off while a film plays.
const _passing = {Buzz.tick, Buzz.bump, Buzz.back};

// How a buzz reaches a controller: [pad] is the one to vibrate.
typedef RumbleSend = void Function(String pad, Effect effect);

class Rumble {
  Rumble({required this.send, int Function()? nowMs}) : _now = nowMs ?? _clock;

  static final _watch = Stopwatch()..start();
  static int _clock() => _watch.elapsedMilliseconds;

  final RumbleSend send;
  final int Function() _now;

  // The Settings switch.
  bool on = true;
  // Whether Watcher's window has the focus.
  bool focused = true;
  // Whether a film is playing in the full player, which keeps only what was meant.
  bool Function() filmPlaying = () => false;
  // The controller pressed last, or null when the last press came from something else.
  String? pad;

  static const perSecond = 8;
  static const seekGap = 150;
  // The second of a hold's two pulses starts this long after the first: 20 on, 60 off.
  static const holdGap = 80;

  final _sent = Queue<int>();
  int _lastSeek = -seekGap;
  int _repeats = 0;
  Timer? _second;

  // [repeat]: the press is a held key repeating, which ticks on its first move and every third.
  // Returns whether anything was sent.
  bool buzz(Buzz what, {bool repeat = false}) {
    final to = pad;
    if (!on || !focused || to == null) return false;
    if (_passing.contains(what) && filmPlaying()) return false;
    if (what == Buzz.tick || what == Buzz.seek) {
      if (!repeat) {
        _repeats = 0;
      } else if (++_repeats % 3 != 0) {
        return false;
      }
    }
    final now = _now();
    if (what == Buzz.seek) {
      if (now - _lastSeek < seekGap) return false;
    }
    if (!_room(now, what == Buzz.hold ? 2 : 1)) return false;
    if (what == Buzz.seek) _lastSeek = now;
    _fire(to, what, now);
    if (what == Buzz.hold) {
      _second?.cancel();
      _second = Timer(const Duration(milliseconds: holdGap), () {
        if (on && focused && pad == to) _fire(to, what, _now());
      });
    }
    return true;
  }

  bool _room(int now, int count) {
    while (_sent.isNotEmpty && now - _sent.first >= 1000) {
      _sent.removeFirst();
    }
    return _sent.length + count <= perSecond;
  }

  void _fire(String to, Buzz what, int now) {
    _sent.add(now);
    send(to, buzzEffects[what]!);
  }

  // Nothing more from a hold's second pulse.
  void cancel() {
    _second?.cancel();
    _second = null;
  }
}
