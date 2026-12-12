import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/shell/requests.dart';

data.Title series(int? seasons) => data.Title(
  slug: 'dark-2017',
  title: 'Dark',
  year: 2017,
  type: 'series',
  genres: const [],
  runtime: 50,
  episodes: 26,
  director: const [],
  cast: const [],
  poster: null,
  seasons: seasons,
);

data.Season season(int n, {bool empty = false}) =>
    data.Season(n, empty ? const [] : [const data.Episode(1, 'One', null, null, null)]);

void main() {
  test('a request reads as the service sends it', () {
    final r = TitleRequest.from({
      'id': 'r1',
      'kind': 'series',
      'imdb': 'tt5753856',
      'name': 'Dark',
      'year': 2017,
      'season': 3,
      'status': 'declined',
      'reply': 'No copy yet.',
      'told': false,
    });
    expect(r.label, 'Dark (2017) · Season 3');
    expect(r.added, isFalse);
    expect(TitleRequest.from({'id': 'r2', 'imdb': 'tt1', 'status': 'added'}).label, 'tt1');
    expect(TitleRequest.from({'id': 'r2', 'status': 'added'}).added, isTrue);
  });

  test('a series lacks the seasons its details count but its episodes don’t have', () {
    expect(MissingSeasons.of(series(3), [season(1), season(2), season(3)]), isEmpty);
    expect(MissingSeasons.of(series(4), [season(1), season(3)]), [2, 4]);
    expect(MissingSeasons.of(series(2), [season(1), season(2, empty: true)]), [2]);
    expect(MissingSeasons.of(series(null), [season(1)]), isEmpty);
  });

  test('a search’s words give the name, and a year among them', () {
    expect(searchAsk('  heat   1995 '), ('heat', 1995));
    expect(searchAsk('The Bear'), ('The Bear', null));
    expect(searchAsk('1917'), ('1917', null));
    expect(searchAsk('blade runner 2049'), ('blade runner', 2049));
  });

  testWidgets(
    'asking starts on Film, needs a name, sends what was given, and says what went wrong',
    (tester) async {
      final sent = <Map<String, Object?>>[];
      var answer = const Answer(http: 429);
      bool? closed;
      Future<Answer> send({
        required String kind,
        String? imdb,
        String? name,
        int? year,
        int? season,
        String? note,
      }) async {
        sent.add({'kind': kind, 'imdb': imdb, 'name': name, 'year': year, 'note': note});
        return answer;
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    closed = await showDialog<bool>(
                      context: context,
                      builder: (_) => Dialog(
                        child: SingleChildScrollView(
                          child: AskForm(name: 'heat', year: 1995, send: send),
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Film is chosen to begin with, and Series can be chosen instead.
      await tester.tap(find.text('Series'));
      await tester.pump();
      await tester.tap(find.text('Film'));
      await tester.pump();
      // Nothing goes without a name.
      await tester.enterText(find.byType(TextField).first, '');
      await tester.tap(find.text('Ask'));
      await tester.pump();
      expect(sent, isEmpty);
      await tester.enterText(find.byType(TextField).first, 'heat');
      await tester.enterText(find.byType(TextField).last, 'the Mann one');
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(sent.single, {
        'kind': 'movie',
        'imdb': null,
        'name': 'heat',
        'year': 1995,
        'note': 'the Mann one',
      });
      expect(find.textContaining('a lot of asking'), findsOneWidget);
      expect(closed, isNull);

      answer = const Answer(http: 201);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
    },
  );

  testWidgets('missing seasons are ticked in one form, each asked for apart', (tester) async {
    final seasons = <int?>[];
    var answer = const Answer(http: 201);
    bool? closed;
    Future<Answer> send({
      required String kind,
      String? imdb,
      String? name,
      int? year,
      int? season,
      String? note,
    }) async {
      seasons.add(season);
      return season == 4 ? answer : const Answer(http: 201);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  closed = await showDialog<bool>(
                    context: context,
                    builder: (_) => Dialog(
                      child: SingleChildScrollView(
                        child: AskForm(
                          kind: 'series',
                          imdb: 'tt5753856',
                          name: 'Dark',
                          year: 2017,
                          seasons: const [2, 4, 5],
                          send: send,
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // All ticked to start with; one let go.
    expect(find.text('Season 2'), findsOneWidget);
    expect(find.text('Season 4'), findsOneWidget);
    await tester.tap(find.text('Season 5'));
    await tester.pump();
    // One that fails stops there; asking again doesn't ask twice for one already sent.
    answer = const Answer(http: 429);
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(seasons, [2, 4]);
    expect(closed, isNull);
    answer = const Answer(http: 201);
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(seasons, [2, 4, 4]);
    expect(closed, isTrue);
  });
}
