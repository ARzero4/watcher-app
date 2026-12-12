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
import 'package:watcher/design/tap.dart' show Tap;
import 'package:watcher/shell/router.dart';
import 'package:watcher/shell/settings_page.dart';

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

// One add-on of the person's own, on; what's sent is kept, and the list comes back as it was.
class _Addons implements Api {
  final sent = <Map<String, dynamic>>[];
  bool on = true;

  @override
  Future<Answer> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
  }) async {
    if (body != null) sent.add(body);
    if (body?['change'] == 'off') on = false;
    return Answer(
      http: 200,
      data: {
        'mine': [
          {
            'key': 'tio',
            'name': 'Torrentio',
            'enabled': on,
            'offers': ['stream'],
          },
        ],
        'recommended': [],
        'site': [],
      },
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

    // An icon's name where a pointer rests (Watcher's tooltips are material_ui's, which
    // find.byTooltip doesn't know).
    Finder tip(String message) =>
        find.byWidgetPredicate((w) => w is Tooltip && w.message == message);

    // A chip's words and count are one line of rich text ("Downloading 1").
    Finder chip(String label) => find.textContaining(label, findRichText: true);

    testWidgets('each title is looked up once, not again as the list redraws', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Film', 'paused'),
        _item('2', 'Another Film', 'paused'),
      ]);
      final asked = <String>[];
      await show(
        tester,
        DownloadsPage(
          router: AppRouter(),
          downloads: d,
          titleOf: (slug) {
            asked.add(slug);
            return null;
          },
        ),
      );
      expect(asked, hasLength(2));
      // As each second of a download redraws it.
      for (var i = 0; i < 3; i++) {
        d.notifyListeners();
        await tester.pump();
      }
      expect(asked, hasLength(2));
    });

    testWidgets('running and finished sit under their own chips', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Film', 'done'),
        _item('2', 'Another Film', 'paused'),
      ]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(chip('Downloading 1'), findsOneWidget);
      expect(chip('Downloaded 1'), findsOneWidget);
      expect(find.text('Queue'), findsNothing);
      // What's still coming shows first.
      expect(find.text('Another Film'), findsOneWidget);
      expect(find.text('A Film'), findsNothing);
      // One download has its own buttons: "all" would say the same thing again.
      expect(find.text('Pause all'), findsNothing);
      expect(find.text('Resume all'), findsNothing);
      // The quiet line: what's paused, and the room it takes.
      expect(find.textContaining('1 paused · '), findsOneWidget);
      await tester.ensureVisible(chip('Downloaded'));
      await tester.tap(chip('Downloaded'));
      await tester.pump();
      expect(find.text('A Film'), findsOneWidget);
      expect(find.text('Another Film'), findsNothing);
    });

    testWidgets('one Pause all or Resume all, only when it would do something', (tester) async {
      final d = await make(tester, [_item('1', 'One', 'paused'), _item('2', 'Two', 'failed')]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(find.text('Pause all'), findsNothing);
      expect(find.text('Resume all'), findsOneWidget);

      // Anything stopped is started first.
      d.items.first.state = DownloadState.downloading;
      d.notifyListeners();
      await tester.pump();
      expect(find.text('Pause all'), findsNothing);
      expect(find.text('Resume all'), findsOneWidget);

      d.items.last.state = DownloadState.queued;
      d.notifyListeners();
      await tester.pump();
      expect(find.text('Pause all'), findsOneWidget);
      expect(find.text('Resume all'), findsNothing);
    });

    // The toolbar at a phone's 360 with large text, at 412, a computer's 1366 and 1920, and a
    // TV's 960: one row, nothing over its edge, the gear in it.
    for (final (width, text) in [
      (360.0, 1.0),
      (360.0, 1.3),
      (360.0, 1.6),
      (412.0, 1.0),
      (1366.0, 1.0),
      (1920.0, 1.0),
    ]) {
      testWidgets('one toolbar row at $width, text $text', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final d = await make(tester, [
          _item('1', 'One', 'paused'),
          _item('2', 'Two', 'failed'),
          _item('3', 'A Film With A Rather Long Name', 'done'),
        ]);
        await show(
          tester,
          DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null),
          width: width,
        );
        final row = tester.getTopLeft(chip('Downloading')).dy;
        expect(tester.getTopLeft(chip('Downloaded')).dy, row);
        final gear = find.bySemanticsLabel('Download settings');
        expect(gear, findsOneWidget);
        final top = tester.getRect(find.byIcon(Icons.settings_outlined));
        expect((top.center.dy - tester.getCenter(chip('Downloading')).dy).abs(), lessThan(1));
        expect(top.right, lessThanOrEqualTo(width));
        // Every row's buttons in the one order: what it does next, then Remove.
        final resume = tester.getTopLeft(find.byIcon(Icons.download).first);
        final remove = tester.getTopLeft(find.byIcon(Icons.delete_outline).first);
        expect(resume.dx, lessThan(remove.dx));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the gear opens Settings › Downloads & data', (tester) async {
      final d = await make(tester, [_item('1', 'A Film', 'paused')]);
      final router = AppRouter()..go('/downloads');
      await show(tester, DownloadsPage(router: router, downloads: d, titleOf: (_) => null));
      expect(find.byIcon(Icons.tune), findsNothing);
      await tester.tap(find.byIcon(Icons.settings_outlined));
      expect(router.path, '/settings/data');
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
      expect(find.byIcon(Icons.delete_outline), findsOneWidget);
      expect(find.byIcon(Icons.arrow_upward), findsNothing);
      expect(
        tester.getTopLeft(find.byIcon(Icons.pause)).dx,
        lessThan(tester.getTopLeft(find.byIcon(Icons.delete_outline)).dx),
      );
      await tester.tap(find.byIcon(Icons.pause));
      await tester.pump();
      expect(d.items.single.state, DownloadState.paused);
      expect(find.bySemanticsLabel('Resume'), findsOneWidget);
    });

    testWidgets('a finished row has Play then Remove, as a running one has Pause then Remove', (
      tester,
    ) async {
      final d = await make(tester, [_item('1', 'A Film', 'done')]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      expect(
        tester.getTopLeft(find.byIcon(Icons.play_arrow)).dx,
        lessThan(tester.getTopLeft(find.byIcon(Icons.delete_outline)).dx),
      );
    });

    testWidgets('a series keeps its show and seasons, split by what is done', (tester) async {
      final d = await make(tester, [
        _item('1', 'A Show', 'done', ep: '1:1'),
        _item('2', 'A Show', 'done', ep: '2:1'),
        _item('3', 'A Show', 'paused', ep: '2:2'),
      ]);
      await show(tester, DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null));
      // Under each chip; the unfinished one opens by itself.
      expect(find.text('A Show'), findsOneWidget);
      expect(find.text('Episode 2'), findsOneWidget);
      expect(find.text('Episode 1'), findsNothing);
      // Remove all is behind the show's "⋯", not a button of its own.
      expect(find.text('Remove all'), findsNothing);
      await tester.tap(find.bySemanticsLabel('More for A Show'));
      await tester.pumpAndSettle();
      expect(find.text('Remove the episode'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.ensureVisible(chip('Downloaded'));
      await tester.tap(chip('Downloaded'));
      await tester.pump();
      expect(find.text('A Show'), findsOneWidget);
      await tester.tap(find.text('A Show'));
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
      // Icons with their names as tooltips, in place of words in boxes.
      expect(find.text('Resume'), findsNothing);
      expect(tip('Resume'), findsOneWidget);
      expect(tip('Remove'), findsOneWidget);
      expect(tip('Download settings'), findsOneWidget);
      expect(find.text('Download settings'), findsNothing);
      await tester.tap(chip('Downloaded'));
      await tester.pump();
      expect(tip('Play'), findsOneWidget);
      expect(tip('Show in folder'), findsOneWidget);
      expect(
        tester.getTopLeft(tip('Play')).dx,
        lessThan(tester.getTopLeft(tip('Show in folder')).dx),
      );
      expect(
        tester.getTopLeft(tip('Show in folder')).dx,
        lessThan(tester.getTopLeft(tip('Remove')).dx),
      );
      expect(find.textContaining('Swipe'), findsNothing);
    });
  });

  group('Settings', () {
    test('download settings are said plainly', () {
      final d = downloads([]);
      made.add(d);
      // How many at once, in how many parts and how fast are no longer choices, so not said.
      expect(downloadSummary(d), 'Where they’re saved');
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

  testWidgets('Add-ons: a switch turns one on and off, Check and Remove behind its "⋯"', (
    tester,
  ) async {
    final api = _Addons();
    await show(tester, AddonsPage(api: api), width: 360);
    await tester.pump();
    expect(find.text('Turn off'), findsNothing);
    expect(find.text('Check'), findsNothing);
    final toggle = find.ancestor(of: find.byType(SettingSwitch), matching: find.byType(Tap)).first;
    expect(tester.getSemantics(toggle), isSemantics(hasToggledState: true, isToggled: true));
    await tester.tap(toggle);
    await tester.pump();
    expect(api.sent.last, {
      'action': 'change',
      'keys': ['tio'],
      'change': 'off',
    });
    expect(tester.getSemantics(toggle), isSemantics(hasToggledState: true, isToggled: false));
    // Beside the name on a phone, not under it.
    expect(
      tester.getCenter(find.byType(SettingSwitch)).dy,
      closeTo(tester.getCenter(find.text('Torrentio')).dy, 32),
    );
    await tester.tap(find.bySemanticsLabel('More for Torrentio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(api.sent.last['change'], 'remove');
    expect(tester.takeException(), isNull);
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
