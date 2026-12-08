// Subtitles synced by ear. While a film plays, how loud it is is heard every tenth of a second
// (FFmpeg's ebur128 meter on the sound, which passes the sound through untouched; Engine's
// listening). Speech stands out as loudness rising clearly above the film's own background for
// that stretch, so music and effects under it mostly don't count, and no speech recogniser or
// voice model is needed: any language works. A subtitle says when someone speaks (its cues). Its
// timeline is slid over what was heard, at every delay up to a minute either way and at the frame
// rates subtitles are usually made for (23.976, 24, 25), and the delay where its cues best match
// the speech wins, if it clearly beats the others. Every subtitle offered in the language is
// scored the same way, so the one that fits this copy best can be chosen.
import 'dart:math';
import 'dart:typed_data';

// One line of a subtitle: from when to when, in seconds.
typedef Cue = ({double from, double to});

// Hours of up to 6 digits: a longer run (a damaged file) is no time at all, rather than a number
// too big to read.
final _time = RegExp(r'(?:(\d{1,6}):)?(\d{1,2}):(\d{2})[.,](\d{1,3})');
final _arrow = RegExp(r'^\s*(\S+)\s*-->\s*(\S+)');

double? _seconds(String text) {
  final m = _time.firstMatch(text);
  if (m == null) return null;
  final ms = m[4]!.padRight(3, '0');
  return int.parse(m[1] ?? '0') * 3600 +
      int.parse(m[2]!) * 60 +
      int.parse(m[3]!) +
      int.parse(ms) / 1000;
}

// The cues of a WebVTT or SubRip file, in order.
List<Cue> cuesOf(String text) {
  final cues = <Cue>[];
  for (final line in text.split('\n')) {
    final m = _arrow.firstMatch(line);
    if (m == null) continue;
    final from = _seconds(m[1]!), to = _seconds(m[2]!);
    if (from != null && to != null && to > from) cues.add((from: from, to: to));
  }
  cues.sort((a, b) => a.from.compareTo(b.from));
  return cues;
}

String _clock(double s, {required bool comma}) {
  final ms = (max(0.0, s) * 1000).round();
  String two(int n) => n.toString().padLeft(2, '0');
  final h = ms ~/ 3600000, m = ms ~/ 60000 % 60, sec = ms ~/ 1000 % 60, rest = ms % 1000;
  return '${two(h)}:${two(m)}:${two(sec)}${comma ? ',' : '.'}${rest.toString().padLeft(3, '0')}';
}

// The same file with every cue's times multiplied by [ratio] (a subtitle made for another frame
// rate); the rest of each line as it was.
String retimed(String text, double ratio) => retimedBy(text, (s) => s * ratio);

// The same file with every cue's times moved by [move] (seconds in, seconds out).
String retimedBy(String text, double Function(double) move) {
  final comma = !text.trimLeft().startsWith('WEBVTT') && text.contains(RegExp(r'\d,\d{3}'));
  return text
      .split('\n')
      .map((line) {
        final m = _arrow.firstMatch(line);
        if (m == null) return line;
        final from = _seconds(m[1]!), to = _seconds(m[2]!);
        if (from == null || to == null) return line;
        final rest = line.substring(m.end);
        return '${_clock(move(from), comma: comma)} --> ${_clock(move(to), comma: comma)}$rest';
      })
      .join('\n');
}

// What was heard of the film so far: its loudness (LUFS, momentary) by the film's own time, a
// reading every tenth of a second. Readings are kept by where in the film they were, so pausing,
// seeking back and watching again only fill the same places.
class Heard {
  static const step = 0.1;
  final _loud = <int, double>{};

  void add(double at, double lufs) {
    if (at < 0 || !lufs.isFinite) return;
    _loud[(at / step).floor()] = max(lufs, -70);
  }

  int get readings => _loud.length;

  // Another's readings added to these (stretches heard ahead).
  void addAll(Heard other) => _loud.addAll(other._loud);

  // The reading at [at] seconds, if there is one.
  double? loudAt(double at) => _loud[(at / step).floor()];

  // The same readings, apart from this one (to work on another thread).
  Heard copy() => Heard().._loud.addAll(_loud);
  double get seconds => readings * step;
  void clear() => _loud.clear();

  // How clearly each heard tenth of a second stands above the film's background around it (the
  // quieter fifth of the 30 s either side), from 0 to 1. Places not heard are left out.
  Map<int, double> speech() {
    if (_loud.isEmpty) return const {};
    final keys = _loud.keys.toList()..sort();
    final out = <int, double>{};
    const block = 50, side = 300;
    for (var b = 0; b < keys.length; b += block) {
      final centre = keys[min(b + block ~/ 2, keys.length - 1)];
      final near = [
        for (final k in keys)
          if ((k - centre).abs() <= side) _loud[k]!,
      ]..sort();
      final floor = near[(near.length * 0.2).floor()];
      for (final k in keys.skip(b).take(block)) {
        out[k] = ((_loud[k]! - floor - 4) / 10).clamp(0.0, 1.0);
      }
    }
    return out;
  }
}

// Where a subtitle fits what was heard: its cues shown [delay] seconds later (mpv's sub-delay),
// after their times are multiplied by [ratio]; how well they then match the speech ([fit], a
// correlation from -1 to 1), and by how much that beats the best delay more than two seconds
// away ([margin]). [cues] is how many of its cues fell where the film was heard.
typedef SubFit = ({double delay, double ratio, double fit, double margin, int cues});

// The search over delays: every 4th tenth of a second first, then around the best 6 of those.
const _coarse = 4, _peaks = 6;

// Frame rates subtitles are made for, as ratios between them; 1 first.
const ratios = [1.0, 25 / 23.976, 23.976 / 25, 25 / 24, 24 / 25, 24 / 23.976, 23.976 / 24];

// The best fit of [cues] to [heard], over delays up to [most] seconds either way. Null when too
// little has been heard, or too few of its cues fall in it, to say.
SubFit? subFitOf(
  List<Cue> cues,
  Map<int, double> heard, {
  double most = 60,
  int fewest = 15,
  List<double> rates = ratios,
}) {
  if (heard.length < 600 || cues.isEmpty) return null;
  final keys = heard.keys.toList()..sort();
  final first = keys.first, last = keys.last;
  final reach = (most / Heard.step).round();
  final n = keys.length;
  final x = [for (final k in keys) heard[k]!];
  final meanX = x.reduce((a, b) => a + b) / n;
  final sx = sqrt(x.fold(0.0, (s, v) => s + (v - meanX) * (v - meanX)));
  if (sx == 0) return null;
  SubFit? best;
  for (final ratio in rates) {
    // The cues as a mask over the film's tenths of a second (before any delay), wide enough for
    // every delay tried.
    final from = first - reach, to = last + reach;
    final mask = List<int>.filled(to - from + 1, 0);
    var inside = 0;
    for (final c in cues) {
      final a = (c.from * ratio / Heard.step).floor(), b = (c.to * ratio / Heard.step).ceil();
      if (b < from || a > to) continue;
      if (a <= last && b >= first) inside++;
      for (var k = max(a, from); k <= min(b, to); k++) {
        mask[k - from] = 1;
      }
    }
    if (inside < fewest) continue;
    // Each delay's score, the cues shown s tenths later; null where it wasn't worked out.
    final scores = List<double?>.filled(2 * reach + 1, null);
    void score(int s) {
      if (s < -reach || s > reach || scores[s + reach] != null) return;
      // Shown s tenths later: the film's place k shows the cue that was at k - s.
      var sumY = 0, sumXY = 0.0;
      for (var i = 0; i < n; i++) {
        final y = mask[keys[i] - s - from];
        if (y == 0) continue;
        sumY++;
        sumXY += x[i];
      }
      if (sumY == 0 || sumY == n) {
        scores[s + reach] = -1;
        return;
      }
      final meanY = sumY / n;
      final sy = sqrt(sumY * (1 - meanY) * (1 - meanY) + (n - sumY) * meanY * meanY);
      scores[s + reach] = (sumXY - meanX * sumY) / (sx * sy);
    }

    // Coarse to fine: every [_coarse]th delay first (a cue lasts a second or more, so a fit shows
    // across several), then every delay around the best few of those: under a third of the
    // work, which weighed on a phone, each subtitle tried at seven frame rates.
    for (var s = -reach; s <= reach; s += _coarse) {
      score(s);
    }
    final peaks = [
      for (var s = -reach; s <= reach; s += _coarse)
        if (scores[s + reach]! > -1) s,
    ]..sort((a, b) => scores[b + reach]!.compareTo(scores[a + reach]!));
    for (final s in peaks.take(_peaks)) {
      for (var d = 1 - _coarse; d < _coarse; d++) {
        score(s + d);
      }
    }
    var top = 0;
    for (var i = 1; i < scores.length; i++) {
      if ((scores[i] ?? -1) > (scores[top] ?? -1)) top = i;
    }
    var other = -1.0;
    for (var i = 0; i < scores.length; i++) {
      if ((i - top).abs() > 20) other = max(other, scores[i] ?? -1);
    }
    final topScore = scores[top] ?? -1;
    final fit = (
      delay: (top - reach) * Heard.step,
      ratio: ratio,
      fit: topScore,
      margin: topScore - other,
      cues: inside,
    );
    // Another frame rate only when it fits clearly better.
    if (best == null || fit.fit > best.fit + (ratio == 1.0 ? 0 : 0.05)) best = fit;
  }
  return best;
}

// Whether a fit is sure enough to act on.
bool sure(SubFit? f) => f != null && f.fit >= 0.2 && f.margin >= 0.05;

// The stretches of the film that were heard, each at least [least] seconds, as runs of readings
// with no gap over 5 s.
List<({double from, double to})> stretchesOf(Map<int, double> heard, {double least = 60}) {
  final keys = heard.keys.toList()..sort();
  final out = <({double from, double to})>[];
  var start = 0;
  for (var i = 1; i <= keys.length; i++) {
    if (i < keys.length && keys[i] - keys[i - 1] <= 50) continue;
    final from = keys[start] * Heard.step, to = keys[i - 1] * Heard.step;
    if (to - from >= least) out.add((from: from, to: to));
    start = i;
  }
  return out;
}

// A subtitle whose delay changes part way (made for a cut with a scene more or less, or with
// breaks): each stretch heard is fitted on its own, at normal speed and at the frame rate the
// whole fit found (which a delay that changes can mislead), whichever fits the stretches better;
// when two or more are sure and differ by more than half a second, the delay from each stretch
// on, and that frame rate. Null when one delay serves (or too little was heard apart to say).
({double ratio, List<({double at, double delay})> steps})? stepsOf(
  List<Cue> cues,
  Map<int, double> heard,
  SubFit whole,
) {
  final stretches = [
    for (final s in stretchesOf(heard))
      {
        for (final e in heard.entries)
          if (e.key * Heard.step >= s.from && e.key * Heard.step <= s.to) e.key: e.value,
      },
  ];
  ({double ratio, List<({double at, double delay})> steps, double fit})? best;
  for (final ratio in {1.0, whole.ratio}) {
    final found = <({double at, double delay})>[];
    var total = 0.0;
    for (final part in stretches) {
      final fit = subFitOf(cues, part, fewest: 8, rates: [ratio]);
      if (!sure(fit)) continue;
      found.add((at: part.keys.reduce(min) * Heard.step, delay: fit!.delay));
      total += fit.fit;
    }
    if (found.length < 2) continue;
    final mean = total / found.length;
    if (best == null || mean > best.fit) best = (ratio: ratio, steps: found, fit: mean);
  }
  if (best == null) return null;
  final delays = best.steps.map((f) => f.delay);
  if (delays.reduce(max) - delays.reduce(min) <= 0.5) return null;
  return (ratio: best.ratio, steps: best.steps..sort((a, b) => a.at.compareTo(b.at)));
}

// The delay for a cue shown at [at] in the film: that of the last step begun by then (the first
// step's before it).
double delayAt(List<({double at, double delay})> steps, double at) {
  var d = steps.first.delay;
  for (final s in steps) {
    if (s.at <= at) d = s.delay;
  }
  return d;
}

// The loudness of sound decoded to 16-bit samples ([rate] a second, one channel) that begins at
// [start] seconds into the film, as the player's meter measures it (subtitle_sync's Heard): the
// K-weighting of EBU R128 (a lift above 1.5 kHz, the lowest bass cut), over 0.4 s every 0.1 s,
// each reading placed at the middle of its 0.4 s.
void hearSamples(Heard into, Int16List samples, int rate, double start) {
  final shelf = _Biquad.highShelf(rate, 1681.97, 3.99984, 0.7071752);
  final low = _Biquad.highPass(rate, 38.13547, 0.5003270);
  final hop = rate ~/ 10;
  final squares = Float64List(samples.length ~/ hop + 1);
  for (var i = 0; i < samples.length; i++) {
    final y = low.run(shelf.run(samples[i] / 32768));
    squares[i ~/ hop] += y * y;
  }
  for (var w = 0; w + 4 <= squares.length; w++) {
    final mean = (squares[w] + squares[w + 1] + squares[w + 2] + squares[w + 3]) / (4 * hop);
    final lufs = mean <= 0 ? -70.0 : -0.691 + 10 * log(mean) / ln10;
    into.add(start + w * 0.1 + 0.2, lufs);
  }
}

// One second-order filter (the Audio EQ Cookbook's).
class _Biquad {
  _Biquad(this.b0, this.b1, this.b2, this.a1, this.a2);

  factory _Biquad.highShelf(int rate, double f, double gainDb, double q) {
    final a = pow(10, gainDb / 40).toDouble(), w = 2 * pi * f / rate;
    final alpha = sin(w) / (2 * q), c = cos(w), s = 2 * sqrt(a) * alpha;
    final a0 = (a + 1) - (a - 1) * c + s;
    return _Biquad(
      a * ((a + 1) + (a - 1) * c + s) / a0,
      -2 * a * ((a - 1) + (a + 1) * c) / a0,
      a * ((a + 1) + (a - 1) * c - s) / a0,
      2 * ((a - 1) - (a + 1) * c) / a0,
      ((a + 1) - (a - 1) * c - s) / a0,
    );
  }

  factory _Biquad.highPass(int rate, double f, double q) {
    final w = 2 * pi * f / rate, alpha = sin(w) / (2 * q), c = cos(w);
    final a0 = 1 + alpha;
    return _Biquad(
      (1 + c) / 2 / a0,
      -(1 + c) / a0,
      (1 + c) / 2 / a0,
      -2 * c / a0,
      (1 - alpha) / a0,
    );
  }

  final double b0, b1, b2, a1, a2;
  double _x1 = 0, _x2 = 0, _y1 = 0, _y2 = 0;

  double run(double x) {
    final y = b0 * x + b1 * _x1 + b2 * _x2 - a1 * _y1 - a2 * _y2;
    _x2 = _x1;
    _x1 = x;
    _y2 = _y1;
    _y1 = y;
    return y;
  }
}

// The samples of a WAV file mpv's pcm output wrote (16-bit, one channel): its "data" chunk.
Int16List? wavSamples(Uint8List bytes) {
  if (bytes.length < 12) return null;
  final data = ByteData.sublistView(bytes);
  var at = 12;
  while (at + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(at, at + 4));
    var size = data.getUint32(at + 4, Endian.little);
    if (id == 'data') {
      // A stream cut short writes no size (or a wrong one): what's there.
      if (size == 0 || at + 8 + size > bytes.length) size = bytes.length - at - 8;
      final copy = Uint8List.fromList(bytes.sublist(at + 8, at + 8 + size - size % 2));
      return copy.buffer.asInt16List();
    }
    at += 8 + size + size % 2;
  }
  return null;
}
