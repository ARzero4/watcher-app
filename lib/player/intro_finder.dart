// Intros and end credits found by comparing episodes' sound, for series no skip-time source knows
// (as most Indian ones). The opening minutes of two episodes of a season share their intro:
// the same music, the same few seconds of titles. Each episode's sound is turned into a
// fingerprint, a 32-bit hash for every tenth of a second describing how the loudness of 32
// frequency bands rises and falls against the moment before (Haitsma and Kalker's method,
// as in audio matching services): a stretch that's the same sound gives the same hashes, at
// whatever volume, and anything else gives unrelated ones (half their bits the same, by chance).
// Two episodes' fingerprints are lined up at every offset, and the longest stretch where they
// stay alike (two thirds of bits or more the same, second after second) is the intro; at the
// end, the credits.
import 'dart:math';
import 'dart:typed_data';

// A fingerprint's step: one hash every tenth of a second.
const printStep = 0.1;

// The fingerprint of [pcm] (one channel, [rate] samples a second).
Int32List fingerprintOf(Int16List pcm, int rate) {
  const size = 4096;
  final hop = (rate * printStep).round();
  if (pcm.length < size + hop) return Int32List(0);
  final count = (pcm.length - size) ~/ hop + 1;
  // 33 bands spaced evenly in pitch from 300 Hz to 3 kHz, where speech and music carry most.
  final edges = [
    for (var b = 0; b <= 33; b++) (300 * pow(10, b / 33) * size / rate).round().clamp(1, size ~/ 2),
  ];
  final window = Float64List(size);
  for (var i = 0; i < size; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (size - 1));
  }
  final re = Float64List(size), im = Float64List(size);
  final out = Int32List(count);
  var previous = Float64List(33);
  for (var f = 0; f < count; f++) {
    final at = f * hop;
    for (var i = 0; i < size; i++) {
      re[i] = pcm[at + i] * window[i];
      im[i] = 0;
    }
    _fft(re, im);
    final bands = Float64List(33);
    for (var b = 0; b < 33; b++) {
      var e = 0.0;
      for (var k = edges[b]; k < max(edges[b] + 1, edges[b + 1]); k++) {
        e += re[k] * re[k] + im[k] * im[k];
      }
      bands[b] = e;
    }
    var hash = 0;
    for (var m = 0; m < 32; m++) {
      final now = bands[m] - bands[m + 1];
      final before = previous[m] - previous[m + 1];
      if (now - before > 0) hash |= 1 << m;
    }
    out[f] = hash;
    previous = bands;
  }
  return out;
}

// In place, radix 2; [re] and [im] a power of two long.
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      var t = re[i];
      re[i] = re[j];
      re[j] = t;
      t = im[i];
      im[i] = im[j];
      im[j] = t;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final angle = -2 * pi / len;
    final wr = cos(angle), wi = sin(angle);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0, ci = 0.0;
      for (var k = 0; k < len ~/ 2; k++) {
        final a = i + k, b = a + len ~/ 2;
        final tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr;
        re[b] = re[a] - tr;
        im[b] = im[a] - ti;
        re[a] += tr;
        im[a] += ti;
        final next = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = next;
      }
    }
  }
}

// A stretch two fingerprints share: where it is in each (seconds from each one's start) and how
// alike it is (0 to 1: the share of bits the same, from 0.5 for unrelated sound to 1).
typedef Shared = ({double startA, double endA, double startB, double endB, double alike});

// The longest stretch of at least [least] and at most [most] seconds that [a] and [b] share,
// or null. Every offset is tried: first for the best 15 s each gives, then the best few for the
// whole stretch, smoothed over two seconds so a moment of speech over the music doesn't cut it.
Shared? sharedStretch(Int32List a, Int32List b, {double least = 15, double most = 180}) {
  final w = (least / printStep).round();
  if (a.length < w || b.length < w) return null;
  // Bits the same in each pair, by 16-bit halves. A hash of 0 is a moment where nothing in the
  // sound changed (digital silence, or a steady hum): two of those are no more alike than chance,
  // or two episodes' silences would match perfectly and be taken for an intro.
  int same(int x, int y) {
    if (x == 0 && y == 0) return 16;
    final d = (x ^ y) & 0xffffffff;
    return 32 - _ones[d & 0xffff] - _ones[d >> 16];
  }

  // For each offset (b's index less a's), the best w frames in a row it lines up.
  final scores = <({int d, double best})>[];
  for (var d = -(a.length - w); d <= b.length - w; d++) {
    final from = max(0, -d), to = min(a.length, b.length - d);
    var sum = 0, top = 0;
    for (var i = from; i < to; i++) {
      sum += same(a[i], b[i + d]);
      if (i - from >= w) sum -= same(a[i - w], b[i - w + d]);
      if (i - from >= w - 1 && sum > top) top = sum;
    }
    final best = top / (w * 32);
    if (best >= _alikeEnough) scores.add((d: d, best: best));
  }
  scores.sort((x, y) => y.best.compareTo(x.best));
  Shared? found;
  const smooth = 20;
  final tried = <int>[];
  for (final s in scores) {
    // Offsets next to one already tried are the same stretch.
    if (tried.any((d) => (d - s.d).abs() < 5)) continue;
    if (tried.length == 5) break;
    tried.add(s.d);
    final d = s.d, from = max(0, -d), to = min(a.length, b.length - d);
    final alike = Float64List(to - from);
    for (var i = from; i < to; i++) {
      alike[i - from] = same(a[i], b[i + d]) / 32;
    }
    // Each moment judged by the moments around it, centred on it (a window that trailed it
    // ended every stretch about a second late), then the stretch's ends trimmed to moments that
    // are alike themselves.
    final sums = Float64List(alike.length + 1);
    for (var k = 0; k < alike.length; k++) {
      sums[k + 1] = sums[k] + alike[k];
    }
    var run = 0, runStart = 0, total = 0.0;
    for (var k = 0; k <= alike.length; k++) {
      final lo = max(0, k - smooth ~/ 2), hi = min(alike.length, k + smooth ~/ 2);
      final on = k < alike.length && (sums[hi] - sums[lo]) / (hi - lo) >= _alikeEnough;
      if (on) {
        if (run == 0) {
          runStart = k;
          total = 0;
        }
        run++;
        total += alike[k];
        continue;
      }
      while (run > 0 && alike[runStart + run - 1] < _alikeEnough) {
        total -= alike[runStart + run - 1];
        run--;
      }
      while (run > 0 && alike[runStart] < _alikeEnough) {
        total -= alike[runStart];
        runStart++;
        run--;
      }
      final seconds = run * printStep;
      if (run > 0 && seconds >= least && seconds <= most) {
        final i = from + runStart;
        final stretch = (
          startA: i * printStep,
          endA: (i + run) * printStep,
          startB: (i + d) * printStep,
          endB: (i + d + run) * printStep,
          alike: total / run,
        );
        if (found == null || seconds > found.endA - found.startA) found = stretch;
      }
      run = 0;
    }
  }
  return found;
}

// Bits the same that count as the same sound (by chance it's half).
const _alikeEnough = 0.66;

// How many bits are set in each 16-bit number.
final _ones = () {
  final t = Uint8List(1 << 16);
  for (var i = 1; i < t.length; i++) {
    t[i] = t[i >> 1] + (i & 1);
  }
  return t;
}();

// How sure a shared stretch is, 0 to 1, for the service (0.8 and over is taken alone).
double sureOf(Shared s) => ((s.alike - _alikeEnough) / 0.2).clamp(0.0, 1.0);

// A fingerprint as bytes for keeping, and back.
Uint8List printBytes(Int32List print) =>
    print.buffer.asUint8List(print.offsetInBytes, print.lengthInBytes);
Int32List printFrom(Uint8List bytes) =>
    Uint8List.fromList(bytes).buffer.asInt32List(0, bytes.length ~/ 4);
