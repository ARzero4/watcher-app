// The pages that are one column on a computer (Settings, Downloads, Controls, Requests) share one
// rule: 960 across in the middle of the window, their text starting at its left, and a few stars
// in the black beside it and under it, never behind the column. Add-ons keeps its address box and
// its button at the one control height. Nothing here reaches the internet.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/browse/addons_page.dart';
import 'package:watcher/design/empty_state.dart';
import 'package:watcher/design/stars.dart';
import 'package:watcher/design/tap.dart' show controlHeight;
import 'package:watcher/design/tokens.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/downloads_page.dart';
import 'package:watcher/shell/controls_page.dart';
import 'package:watcher/shell/router.dart';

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

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-column-'));
  tearDown(() {
    onTv = false;
    folder.deleteSync(recursive: true);
  });

  Future<void> show(WidgetTester tester, Size size, Widget page) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: page)),
      ),
    );
    await tester.pump();
  }

  for (final (name, size, tv) in [
    ('1366x768', const Size(1366, 768), false),
    ('1920x1080', const Size(1920, 1080), false),
    ('TV', const Size(960, 540), true),
  ]) {
    // Where the column's left edge is: in the middle at 960 wide, or at the margin on a TV.
    double left(double w) => w >= 960 + 2 * gutter(w) ? (w - 960) / 2 : gutter(w);

    testWidgets('Controls at $name: the one column, its text at the left', (tester) async {
      onTv = tv;
      await show(tester, size, const ControlsPage(here: ControlsFor.computer, pad: false));
      final heading = tester.getTopLeft(find.text('Controls'));
      expect(heading.dx, moreOrLessEquals(left(size.width), epsilon: 0.5));
      final part = tester.getTopLeft(find.text('Keyboard, while browsing'));
      expect(part.dx, heading.dx);
      // Stars only beside the column (its gutters too) or under it, never over it.
      expect(find.byType(StarField), findsOneWidget);
      final g = gutter(size.width);
      final sky = tester.renderObject<RenderSky>(find.byType(Sky));
      final column = sky.childRect!.shift(sky.localToGlobal(Offset.zero));
      for (final s in sky.stars) {
        final at = sky.localToGlobal(s.at);
        final beside = at.dx < heading.dx - g || at.dx > heading.dx + 960 + g;
        expect(beside || at.dy > column.bottom, isTrue, reason: '$at, the column $column');
      }
    });

    testWidgets('Downloads at $name: the one column, an empty state with stars', (tester) async {
      onTv = tv;
      final d = (await tester.runAsync(() async {
        final list = File('${folder.path}/d.json')..writeAsStringSync(jsonEncode({'items': []}));
        return Downloads(list);
      }))!;
      addTearDown(d.dispose);
      await show(
        tester,
        size,
        DownloadsPage(router: AppRouter(), downloads: d, titleOf: (_) => null),
      );
      final heading = tester.getTopLeft(find.text('Downloads'));
      expect(heading.dx, moreOrLessEquals(left(size.width), epsilon: 0.5));
      expect(find.byType(EmptyState), findsOneWidget);
      final empty = tester.getRect(find.byType(EmptyState));
      expect(empty.left, moreOrLessEquals(heading.dx, epsilon: 0.5));
      expect(empty.width, moreOrLessEquals(size.width - 2 * left(size.width), epsilon: 0.5));
      expect(
        find.descendant(of: find.byType(EmptyState), matching: find.byType(StarField)),
        findsOneWidget,
      );
    });
  }

  for (final (name, width, tv) in [('computer', 1366.0, false), ('TV', 960.0, true)]) {
    testWidgets('Add-ons on a $name: the box and Add at the one control height', (tester) async {
      onTv = tv;
      await show(tester, Size(width, 768), AddonsPage(api: _Api()));
      await tester.pump();
      final box = find.ancestor(of: find.byType(TextField), matching: find.byType(Container)).first;
      final add = find.ancestor(of: find.text('Add'), matching: find.byType(AnimatedContainer));
      expect(tester.getSize(box).height, controlHeight);
      expect(tester.getSize(add.first).height, controlHeight);
      expect(tester.getTopLeft(add.first).dy, tester.getTopLeft(box).dy);
    });
  }
}
