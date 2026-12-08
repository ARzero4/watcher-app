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

  // A copy starts opening. The first copy's wait counts from Play (when this was made); one
  // opened later, from now, whether the one before played or failed: the time lost on a copy
  // that failed isn't the next one's host's.
  void opening() {
    if (_opened) _asked = now();
    _opened = true;
    firstPicture = null;
    stalls = 0;
    stalled = watched = Duration.zero;
    _stopFrom = _tick = _lastStop = null;
    ahead = arriving = 0;
    need = null;
    falling = false;
  }

  // The first picture showed.
  void pictured() {
    final asked = _asked;
    if (firstPicture == null && asked != null) firstPicture = now().difference(asked);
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
