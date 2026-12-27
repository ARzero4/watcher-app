// Stream lists asked for before Play: the longest wait after pressing Play is usually Watcher's
// service asking every add-on, and some search for up to ten seconds. A title page open a
// moment, or an episode near its end, asks for the next list in the background, and Play takes
// it at once. Once the list is in, the best few copies are tested straight away (best_copies.dart),
// a few megabytes each, so Play starts on a copy known to be good. Nothing on screen waits on it.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../access/access_client.dart';
import '../app.dart';
import '../data/catalogue.dart' as data;
import 'best_copies.dart';
import 'lane_worker.dart';
import 'net_speed.dart';
import 'stream_info.dart';
import 'torrents.dart';
import 'streams.dart';

class StreamsAhead {
  StreamsAhead._();

  // An answer kept this long is used; after that Play asks again, as streams come and go.
  static const keep = Duration(minutes: 10);
  static final _kept = <String, ({DateTime at, Future<StreamAnswer> answer})>{};
  // The copies found, kept as long, for the Play button to say what it will play; Play taking
  // the answer leaves them here.
  static final _found = <String, ({DateTime at, List<Stream> copies})>{};

  // Ticks when a title's copies are found and again when their tests are done.
  static final changes = ValueNotifier<int>(0);

  // What tests the copies once found: the app's tester, unless a test gives another.
  static Future<void> Function(data.Title movie, String? ep, List<Stream> copies)? testing;

  static String _key(String slug, String? ep) => '$slug|${ep ?? ''}';

  static void _forgetOld(DateTime now) {
    _kept.removeWhere((_, v) => now.difference(v.at) > keep);
    _tested.removeWhere((k) => !_kept.containsKey(k));
    _found.removeWhere((_, v) => now.difference(v.at) > keep);
  }

  // Asks for a title's (or an episode's) streams in the background, unless asked lately. The
  // fast lane's thread is started too, so Play doesn't wait for it. Under Data Saver nothing is
  // asked ahead: Play asks. [test]: the copies are tested and the start one got ready once they
  // come (a title page, or the next episode); a poster only rested on asks for the list alone,
  // which costs next to nothing, and its tests wait for its page.
  static void ask(Api api, data.Title movie, String? ep, {DateTime? now, bool test = true}) {
    if (dataSaverNow()) return;
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(Lane.shared.onItsOwnThread.catchError((Object _) => false));
    }
    askWith(() => findStreams(api, movie, ep), movie, ep, now: now, test: test);
  }

  // Titles (and episodes) whose copies' tests have started, by [_key].
  static final _tested = <String>{};

  // As [ask], with what asks given.
  @visibleForTesting
  static void askWith(
    Future<StreamAnswer> Function() find,
    data.Title movie,
    String? ep, {
    DateTime? now,
    bool test = true,
  }) {
    final at = now ?? DateTime.now();
    _forgetOld(at);
    final key = _key(movie.slug, ep);
    final asked = _kept[key]?.answer;
    if (asked != null) {
      // Asked already from a poster: its page tests the copies now.
      if (test) _testOnce(key, asked, movie, ep);
      return;
    }
    final answer = find();
    _kept[key] = (at: at, answer: answer);
    // One that failed, or threw, is let go, so Play asks again rather than taking the failure.
    void forget() {
      if (identical(_kept[key]?.answer, answer)) _kept.remove(key);
    }

    answer.then((a) async {
      if (a.error) return forget();
      // An early result can start playback, but must not be kept as a complete discovery.
      if ((a.pending ?? 0) > 0) forget();
      _found[key] = (at: at, copies: a.streams);
      changes.value++;
      if (test) _testOnce(key, answer, movie, ep);
    }, onError: (Object _) => forget());
  }

  // Tests the copies of [answer] once it's in, once a title.
  static void _testOnce(String key, Future<StreamAnswer> answer, data.Title movie, String? ep) {
    if (!_tested.add(key)) return;
    unawaited(
      answer.then(
        (a) async {
          // Taken by Play before it came, or failed: tests now would share the film's connection
          // while it opens. The player tests what it needs once it's playing.
          if (a.error || !identical(_kept[key]?.answer, answer)) {
            _tested.remove(key);
            return;
          }
          try {
            await (testing ?? _test)(movie, ep, a.streams);
          } on Object {
            // Untested, the copies play as they always have.
          }
          changes.value++;
        },
        onError: (Object _) {
          _tested.remove(key);
        },
      ),
    );
  }

  // With a film playing meanwhile (the episode before this one, or a film in the mini player),
  // the tests share its line: what they find is only "at least this fast", and the copy playing
  // and others on its debrid account are left alone (best_copies.dart's testBeforePlay).
  //
  // The copy Play would start on is got ready as soon as its own test has passed (and every copy
  // before it is known), not once every test is done; on a debrid account, before the tests
  // still to run there. Play pressed after that keeps it: Play then opens it in a moment.
  //
  // A player opening while they run (Play pressed meanwhile) stops the tests: they'd share its
  // line, and its debrid account, whose few connections the film needs. A copy not yet being got
  // ready isn't then: Play has chosen.
  static Future<void> _test(data.Title movie, String? ep, List<Stream> copies) async {
    if (app.offline.value) return;
    final weighing = Weighing.here(movie.slug, ep);
    final playing = Lane.shared.playingUrl;
    final open = app.playersOpen.value;
    bool still() => _stillBeside(open, playing);
    Future<void>? warming;
    await testBeforePlay(
      copies,
      tester: app.tester,
      weighing: weighing,
      metered: meteredNow(),
      alongside: playing != null || open > 0,
      playing: playing,
      still: still,
      startFound: (start) => !still() ? null : warming = _warmCopy(movie, ep, start, weighing),
    );
    if (warming != null || !still()) return;
    await _warmStart(movie, ep, copies, weighing);
  }

  // Whether tests made before Play go on: no player has opened since they began with [open]
  // players open and [playing] the copy playing, and none has gone on to another copy.
  static bool _stillBeside(int open, String? playing) {
    final now = Lane.shared.playingUrl;
    return app.playersOpen.value <= open && (now == null || now == playing);
  }

  // When Play would start on a torrent (the best copy is one, and none tested good comes before
  // it), the helper joins its swarm now and fetches the film's two ends and the stretch where it
  // resumes, nothing more, keeping its peers: Play then starts with them. Asked again every 90 s
  // (the helper keeps a peek two minutes from the last), and let go after [warmFor] unless a
  // player has opened since it began (an episode playing as the next one's peek is asked counts
  // as before it). Not where data costs.
  static Future<void> _peekStart(
    data.Title movie,
    String? ep,
    List<Stream> ranked,
    Weighing weighing,
  ) async {
    if (meteredNow() || ranked.isEmpty || weighing.startOn(ranked) != null) return;
    // Play starts on a light web copy when there's one, not the torrent.
    if (weighing.lightStart(ranked).isNotEmpty) return;
    final top = ranked.first;
    if (top.kind != 'torrent') return;
    final open = app.playersOpen.value;
    final helper = await Torrents.shared;
    if (helper == null) return;
    final saved = app.store.resumeOf(ep == null ? movie.slug : '${movie.slug}/$ep');
    final time = (saved?['time'] as num?)?.toDouble() ?? 0;
    Future<void> peek() => helper
        .peek(
          top.url,
          warm: true,
          file: top.fileIdx,
          // The episode's own length, as the player gives it, not the series'.
          minutes: weighing.viewing.minutes ?? movie.runtime,
          at: Duration(milliseconds: (time * 1000).round()),
        )
        .then((_) {}, onError: (Object _) {});
    await peek();
    for (var waited = 90; waited < warmFor.inSeconds; waited += 90) {
      await Future<void>.delayed(const Duration(seconds: 90));
      if (app.playersOpen.value > open) return;
      await peek();
    }
    await Future<void>.delayed(const Duration(seconds: 30));
    if (app.playersOpen.value <= open) await helper.unpeek(top.url).catchError((Object _) {});
  }

  // How long a copy got ready on a title page is kept for Play.
  static const warmFor = Duration(minutes: 3);

  // Once the copies are tested, the one Play would start on (the best tested and found good,
  // Weighing.startOn, as the player chooses) gets ready in the fast lane: its start, its end
  // (where a film keeps its index) and the stretch where it resumes; an HLS or DASH stream, its
  // lists and its first segments from where it resumes, for this screen, speed and the sound
  // languages wanted (FastLane.warmHls). Play then opens it in a
  // moment rather than a second or more. Not where data costs. Let go after [warmFor] unless a
  // player has taken it: also while another film plays (the mini player, or the episode before
  // this one), as the lane keeps a copy a player opened and lets go only of one nobody did.
  static Future<void> _warmStart(
    data.Title movie,
    String? ep,
    List<Stream> copies,
    Weighing weighing,
  ) async {
    if (meteredNow() || Platform.environment.containsKey('FLUTTER_TEST')) return;
    final ranked = weighing.sorted([
      for (final s in copies)
        if (s.playsHere && s.addon != 'This device') s,
    ]);
    unawaited(_peekStart(movie, ep, ranked, weighing));
    // The copy Play would start on: one known good, else the sharpest the measured speed carries
    // (Weighing.speedStart, as the player's autoStart), else with no speed known the first light
    // one (lightStart), else the best one; never one found bad or slow.
    bool untested(Stream s) => s.kind != 'torrent' && weighing.rating(s) == null;
    final bySpeed = weighing.speedStart(ranked);
    final start =
        weighing.startOn(ranked) ??
        (bySpeed != null && untested(bySpeed) ? bySpeed : null) ??
        weighing.lightStart(ranked).where(untested).firstOrNull ??
        ranked.where(untested).firstOrNull;
    if (start != null) await _warmCopy(movie, ep, start, weighing);
  }

  // [start] got ready in the fast lane (see [_warmStart]).
  static Future<void> _warmCopy(
    data.Title movie,
    String? ep,
    Stream start,
    Weighing weighing,
  ) async {
    if (meteredNow() || Platform.environment.containsKey('FLUTTER_TEST')) return;
    const kinds = {'file', 'hls', 'dash'};
    if (!kinds.contains(start.kind) || !start.url.startsWith('http') || start.live) return;
    final saved = app.store.resumeOf(ep == null ? movie.slug : '${movie.slug}/$ep');
    final time = (saved?['time'] as num?)?.toDouble() ?? 0;
    final length = (saved?['duration'] as num?)?.toDouble() ?? 0;
    // The episode's own length (Weighing.here's minutesOf), else the title's.
    final minutes = weighing.viewing.minutes ?? movie.runtime ?? 0;
    final bytes = StreamInfo.of(start).bytes;
    try {
      if (start.kind == 'file') {
        await Lane.shared.warm(
          start.url,
          start.headers,
          fraction: length > 0 ? time / length : 0,
          bytesPerSecond: bytes != null && minutes > 0 ? bytes ~/ (minutes * 60) : 1024 * 1024,
          // Its size from its test a moment ago: the host isn't asked again first.
          known: laneKnows(app.tester.of(start.url)?.answer),
          // Only what the first picture is made of: its header, its index and where it resumes.
          light: true,
        );
      } else {
        final speed = weighing.viewing.speed;
        final ready = await Lane.shared.warmHls(
          start.url,
          start.headers,
          hint: StreamHint(
            bitsPerSecond: speed == null ? null : (speed * 8).round(),
            height: weighing.viewing.screen,
            languages: app.playerPrefs.trackLanguages,
            start: Duration(milliseconds: (time * 1000).round()),
          ),
        );
        if (!ready) return;
      }
    } on Object {
      return;
    }
    Timer(warmFor, () => Lane.shared.unwarm(start.url));
  }

  // The answer asked for ahead, if there's one still fresh; it's used once.
  static Future<StreamAnswer>? take(String slug, String? ep, {DateTime? now}) {
    _forgetOld(now ?? DateTime.now());
    return _kept.remove(_key(slug, ep))?.answer;
  }

  // The copies found ahead for a title, while fresh; null before they're in.
  static List<Stream>? found(String slug, String? ep, {DateTime? now}) {
    _forgetOld(now ?? DateTime.now());
    return _found[_key(slug, ep)]?.copies;
  }
}

// Whether data costs here: as Android says of the network (metered or not), and where it hasn't
// said, anything but Wi-Fi. Never on a computer. Always under Data Saver.
bool meteredNow() {
  final n = network.value;
  return n.dataSaver || (n.known ? n.metered : !app.downloads.onWifi);
}

// Android's Data Saver is on for Watcher on this network: as little data as it can, so nothing
// is asked for or tested ahead, the store ahead is small, smaller copies come first, and no
// download starts by itself.
bool dataSaverNow() => network.value.dataSaver;
