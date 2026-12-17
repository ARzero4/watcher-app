// Only the best copies. Every copy gets one score from everything known of it: what its name
// says (the picture, the sound, the source, as "Best for you" weighs it), how its bitrate sits
// against the film's length, what its test measured (speed and the wait for the first byte),
// its host's record, and whether it played a film through on this device lately. Auto, the
// Quality list and the download offers all go by it. Lower is better, as with bestScore.
//
// Also here: the copies tested before Play, the copy a film starts on, the short list the
// Quality page and downloads show, a copy remembered for a week once it played a film through,
// and the move off a copy that's slow to start.
import 'dart:math';
import 'dart:ui' as ui;

import '../app.dart';
import 'decoders.dart';
import 'hosts.dart';
import 'net_speed.dart' show aimFor;
import 'prefs.dart';
import 'screen_hdr.dart';
import 'sound_order.dart';
import 'stream_info.dart';
import 'streams.dart';
import 'streams_ahead.dart';
import 'tester.dart';

// --- The score ---

// The bitrate a picture of this height looks clean at, in megabits a second. Well under it, a
// copy was squeezed to save space and shows blocks in dark and busy scenes.
double _cleanAt(int height) => switch (height) {
  >= 2160 => 12,
  >= 1080 => 4,
  >= 720 => 2,
  _ => 1,
};

int _bitrateScore(StreamInfo i, int? minutes) {
  final bytes = i.bytes, height = i.height;
  if (bytes == null || height == null || minutes == null || minutes <= 0) return 0;
  final mbps = bytes * 8 / (minutes * 60) / 1e6;
  final ratio = mbps / _cleanAt(height);
  if (ratio < 0.4) return 60;
  // Well over it gets nothing extra: a heavier file only asks more of its host.
  if (ratio < 0.7) return 25;
  return 0;
}

// What was measured of the copy and its host. A copy known to be gone goes after everything.
int _measuredScore(Stream s, Verdict? v, {double? need, HostRecord? host, bool troubled = false}) {
  if (v?.dead ?? false) return 5000;
  var score = troubled ? 250 : 0;
  final rating = v?.rate(need);
  switch (rating) {
    case Rating.good:
      score -= 80;
    case Rating.tight:
      score += 60;
    case Rating.slow:
      score += 350;
    case Rating.dead:
      return 5000;
    case null:
      // How fast its host is, when known, weighs in bestScore (Weighing.hostSpeed).
      if (v?.alive == true) score -= 10;
  }
  // How films played from its host lately: often stopping to load, or slow to show a picture.
  final stalls = host?.stalls;
  if (stalls != null) {
    score += stalls >= 0.15
        ? 120
        : stalls >= 0.05
        ? 40
        : 0;
  }
  if ((host?.startMs ?? 0) > 10000) score += 20;
  // The wait before the first byte is the wait before the picture, and after each skip ahead:
  // over 3 seconds weighs more than a step down in sharpness, though less than the language.
  final waited = v?.firstByte?.inMilliseconds ?? host?.waitMs?.round();
  if (waited != null) {
    if (waited > 3000) {
      score += 120;
    } else if (waited > 1500) {
      score += 30;
    } else if (waited < 500) {
      score -= 10;
    }
  }
  // A torrent: more people sharing it, faster and steadier; but slower to start than any web
  // copy that answers (it finds its peers first: 40 s and more in the start log), so after them.
  final peers = v?.peers;
  if (s.kind == 'torrent') {
    score += 80;
    if (peers != null && peers > 0) {
      score += peers < 3
          ? 40
          : peers < 10
          ? -10
          : -30;
    }
  }
  // Not on its debrid service yet: opening it has the service fetch it, and it doesn't play
  // until that's done. Last, unless chosen by hand.
  if (Tester.uncached(s)) score += 250;
  return score;
}

// One copy's score. [verdict] is what its test found, [need] the speed it needs to play,
// [host] and [troubled] its host's record, [hostSpeed] how fast its host is known to bring it
// (Weighing.hostSpeed): a copy whose bitrate doesn't fit under that goes down (bestScore). [goodBefore]: it played this title (or the episode
// before, from the same pack) through on this device lately. [hdrScreen]: this screen shows
// HDR (screen_hdr.dart), which no screen is assumed to until it's known. [hardware] says whether
// this device's chip decodes the copy: on a phone, from what it reports; on a computer, from what
// playing a codec showed (decoders.dart). A 4K copy it can't is ranked well down.
int copyScore(
  Stream s,
  StreamInfo i, {
  Viewing viewing = const Viewing(),
  Verdict? verdict,
  double? need,
  HostRecord? host,
  double? hostSpeed,
  bool troubled = false,
  bool goodBefore = false,
  bool hdrScreen = false,
  bool Function(StreamInfo)? hardware,
}) {
  var score = bestScore(i, viewing, hostSpeed, need);
  // On a screen that doesn't show HDR, the player turns an HDR copy down to ordinary colour,
  // which costs work and can look washed out: an ordinary copy goes first. On one that does, an
  // HDR copy is as good as any; it isn't put first, as the player can't hand HDR to the screen
  // untouched (screen_hdr.dart).
  if ((i.hdr || i.dolbyVision) && !hdrScreen) score += 25;
  if (hardware != null && !hardware(i)) score += (i.height ?? 0) >= 2160 ? 120 : 30;
  if (i.atmos) {
    score -= 8;
  } else if ((i.channels ?? 0) > 2) {
    score -= 5;
  }
  score += _bitrateScore(i, viewing.minutes);
  score += _measuredScore(s, verdict, need: need, host: host, troubled: troubled);
  if (goodBefore) score -= 300;
  return score;
}

// Everything the score weighs for one title on this device.
class Weighing {
  Weighing({
    this.viewing = const Viewing(),
    this.verdictOf,
    this.hosts,
    this.good,
    this.ep,
    this.hdrScreen = false,
    this.hardware,
  });

  // On this device, for a title (and its episode, or null for a film).
  factory Weighing.here(String slug, String? ep, {Viewing? viewing}) {
    final chip = Decoders.here;
    final prefs = app.playerPrefs;
    return Weighing(
      viewing: viewing ?? viewingFor(slug, ep),
      verdictOf: app.tester.of,
      hosts: app.hosts,
      good: GoodCopies.shared.of(slug),
      ep: ep,
      hdrScreen: ScreenHdr.now,
      hardware: chip?.inHardware ?? (i) => Decoders.computerDecodes(i, prefs),
    );
  }

  final Viewing viewing;
  final Verdict? Function(String url)? verdictOf;
  final Hosts? hosts;
  final GoodCopy? good;
  final String? ep;
  final bool hdrScreen;
  final bool Function(StreamInfo)? hardware;

  Verdict? verdict(Stream s) => verdictOf?.call(s.url);
  bool dead(Stream s) => verdict(s)?.dead ?? false;
  double? need(Stream s) => needOf(s, viewing.minutes, verdict(s));
  Rating? rating(Stream s) => verdict(s)?.rate(need(s));
  bool remembered(Stream s) => good?.matches(s, ep) ?? false;
  // Whether what's known of the copy says it starts and keeps going (tester.dart's startsWell).
  bool passes(Stream s) => startsWell(verdict(s), need(s));

  // How fast the copy's host brings it, bytes a second, when anything says: its own test, when
  // that timed the host alone; otherwise the best of a test that shared the line (a floor), the
  // record of the host its link lands on (or of its own address), and what the fast lane learned
  // of that host. Null when nothing does: the copy is then weighed by the line's speed, as before.
  double? hostSpeed(Stream s) {
    final v = verdict(s);
    final own = v?.speed;
    if (own != null && own > 0 && !v!.atLeast) return own;
    final landed = v?.landed ?? s.url;
    final uri = Uri.tryParse(landed);
    final known = [
      own,
      hosts?.of(landed)?.speed ?? hosts?.of(s.url)?.speed,
      if (uri != null) Hosts.laneSpeed?.call(uri),
    ].nonNulls.where((x) => x.isFinite && x > 0);
    return known.isEmpty ? null : known.reduce(max);
  }

  int score(Stream s, [StreamInfo? info]) {
    final v = verdict(s);
    return copyScore(
      s,
      info ?? StreamInfo.of(s),
      viewing: viewing,
      verdict: v,
      need: needOf(s, viewing.minutes, v),
      hostSpeed: hostSpeed(s),
      host: hosts?.of(s.url),
      troubled: hosts?.troubled(s.url) ?? false,
      goodBefore: remembered(s),
      hdrScreen: hdrScreen,
      hardware: hardware,
    );
  }

  // Best first; ties keep the order they came in, as add-ons put their best first.
  List<Stream> sorted(List<Stream> copies) {
    final scores = {for (final s in copies) s: score(s)};
    final ranked = copies.indexed.toList()
      ..sort((a, b) {
        final by = scores[a.$2]! - scores[b.$2]!;
        return by != 0 ? by : a.$1 - b.$1;
      });
    return [for (final r in ranked) r.$2];
  }

  // The copy this viewer can use: in the sound language wanted (or one not said, or several),
  // and one this device decodes.
  bool suits(StreamInfo i) => heardWell(i, viewing) && (viewing.decodes?.call(i) ?? true);

  // The copy a film starts on, from [ranked] (the player's order): the one remembered for this
  // title, while it isn't known to be gone; otherwise the first one tested and found good, from
  // the release the episode before came from when it's offered. Null when neither is known: the
  // player starts as it always has.
  Stream? startOn(List<Stream> ranked, {String? binge}) {
    final usable = [
      for (final s in ranked)
        if (s.addon != 'This device' && s.playsHere && !dead(s)) s,
    ];
    final mine = usable.where(remembered).firstOrNull;
    if (mine != null) return mine;
    // The episode before's release, while it's offered, keeps the series looking and sounding
    // the same: a copy from another is only taken when none of it is.
    final pack = binge != null && usable.any((s) => s.bingeGroup == binge);
    // In the most wanted language on offer (or in several, or one not said): an English copy
    // tested good isn't started on while a Hindi one is offered.
    int? place(Stream s) => placeIn(viewing.languages, heardIn(StreamInfo.of(s), viewing));
    final best = usable.map(place).nonNulls.fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    bool first(Stream s) {
      final i = StreamInfo.of(s);
      return best == null || i.languages.isEmpty || i.multiAudio || place(s) == best;
    }

    return usable
        .where((s) => !pack || s.bingeGroup == binge)
        .where((s) => s.kind != 'torrent' && rating(s) == Rating.good)
        .where((s) => suits(StreamInfo.of(s)) && first(s))
        .firstOrNull;
  }

  // The copy Play starts on when none is known to start well ([startOn]) and the speed is known:
  // the sharpest web copy the measured speed carries (stream_info.dart's bestFor), as the player's
  // autoStart, of those this viewer can use, from [binge]'s release while it's offered. Null with
  // no speed or length known, or no sizes.
  Stream? speedStart(List<Stream> ranked, {String? binge}) {
    final speed = viewing.speed, minutes = viewing.minutes;
    if (speed == null || speed <= 0 || minutes == null || minutes <= 0) return null;
    var copies = [
      for (final s in ranked)
        if (s.kind != 'torrent' &&
            s.addon != 'This device' &&
            s.playsHere &&
            !dead(s) &&
            !Tester.uncached(s))
          if (StreamInfo.of(s) case final i when suits(i) && !i.camera && !i.dolbyVisionOnly)
            (s, i),
    ];
    if (binge != null && copies.any((c) => c.$1.bingeGroup == binge)) {
      copies = copies.where((c) => c.$1.bingeGroup == binge).toList();
    }
    // As the player's autoStart: likely to play, no sharper than the screen.
    return bestFor(copies, startSpeed(speed), minutes, most: viewing.screen, hostOf: hostSpeed);
  }

  // The copies Play starts on when none is known to start well ([startOn]): light ones, so the
  // film starts quickly on any line, a few read at a time; Auto then climbs to sharper ones while
  // it plays, straight to the sharpest the speed carries (watch_page.dart's adapt, upCopies). 720p
  // where any is offered, else the lightest picture above it, else the sharpest below. Web copies
  // this viewer can use, in [ranked]'s order, in the most wanted language on offer; empty when
  // none says its picture size, or [binge]'s release, while it's offered, has none.
  List<Stream> lightStart(List<Stream> ranked, {String? binge}) {
    var usable = [
      for (final s in ranked)
        if (s.kind != 'torrent' && s.addon != 'This device' && s.playsHere && !dead(s))
          if (StreamInfo.of(s) case final i when i.height != null && suits(i)) (s, i),
    ];
    if (binge != null && usable.any((c) => c.$1.bingeGroup == binge)) {
      usable = usable.where((c) => c.$1.bingeGroup == binge).toList();
    }
    int? place((Stream, StreamInfo) c) => placeIn(viewing.languages, heardIn(c.$2, viewing));
    final best = usable.map(place).nonNulls.fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    if (best != null) {
      usable = [
        for (final c in usable)
          if (c.$2.languages.isEmpty || c.$2.multiAudio || place(c) == best) c,
      ];
    }
    final height = startHeight([for (final c in usable) c.$2.height!]);
    return [
      for (final c in usable)
        if (c.$2.height == height) c.$1,
    ];
  }
}

// The torrents in [ranked], put in the order a film starts on them: first those the measured
// [speed] carries at 1080p or lighter and without Dolby Vision, then sharper ones it carries,
// then those it doesn't carry or that few share (under [fewSeeders]), each group in [ranked]'s
// order. Web copies keep their places; the torrents fill the torrents' places. A 4K Dolby Vision
// torrent took a minute to its first picture in the start log where a 1080p one takes seconds;
// Auto moves up once the film plays.
List<Stream> lighterTorrents(
  List<Stream> ranked, {
  double? speed,
  int? minutes,
  int fewSeeders = 3,
}) {
  final slots = <int>[];
  final torrents = <Stream>[];
  for (final (i, x) in ranked.indexed) {
    if (x.kind != 'torrent') continue;
    slots.add(i);
    torrents.add(x);
  }
  if (torrents.length < 2) return ranked;
  int group(Stream x) {
    final i = StreamInfo.of(x);
    final seeders = i.seeders;
    final need = needFor(i, minutes);
    final carried = need == null || speed == null || speed <= 0 || playsAt(need, speed);
    if ((seeders != null && seeders < fewSeeders) || !carried) return 2;
    return (i.height ?? 1080) > 1080 || i.dolbyVision ? 1 : 0;
  }

  final sorted = [...torrents.indexed]
    ..sort((a, b) {
      final g = group(a.$2).compareTo(group(b.$2));
      return g != 0 ? g : a.$1.compareTo(b.$1);
    });
  final out = [...ranked];
  for (final (k, slot) in slots.indexed) {
    out[slot] = sorted[k].$2;
  }
  return out;
}

// The picture size Play starts on, of [heights] on offer: [small] where it's offered, else the
// lightest above it, else the sharpest below. Null with none.
int? startHeight(Iterable<int> heights, {int small = 720}) {
  int? above, below;
  for (final h in heights) {
    if (h >= small && (above == null || h < above)) above = h;
    if (h < small && (below == null || h > below)) below = h;
  }
  return above ?? below;
}

// What "Best for you" weighs for a title away from the player: this screen (no more than 720p
// under Data Saver), the speed seen lately, the sound language, and how long the film or episode
// runs.
Viewing viewingFor(String slug, String? ep) {
  int? screen;
  try {
    screen = ui.PlatformDispatcher.instance.views.firstOrNull?.display.size.shortestSide.round();
  } on Object {
    // No screen to ask (a test); 1080p is assumed.
  }
  final chip = Decoders.here;
  final prefs = app.playerPrefs;
  final anime = isAnime(slug);
  return Viewing(
    languages: soundOrder(anime: anime),
    anime: anime,
    screen: aimFor(screen, dataSaver: dataSaverNow()),
    speed: app.netSpeed.value,
    minutes: minutesOf(slug, ep),
    decodes: chip == null ? null : (i) => chip.decodes(i, prefs),
  );
}

// Whether a title is an anime, looked for in Japanese first.
bool isAnime(String slug) {
  try {
    return app.catalogue.title(slug)?.type == 'anime';
  } on Object {
    // No catalogue (a test).
    return false;
  }
}

int? minutesOf(String slug, String? ep) {
  final movie = app.catalogue.title(slug);
  if (ep == null) return movie?.runtime;
  final [season, number] = ep.split(':');
  final episodes = app.catalogue
      .seasons(slug)
      .where((x) => '${x.number}' == season)
      .firstOrNull
      ?.episodes;
  return episodes?.where((e) => '${e.number}' == number).firstOrNull?.runtime ?? movie?.runtime;
}

// --- Tested before Play ---

// The copies a title page (or the episode coming next) found, tested straight away: every one,
// all at once (within what each host and debrid account allows), each reading its share of
// 24 MB, from 512 KB to 1 MB.
// On a phone away from Wi-Fi, a share of 6 MB, from 256 KB to 1 MB. Nothing on screen waits on
// it. [alongside]: a film plays meanwhile ([playing] is its copy), so each speed found is only
// "at least this fast" (Tester.ahead). [still]: whether to go on, asked before each test
// starts. An HLS or DASH copy is judged by the picture the lane would choose for this screen and
// speed, and the line's speed says which copies were truly slow.
//
// [startFound]: told of the copy Play would start on (Weighing.startOn) as soon as its own test
// has passed and every copy ranked before it has been heard of, rather than once every test is
// done, so it's got ready at once. The wait it gives (getting the copy ready) comes before the
// tests still to run on the same debrid account, whose few connections that takes first.
Future<int> testBeforePlay(
  List<Stream> copies, {
  required Tester tester,
  Weighing? weighing,
  bool metered = false,
  bool alongside = false,
  String? playing,
  bool Function()? still,
  Future<void>? Function(Stream start)? startFound,
}) async {
  final w = weighing ?? Weighing(verdictOf: tester.of);
  final ranked = w.sorted([
    for (final s in copies)
      if (s.playsHere && s.addon != 'This device') s,
  ]);
  const mb = 1024 * 1024;
  final budget = metered ? 6 * mb : 24 * mb;
  final testable = ranked.where(Tester.testable).length;
  final each = testable == 0 ? budget : budget ~/ testable;
  Stream? found;
  Future<void>? ready;
  void look() {
    if (found != null || startFound == null) return;
    final start = w.startOn(ranked);
    if (start == null) return;
    final before = ranked.take(ranked.indexOf(start));
    if (before.any((s) => Tester.testable(s) && w.verdict(s) == null)) return;
    found = start;
    ready = startFound(start);
  }

  final spent = await tester.ahead(
    ranked,
    count: ranked.length,
    cap: metered ? each.clamp(mb ~/ 4, mb) : each.clamp(mb ~/ 2, mb),
    budget: budget,
    // All at once, within what each host allows (Tester.ahead).
    perHost: 16,
    need: w.need,
    viewing: w.viewing,
    alongside: alongside,
    playing: playing,
    still: still,
    metered: metered,
    tested: (_, _) => look(),
    before: (s) {
      final start = found;
      if (start == null) return null;
      final account = debridOf(start.url);
      return account != null && debridOf(s.url) == account ? ready : null;
    },
  );
  look();
  return spent;
}

// --- The short list ---

// A copy on a short list, with where it is in the player's order and, for those folded away,
// why.
typedef Listed = ({int index, Stream stream, StreamInfo info, String? why});

// The copies that would play well, best first, and the rest, folded under "Show N more", each
// with why: one the player can't show (a protected stream), a torrent nobody shares, those not
// answering, too slow here, cinema recordings, those this phone would stutter on, and the same
// file from another add-on. No copy ever leaves the list: one still being checked is listed as
// any other. [playing] is the index of the copy playing, always first. [gone] says a copy didn't
// answer or wouldn't play. For downloads ([forPlay] false), the speed doesn't fold a copy away.
({List<Listed> best, List<Listed> more}) shortList(
  List<Stream> copies,
  Weighing w, {
  int? playing,
  bool Function(Stream)? gone,
  bool forPlay = true,
}) {
  final all = [for (final (i, s) in copies.indexed) (i, s, StreamInfo.of(s))];
  final scores = {for (final c in all) c.$1: w.score(c.$2, c.$3)};
  all.sort((a, b) {
    if (a.$1 == playing) return -1;
    if (b.$1 == playing) return 1;
    final by = scores[a.$1]! - scores[b.$1]!;
    return by != 0 ? by : a.$1 - b.$1;
  });
  String? why(Stream s, StreamInfo i) {
    if (!s.playsHere) return 'Can’t play in Watcher';
    if (s.kind == 'torrent' && w.dead(s)) return 'Nobody is sharing it';
    if (w.dead(s) || (gone?.call(s) ?? false)) return 'Not answering';
    if (i.camera) return 'Cinema recording';
    if (!(w.viewing.decodes?.call(i) ?? true)) return 'May stutter on this phone';
    if (forPlay &&
        s.addon != 'This device' &&
        (w.rating(s) == Rating.slow || tooSlowHere(i, w.viewing))) {
      return 'May pause to load';
    }
    return null;
  }

  final best = <Listed>[], more = <Listed>[];
  final seen = <String>{};
  for (final (i, s, info) in all) {
    final reason = i == playing ? null : why(s, info);
    if (reason != null) {
      more.add((index: i, stream: s, info: info, why: reason));
      continue;
    }
    if (!seen.add(sameStream(s, info))) {
      more.add((index: i, stream: s, info: info, why: 'Same file from another add-on'));
      continue;
    }
    best.add((index: i, stream: s, info: info, why: null));
  }
  return (best: best, more: more);
}

// Whether a copy needs more than this connection brings in, by the margin "Best for you" counts
// as stopping to buffer.
bool tooSlowHere(StreamInfo i, Viewing v) {
  final speed = v.speed, minutes = v.minutes, bytes = i.bytes;
  if (speed == null || minutes == null || minutes <= 0 || bytes == null) return false;
  return fitOf(bytes / (minutes * 60), speed) == Fit.slow;
}

// --- A slow start ---

// How long the first copy has to start before a faster one is looked for.
const slowStart = Duration(seconds: 4);

// The copy to move to when [opening] hasn't started after [slowStart]: one tested and found
// good, faster than what's known of the one opening (by half again), whose first byte came
// quickly. [others] are in the player's order; [left] are copies already left for a slow start,
// never gone back to, so the film never goes round in a circle. [speedNow]: how fast the one
// opening is coming in, as the player reads it. Null to keep waiting.
Stream? fasterStart(
  List<Stream> others,
  Stream opening,
  Weighing w, {
  Set<String> left = const {},
  double? speedNow,
}) {
  // How fast the copy opening is coming now, when the player has read it; else its test's.
  final now = speedNow ?? w.verdict(opening)?.speed;
  for (final s in others) {
    if (s == opening || left.contains(s.url) || s.kind == 'torrent') continue;
    if (s.addon == 'This device' || !s.playsHere) continue;
    final v = w.verdict(s);
    if (v == null || w.rating(s) != Rating.good || v.speed == null) continue;
    if (now != null && v.speed! < now * 1.5) continue;
    final waited = v.firstByte;
    if (waited != null && waited > const Duration(seconds: 2)) continue;
    if (!w.suits(StreamInfo.of(s))) continue;
    return s;
  }
  return null;
}

// --- Known good ---

// A copy that played a title through on this device. Matched again by its address, or the same
// file; for another episode of a series, by the same pack from the same add-on.
class GoodCopy {
  const GoodCopy({
    required this.at,
    required this.url,
    this.ep,
    this.same,
    this.binge,
    this.addon = '',
    this.label,
  });

  final DateTime at;
  final String url, addon;
  final String? ep, same, binge;
  // "1080p, Hindi", for the Play button.
  final String? label;

  bool matches(Stream s, String? forEp) {
    if (forEp == ep) {
      if (s.url == url) return true;
      if (same != null && !same!.startsWith('url:') && sameStream(s, StreamInfo.of(s)) == same) {
        return true;
      }
    }
    if (forEp == null || binge == null) return false;
    return s.bingeGroup == binge && s.addon == addon;
  }

  Map<String, Object?> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'url': url,
    'ep': ?ep,
    'same': ?same,
    'binge': ?binge,
    'addon': addon,
    'label': ?label,
  };

  static GoodCopy? fromJson(Object? j) {
    if (j is! Map || j['at'] is! int || j['url'] is! String) return null;
    return GoodCopy(
      at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
      url: j['url'] as String,
      ep: j['ep'] as String?,
      same: j['same'] as String?,
      binge: j['binge'] as String?,
      addon: j['addon'] as String? ?? '',
      label: j['label'] as String?,
    );
  }
}

// Per title, the copy that last played it through (or most of it), kept a week on this device.
class GoodCopies {
  GoodCopies([this.prefs, DateTime Function()? clock]) : now = clock ?? DateTime.now {
    final saved = prefs?.values['goodCopies'];
    if (saved is Map) {
      for (final e in saved.entries) {
        final g = GoodCopy.fromJson(e.value);
        if (g != null && fresh(g)) _known[e.key as String] = g;
      }
    }
  }

  static GoodCopies? _shared;
  static GoodCopies get shared => _shared ??= GoodCopies(app.playerPrefs);

  final PlayerPrefs? prefs;
  final DateTime Function() now;
  final _known = <String, GoodCopy>{};

  static const keep = Duration(days: 7);
  // Played this far, a copy has shown it carries a film.
  static const most = 0.8;
  static const _kept = 300;

  bool fresh(GoodCopy g) => now().difference(g.at) < keep;

  GoodCopy? of(String slug) {
    final g = _known[slug];
    return g != null && fresh(g) ? g : null;
  }

  // Called as the film's place is saved: once [position] passes most of [duration] (seconds),
  // the copy is remembered for this title.
  void played(String slug, String? ep, Stream s, double position, double duration) {
    if (duration <= 0 || position / duration < most) return;
    if (s.addon == 'This device' || !s.playsHere) return;
    final before = of(slug);
    if (before != null && before.url == s.url && before.ep == ep) return;
    final info = StreamInfo.of(s);
    _known.remove(slug);
    _known[slug] = GoodCopy(
      at: now(),
      url: s.url,
      ep: ep,
      same: sameStream(s, info),
      binge: s.bingeGroup,
      addon: s.addon,
      label: describe(info, soundOrder(anime: isAnime(slug))),
    );
    _save();
  }

  // The copy remembered wouldn't play this time: it's no longer tried first.
  void failed(String slug, String? ep, Stream s) {
    if (!(of(slug)?.matches(s, ep) ?? false)) return;
    _known.remove(slug);
    _save();
  }

  void _save() {
    final p = prefs;
    if (p == null) return;
    final recent = _known.entries.where((e) => fresh(e.value)).toList();
    p.set({
      'goodCopies': {
        for (final e in recent.skip(max(0, recent.length - _kept))) e.key: e.value.toJson(),
      },
    });
  }
}

// --- For the title page's Play button ---

// "1080p, Hindi": the picture, and the first sound language wanted that the copy has (or the
// one it has). Null when the copy's name says neither.
String? describe(StreamInfo i, List<String> languages) {
  final place = placeIn(languages, i.languages);
  final sound = place != null
      ? languageLabels[languages[place]]
      : i.languages.length == 1
      ? languageLabels[i.languages.first]
      : null;
  final words = [?i.resolution, ?sound];
  return words.isEmpty ? null : words.join(', ');
}

// What Play will start for a title (and its episode, or null for a film), once it's known:
// the copy remembered for it, or the best one tested and found good. "1080p, Hindi". Null while
// nothing is tested yet. StreamsAhead.changes ticks when tests for a title page come in.
String? playLabel(String slug, String? ep) {
  final found = StreamsAhead.found(slug, ep);
  final w = Weighing.here(slug, ep);
  if (found != null) {
    final ranked = playOrder(found, null, null, viewing: w.viewing, weigh: w.score);
    final start = w.startOn(ranked);
    if (start != null) return describe(StreamInfo.of(start), w.viewing.languages);
  }
  final good = w.good;
  return good != null && good.ep == ep ? good.label : null;
}

// A short list's copies as quality lists show them: highest bitrate first (stream_info.dart's
// byBitrate), copies alike in that kept in the order of their score. "Best for you" is still the
// best-scoring one, wherever that lands.
List<Listed> inBitrateOrder(List<Listed> copies) {
  final at = {for (final (i, c) in copies.indexed) c.index: i};
  return [...copies]..sort((a, b) {
    final by = byBitrate(a.info, b.info);
    return by != 0 ? by : at[a.index]! - at[b.index]!;
  });
}
