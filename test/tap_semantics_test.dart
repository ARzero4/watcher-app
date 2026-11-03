import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/tap.dart';

void main() {
  testWidgets('a labelled button is read once, by its label', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: Tap(
            label: 'Downloads, 2',
            onTap: () {},
            builder: (_, _) => const Text('2'),
          ),
        ),
      ),
    );
    final node = tester.getSemantics(find.byType(Tap));
    expect(node.label, 'Downloads, 2');
    expect(find.bySemanticsLabel('2'), findsNothing);
    semantics.dispose();
  });

  testWidgets('an unlabelled button is read by its text', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: Tap(onTap: () {}, builder: (_, _) => const Text('Play')),
        ),
      ),
    );
    expect(find.bySemanticsLabel('Play'), findsOneWidget);
    semantics.dispose();
  });
}
