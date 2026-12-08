// The header's search box keeps its words and its cursor however the header around it changes,
// and searches once the typing pauses.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';

void main() {
  bool typingInBox() => FocusManager.instance.primaryFocus?.debugLabel == 'search';

  Widget page(AppRouter router, {bool raised = false, bool narrow = false}) {
    final box = SizedBox(width: 300, child: SearchBox(router: router));
    return MaterialApp(
      home: Material(
        child: Frosted(
          raised: raised,
          // The narrower header puts the box in a column instead of a row.
          child: narrow
              ? Column(mainAxisSize: MainAxisSize.min, children: [box])
              : Row(mainAxisSize: MainAxisSize.min, children: [box]),
        ),
      ),
    );
  }

  testWidgets('the box keeps the cursor as the page scrolls and the window narrows', (
    tester,
  ) async {
    final router = AppRouter();
    await tester.pumpWidget(page(router));
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'dark');
    await tester.pump(searchPause);
    expect(router.here.toString(), '/all?q=dark');
    expect(typingInBox(), isTrue);

    // The page scrolls: the header frosts over it.
    await tester.pumpWidget(page(router, raised: true));
    expect(typingInBox(), isTrue);
    await tester.pumpWidget(page(router));
    expect(typingInBox(), isTrue);

    // The window narrows past the point where the header takes two rows: a new box, the same
    // words, the cursor back in it.
    await tester.pumpWidget(page(router, narrow: true));
    await tester.pump();
    expect(typingInBox(), isTrue);
    expect(find.text('dark'), findsOneWidget);

    // A space typed at the end stays, though the address has no use for it.
    await tester.enterText(find.byType(TextField), 'dark ');
    await tester.pump(searchPause);
    await tester.pumpWidget(page(router, raised: true, narrow: true));
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'dark ');

    await tester.enterText(find.byType(TextField), '');
    await tester.pump(searchPause);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
  });

  testWidgets('a search waits for a pause in the typing', (tester) async {
    final router = AppRouter();
    var moves = 0;
    router.addListener(() => moves++);
    await tester.pumpWidget(page(router));
    await tester.tap(find.byType(TextField));
    for (final words in ['s', 'st', 'sta', 'star']) {
      await tester.enterText(find.byType(TextField), words);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(moves, 0);
    expect(typingSearch, isTrue);
    await tester.pump(searchPause);
    expect(moves, 1);
    expect(router.here.toString(), '/all?q=star');
    // Going Back shows the search before.
    router.back();
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
  });
}
