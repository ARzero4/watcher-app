// Downloads, Settings, Add-ons and Sign in at a phone's width, with a computer's beside them
// where they differ. Nothing here reaches the internet.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/browse/addons_page.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/downloads_page.dart';
import 'package:watcher/shell/router.dart';
import 'package:watcher/shell/settings_page.dart';
import 'package:watcher/shell/year_page.dart';

// Answers the add-ons page with an empty list, and nothing else.
class _Api implements Api {
  @override
  Future<Answer> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
  }) async => const Answer(http: 200, data: {'mine': [], 'recommended': [], 'site': []});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _item(String id, String title, String state, {String? ep}) => {
  'id': id,
  'slug': title.toLowerCase().replaceAll(' ', '-'),
  'title': title,
  'label': ep == null ? '1080p' : 'Season ${ep.split(':').first}, episode ${ep.split(':').last}',
  // Nothing listens there; nothing here is queued, so nothing asks.
  'url': 'http://127.0.0.1:1/$id.mkv',
  'kind': 'file',
  'file': '${Directory.systemTemp.path}/watcher-phone-test-$id.mkv',
  'ep': ?ep,
  'state': state,
  'total': 1000000,
  'received': state == 'done' ? 1000000 : 400000,
};

void main() {
  late Directory folder;
  final made = <Downloads>[];

  Downloads downloads(List<Map<String, Object?>> items) {
    final list = File('${folder.path}/downloads-${made.length}.json')
      ..writeAsStringSync(jsonEncode({'items': items}));
    return Downloads(list);
  }

  // Made outside the test's fake clock, so the list's once-a-second tick never holds it open.
  Future<Downloads> make(WidgetTester tester, List<Map<String, Object?>> items) async {
    final d = (await tester.runAsync(() async => downloads(items)))!;
    made.add(d);
    return d;
  }

  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-phone-'));
  tearDown(() {
    for (final d in made) {
      d.dispose();
    }
    made.clear();
    folder.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester tester, Widget page, {double width = 412}) async {
    tester.view.physicalSize = Size(width, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: page)),
      ),
    );
    await tester.pump();
  }

  group('Downloads', () {
    testWidgets('empty: says where Download is, and offers a way there', (tester) async {
      final d = await make(tester, []);
      final router = AppRouter()..go('/downloads');
      // Wide enough for the test font, whose letters are all a full square.
      await show(
        tester,
        DownloadsPage(router: router, downloads: d, titleOf: (_) => null),
        width: 600,
      );
      final said = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' ');
      expect(said, contains('Choose Download on a film or show’s page'));
      expect(said, isNot(contains('..')));
      expect(find.text('Downloading'), findsNothing);
      await tester.tap(find.text('Find something to watch'));
      expect(router.path, '/');
    });

    testWidgets('running and finished sit in their own groups', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Film', 'done'),
        _item('2', 'Another Film', 'paused'),
      ]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(find.text('Downloading'), findsOneWidget);
      expect(find.text('Downloaded'), findsOneWidget);
      expect(find.text('Queue'), findsNothing);
      expect(find.textContaining('Nothing downloading'), findsNothing);
      // One download has its own buttons: "all" would say the same thing again.
      expect(find.text('Pause all'), findsNothing);
      expect(find.text('Resume all'), findsNothing);
      // Above "Downloaded", in order.
      expect(
        tester.getTopLeft(find.text('Another Film')).dy,
        lessThan(tester.getTopLeft(find.text('Downloaded')).dy),
      );
      expect(
        tester.getTopLeft(find.text('A Film')).dy,
        greaterThan(tester.getTopLeft(find.text('Downloaded')).dy),
      );
    });

    testWidgets('Pause all and Resume all only when they would do something', (tester) async {
      final d = await make(tester, [_item('1', 'One', 'paused'), _item('2', 'Two', 'failed')]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(find.text('Pause all'), findsNothing);
      expect(find.text('Resume all'), findsOneWidget);

      d.items.first.state = DownloadState.downloading;
      d.notifyListeners();
      await tester.pump();
      expect(find.text('Pause all'), findsOneWidget);
      expect(find.text('Resume all'), findsOneWidget);
    });

    testWidgets('a phone plays a finished row on a tap', (tester) async {
      final d = await make(tester, [_item('1', 'A Film', 'done')]);
      final router = AppRouter()..go('/downloads');
      await show(tester, DownloadsPage(router: router, downloads: d, titleOf: (_) => null));
      expect(find.text('Play'), findsNothing);
      expect(find.text('Remove'), findsNothing);
      await tester.tap(find.text('A Film'));
      expect(router.path, '/watch/a-film');
    });

    testWidgets('a phone removes a row with a swipe, after asking', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Film', 'done'),
        _item('2', 'Another Film', 'done'),
      ]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));

      // Cancelled, it stays.
      await tester.drag(find.text('A Film'), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(find.text('Remove A Film?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(d.items.map((i) => i.title), ['A Film', 'Another Film']);
      expect(find.text('A Film'), findsOneWidget);

      await tester.drag(find.text('A Film'), const Offset(-400, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keep the file'));
      await tester.pumpAndSettle();
      expect(d.items.map((i) => i.title), ['Another Film']);
      expect(find.text('A Film'), findsNothing);
    });

    testWidgets('a running row on a phone keeps small pause and remove buttons', (tester) async {
      final d = await make(tester, [_item('1', 'A Film', 'downloading')]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(find.byIcon(Icons.pause), findsOneWidget);
      expect(find.byIcon(Icons.close), findsOneWidget);
      expect(find.byIcon(Icons.arrow_upward), findsNothing);
      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();
      expect(d.items.single.state, DownloadState.paused);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    });

    testWidgets('a series keeps its show and seasons, split by what is done', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Show', 'done', ep: '1:1'),
        _item('2', 'A Show', 'done', ep: '2:1'),
        _item('3', 'A Show', 'paused', ep: '2:2'),
      ]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      // Once under each group; the unfinished one opens by itself.
      expect(find.text('A Show'), findsNWidgets(2));
      expect(find.text('Episode 2'), findsOneWidget);
      expect(find.text('Episode 1'), findsNothing);
      await tester.tap(find.text('A Show').last);
      await tester.pump();
      expect(find.text('Episode 1'), findsNWidgets(2));
      // The finished ones span two seasons, so they're under each.
      expect(find.text('Season 1'), findsOneWidget);
      expect(find.text('Season 2'), findsOneWidget);
    });

    testWidgets('a computer keeps its buttons', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Film', 'done'),
        _item('2', 'Another Film', 'paused'),
      ]);
      await show(
        tester,
        DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null),
        width: 1280,
      );
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      expect(find.text('Remove'), findsNWidgets(2));
      expect(find.text('Download settings'), findsOneWidget);
      expect(find.textContaining('Swipe'), findsNothing);
    });
  });

  group('Settings', () {
    test('download settings are said plainly', () {
      final d = downloads([]);
      made.add(d);
      // How many at once, and in how many parts, are no longer choices, so not said.
      expect(downloadSummary(d), 'No speed limit');
      d.setSettings(limit: 5 * 1024 * 1024, smart: true);
      expect(downloadSummary(d), 'Up to 5 MB/s, next episodes by themselves');
    });

    testWidgets('the version is said once', (tester) async {
      await show(tester, const AboutCard(version: '1.0.6'));
      expect(find.text('Version 1.0.6'), findsOneWidget);
      expect(find.textContaining('Version Version'), findsNothing);
      expect(find.textContaining('Version:'), findsNothing);
    });

    testWidgets('the version is plain text: no hidden diagnostic behind a tap', (tester) async {
      await show(tester, const AboutCard(version: '1.0.6'));
      await tester.tap(find.text('Version 1.0.6'));
      await tester.pump();
      expect(find.textContaining('pictures'), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget, reason: 'Licences alone opens');
    });

    test('the year in review is offered in December and January, of the year just gone', () {
      expect(yearReviewDue(DateTime(2026, 12, 9)), isTrue);
      expect(yearReviewDue(DateTime(2027, 1, 20)), isTrue);
      expect(yearReviewDue(DateTime(2027, 2, 1)), isFalse);
      expect(yearReviewDue(DateTime(2026, 11, 30)), isFalse);
      expect(yearReviewed(DateTime(2026, 12, 9)), 2026);
      expect(yearReviewed(DateTime(2027, 1, 20)), 2026);
    });

    testWidgets('a box is 16 clear of each side of a narrow phone', (tester) async {
      late double narrow, wide;
      await show(
        tester,
        Builder(
          builder: (context) {
            narrow = dialogWidth(context);
            wide = dialogWidth(context, 480);
            return const SizedBox();
          },
        ),
        width: 360,
      );
      expect(narrow, 328);
      expect(wide, 328);
      await show(
        tester,
        Builder(
          builder: (context) {
            narrow = dialogWidth(context);
            return const SizedBox();
          },
        ),
        width: 1200,
      );
      expect(narrow, 420);
    });
  });

  testWidgets('Add-ons: Add stands as tall as the address box', (tester) async {
    await show(tester, AddonsPage(api: _Api()));
    await tester.pump();
    final box = find.ancestor(of: find.byType(TextField), matching: find.byType(Container)).first;
    final add = find.ancestor(of: find.text('Add'), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(add).height, tester.getSize(box).height);
    expect(tester.getTopLeft(add).dy, tester.getTopLeft(box).dy);
  });

  group('Sign in', () {
    Future<double> button(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccessScreen(
              api: _Api(),
              pointer: ValueNotifier<Offset?>(null),
              onSignedIn: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      final done = find.ancestor(of: find.text('Sign in'), matching: find.byType(Container));
      return tester.getSize(done.first).width;
    }

    testWidgets('across the screen on a phone', (tester) async {
      final field = await button(tester, 412);
      final name = find.ancestor(
        of: find.byType(TextField).first,
        matching: find.byType(Container),
      );
      expect(field, tester.getSize(name.first).width);
    });

    testWidgets('the width of the form on a computer, in a narrow column', (tester) async {
      final done = await button(tester, 1280);
      final name = find.ancestor(
        of: find.byType(TextField).first,
        matching: find.byType(Container),
      );
      expect(done, tester.getSize(name.first).width);
      expect(done, lessThanOrEqualTo(480));
    });
  });
}
