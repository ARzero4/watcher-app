// How a film is doing, measured as it plays (the usual set, as Mux defines them): the time from
// Play to the first picture, the stops to load (how many, and their share of the watch, the
// stops counted in it), how many seconds are loaded ahead, and how fast the copy arrives against
// what it needs. Shown as a small light by the health line (green, amber, red), and fed to the
// host's memory (hosts.dart) as the player leaves a copy, so the next film ranks hosts by how
// they played.
enum Light { green, amber, red }

class PlayHealth {
  PlayHealth({DateTime Function()? clock}) : now = clock ?? DateTime.now {
    _asked = now();
  }

  final DateTime Function() now;

  // A stop in the last minute turns the light red.
  static const recent = Duration(minutes: 1);
  // A stop shorter than this is a skip settling, not the connection.
  static const _shortStop = Duration(seconds: 1);

  DateTime? _asked;
  // A copy has opened since Play.
  bool _opened = false;
  Duration? firstPicture;
  int stalls = 0;
  Duration stalled = Duration.zero;
  Duration watched = Duration.zero;
  DateTime? _stopFrom, _tick, _lastStop;
  double ahead = 0, arriving = 0;
  double? need;
  // Whether what's loaded ahead fell since the reading before.
  bool falling = false;
  // The steps of the wait, each from Play (or from a later copy's own opening): "list" (the
  // copies in), "race" (one chosen at Play), "lane" (the fast lane's first answer), "mpv" (the
  // player opened the copy), "frame" (the first picture). Each counted once, the first time.
  final steps = <String, Duration>{};

  // Play pressed: the wait counts from now.
  void begin() {
    _asked = now();
    _opened = false;
    firstPicture = null;
    steps.clear();
  }

  // A step of the wait was reached (see [steps]).
  void step(String name) {
    final asked = _asked;
    if (asked != null) steps.putIfAbsent(name, () => now().difference(asked));
  }

  // A copy starts opening. The first copy's wait counts from Play (when this was made, or
  // [begin]); one opened later, from now, whether the one before played or failed: the time lost
  // on a copy that failed isn't the next one's host's.
  void opening() {
    if (_opened) {
      _asked = now();
      steps.clear();
    }
    _opened = true;
    firstPicture = null;
    stalls = 0;
    stalled = watched = Duration.zero;
    _stopFrom = _tick = _lastStop = null;
    ahead = arriving = 0;
    need = null;
    falling = false;
  }

  // The first picture showed: the first frame drawn, or the film's time moving on from where it
  // opened, not only its length known.
  void pictured() {
    final asked = _asked;
    if (firstPicture != null) return;
    if (asked != null) firstPicture = now().difference(asked);
    step('frame');
    _tick = now();
  }

  // The film stopped to load, or went on again. Only once it has started.
  void waiting(bool on) {
    if (firstPicture == null) return;
    final t = now();
    if (on) {
      _stopFrom ??= t;
      return;
    }
    final from = _stopFrom;
    _stopFrom = null;
    if (from == null) return;
    final took = t.difference(from);
    if (took < _shortStop) return;
    stalls++;
    stalled += took;
    _lastStop = t;
  }

  // About once a second: time playing counts as watched, time stopped to load as stalled.
  void tick({required bool playing}) {
    final t = now(), last = _tick;
    _tick = t;
    if (last == null || firstPicture == null || _stopFrom != null || !playing) return;
    watched += t.difference(last);
  }

  // A reading of the loaded stretch and the speed, every few seconds.
  void reading({required double ahead, required double arriving, double? need}) {
    falling = ahead < this.ahead - 0.5;
    this.ahead = ahead;
    this.arriving = arriving;
    this.need = need;
  }

  // The share of the watch spent stopped to load, the stop going on now included.
  double get stallShare {
    final going = _stopFrom == null ? Duration.zero : now().difference(_stopFrom!);
    final stopped = stalled + going;
    final all = watched + stopped;
    return all <= Duration.zero ? 0 : stopped.inMilliseconds / all.inMilliseconds;
  }

  bool get stoppedLately {
    final last = _lastStop;
    return _stopFrom != null || (last != null && now().difference(last) < recent);
  }

  // Red: it stopped to load in the last minute, or it arrives slower than it plays. Green: more
  // than 10 s loaded and arriving at half again what it needs (or, with that unknown, holding
  // steady). Amber otherwise: the stretch shrinking, or the speed only just enough. Null before
  // the first picture.
  Light? get light {
    if (firstPicture == null) return null;
    final n = need;
    final known = n != null && n > 0 && arriving > 0;
    if (stoppedLately || (known && arriving < n)) return Light.red;
    if (ahead > 10 && !falling && (!known || arriving >= n * 1.5)) return Light.green;
    return Light.amber;
  }
}

// Whether a film that's meant to be playing is held up, waiting for more of it: what shows the
// loading circle once it plays (watch_page.dart's checkStall).
//
// Neither of mpv's usual words can say it alone. media_kit's "buffering" follows mpv's
// core-idle, which is on while a track or a copy starts, after a seek and in moments the picture
// goes on. And the film's time (time-pos) moves only as each new picture shows: a picture held on
// screen while the sound plays on (a film with a variable frame rate, a still scene, a slow
// decode) leaves it standing, and a check made while the app's thread was busy comes before the
// times waiting to be heard. Either way the circle sat over a film that was playing.
//
// So the film is held when its time hasn't moved for [after] and mpv, asked then ([ask]), says
// it's waiting to fill its store (paused-for-cache), or says the sound hasn't moved either since
// it was asked a moment before. What's waiting to be heard is heard first, so a time that came
// while the app's thread was busy counts. Any move of the time ([moved]) shows it isn't held, at
// once.
class StallWatch {
  StallWatch({required this.ask, DateTime Function()? clock}) : now = clock ?? DateTime.now {
    _moved = now();
  }

  // mpv's own word, asked only once the time has stood [after]: whether it's paused to fill its
  // store, and where the sound is (seconds; null when it doesn't say).
  final Future<({bool cachePaused, double? sound})> Function() ask;
  final DateTime Function() now;

  static const after = Duration(milliseconds: 600);
  // How often [check] is meant to come.
  static const every = Duration(milliseconds: 200);

  late DateTime _moved;
  double? _sound;
  bool _asking = false;
  // Counts the checks made while not playing: an answer that comes after one is let go.
  int _stops = 0;
  bool held = false;

  // The film's time moved: a new picture showed. True when it was held until now.
  bool moved() {
    _moved = now();
    _sound = null;
    final was = held;
    held = false;
    return was;
  }

  // Going on from a pause, or a copy starting: the time is given [after] to move before it counts
  // as standing.
  void restart() => moved();

  // About every [every]: whether the film is held now. [playing]: it's meant to be moving (under
  // way, not paused by the viewer, not at its end).
  Future<bool> check({required bool playing}) async {
    if (!playing) {
      _sound = null;
      _stops++;
      return held = false;
    }
    final stops = _stops;
    if (now().difference(_moved) < after || _asking) return held;
    _asking = true;
    final ({bool cachePaused, double? sound}) said;
    try {
      // Times that came while the app's thread was busy are heard first.
      await Future<void>.delayed(Duration.zero);
      if (now().difference(_moved) < after) return held;
      said = await ask();
    } on Object {
      return held;
    } finally {
      _asking = false;
    }
    // Paused (or ended) while mpv was asked: its answer is of a film no longer meant to move.
    if (stops != _stops) return held;
    // The time moved while mpv was asked.
    if (now().difference(_moved) < after) return held;
    if (said.cachePaused) return held = true;
    final sound = said.sound, before = _sound;
    // A copy with no sound: a picture held on screen can't be told from a film held, and mpv
    // isn't waiting for its store, so it isn't taken as held.
    if (sound == null) return held = false;
    _sound = sound;
    // The first reading of the sound: told apart from the next.
    if (before == null) return held;
    // The sound plays on under a picture held on screen: not held.
    if ((sound - before).abs() > 0.01) return held = false;
    return held = true;
  }
}
