import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tokens.dart' as tokens;
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/streams_ahead.dart';
import 'package:watcher/title/ask_ahead.dart';

data.Title film(String slug) => data.Title(
  slug: slug,
  title: slug,
  year: 2026,
  type: 'movie',
  genres: const [],
  runtime: 120,
  episodes: null,
  director: const [],
  cast: const [],
  poster: null,
);

void main() {
  group('AskQueue', () {
    test('runs two at a time, the next once one is done', () async {
      final q = AskQueue();
      final gates = {for (final k in 'abc'.split('')) k: Completer<void>()};
      final started = <String>[];
      for (final k in 'abc'.split('')) {
        q.add(k, () {
          started.add(k);
          return gates[k]!.future;
        });
      }
      expect(started, ['a', 'b']);
      expect(q.waiting, ['c']);
      gates['a']!.complete();
      await pumpEventQueue();
      expect(started, ['a', 'b', 'c']);
    });

    test('a fast run along a row keeps only the latest few, newest first', () async {
      final q = AskQueue();
      final gate = Completer<void>();
      final started = <String>[];
      for (var i = 0; i < 30; i++) {
        q.add('p$i', () {
          started.add('p$i');
          return gate.future;
        });
      }
      expect(started, ['p0', 'p1']);
      expect(q.waiting, ['p28', 'p29'], reason: 'the 26 passed over are never asked');
      q.drop('p28');
      gate.complete();
      await pumpEventQueue();
      expect(started, ['p0', 'p1', 'p29']);
    });

    test('in order when asked, and the same key is asked once', () async {
      final q = AskQueue(most: 1, keep: 4, newestFirst: false);
      final started = <String>[];
      final gate = Completer<void>();
      for (final k in ['a', 'b', 'a', 'c', 'b']) {
        q.add(k, () {
          started.add(k);
          return gate.future;
        });
      }
      expect(q.waiting, ['b', 'c']);
      gate.complete();
      await pumpEventQueue();
      expect(started, ['a', 'b', 'c']);
    });

    test('an ask that throws or fails lets its place go', () async {
      final q = AskQueue(most: 1);
      final started = <String>[];
      q.add('a', () => throw StateError('no'));
      q.add('b', () => Future.error(StateError('no')));
      q.add('c', () async => started.add('c'));
      await pumpEventQueue();
      expect(started, ['c']);
      expect(q.running, isEmpty);
    });
  });

  group('listIn', () {
    testWidgets('done once StreamsAhead has the list, or after the longest wait', (tester) async {
      final movie = film('list-in-film');
      final answer = Completer<StreamAnswer>();
      StreamsAhead.askWith(() => answer.future, movie, null, test: false);
      var done = false;
      unawaited(listIn(movie.slug, null).then((_) => done = true));
      await tester.pump(const Duration(seconds: 1));
      expect(done, isFalse);
      answer.complete(const StreamAnswer(streams: []));
      await tester.pump();
      expect(done, isTrue);
      expect(StreamsAhead.take(movie.slug, null), isNotNull, reason: 'Play takes the same answer');

      // One that never comes holds its place no longer than listWaitsAtMost.
      var gaveUp = false;
      unawaited(listIn('never-film', null).then((_) => gaveUp = true));
      await tester.pump(listWaitsAtMost - const Duration(milliseconds: 1));
      expect(gaveUp, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(gaveUp, isTrue);
    });
  });

  group('PosterAsk', () {
    tearDown(() => tokens.handheld = false);

    testWidgets('with a pointer or a remote, asks at once', (tester) async {
      final ask = PosterAsk();
      ask.rest(film('pointed'), true);
      expect(posterAsks.started.last, 'pointed');
      await tester.pump();
      ask.dispose();
    });

    testWidgets('on a phone, only once a poster has been rested on a moment', (tester) async {
      tokens.handheld = true;
      final before = posterAsks.started.length;
      final passed = PosterAsk()..rest(film('passed'), true);
      await tester.pump(posterAsksAfter ~/ 2);
      passed.rest(film('passed'), false);
      final rested = PosterAsk()..rest(film('rested'), true);
      await tester.pump(posterAsksAfter ~/ 2);
      expect(posterAsks.started.length, before, reason: 'a finger passing over asks nothing');
      await tester.pump(posterAsksAfter ~/ 2);
      expect(posterAsks.started.last, 'rested');
      expect(posterAsks.started.length, before + 1);
      passed.dispose();
      rested.dispose();
    });
  });
}
