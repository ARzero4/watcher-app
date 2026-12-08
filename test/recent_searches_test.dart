// Recent searches, kept on this device, and the panel that offers them under the search box.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/recent_searches.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';

void main() {
  test('newest first, eight at most, one entry for a search that grew, kept on the device', () {
    final folder = Directory.systemTemp.createTempSync('watcher-searches-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/searches.json');
    final r = RecentSearches(file);
    r.add('dar');
    r.add('dark');
    expect(r.words, ['dark']);
    r.add('heat');
    r.add('DARK');
    expect(r.words, ['DARK', 'heat']);
    r.add('x');
    expect(r.words, hasLength(2));
    for (var i = 0; i < 10; i++) {
      r.add('film $i');
    }
    expect(r.words, hasLength(8));
    expect(r.words.first, 'film 9');
    expect(RecentSearches(file).words, r.words);
    r.remove('film 9');
    r.clear();
    expect(RecentSearches(file).words, isEmpty);
  });

  testWidgets('an empty box with the cursor offers the recent searches', (tester) async {
    final router = AppRouter();
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 300, child: SearchBox(router: router)),
          ),
        ),
      ),
    );
    // A search that rests for a moment is remembered.
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'dune');
    await tester.pump(searchPause);
    await tester.pump(const Duration(seconds: 3));
    await tester.enterText(find.byType(TextField), '');
    await tester.pump(searchPause);
    await tester.pump();
    expect(find.text('Recent searches'), findsOneWidget);
    await tester.tap(find.text('dune'));
    await tester.pump(searchPause);
    expect(router.here.toString(), '/all?q=dune');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
  });
}
