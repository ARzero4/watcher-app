// Display titles are balanced across their lines without ever breaking a word, and a word too
// long for the space makes the title smaller instead. The test font gives every letter a width
// equal to the font size.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/home/widgets.dart';

void main() {
  Future<(double, double)> place(WidgetTester tester, String text, double width) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: width,
            child: Balanced(text, style: const TextStyle(fontSize: 10)),
          ),
        ),
      ),
    );
    final box = tester.renderObject<RenderBox>(find.byType(Text));
    final shown = tester.widget<Text>(find.byType(Text)).style!.fontSize!;
    return (box.size.width, shown);
  }

  testWidgets('balancing never breaks a word in two', (tester) async {
    // "Paradise" is 80 wide; balancing alone would have stopped at "The Pa / radise".
    final (width, size) = await place(tester, 'The Paradise', 115);
    expect(width, greaterThanOrEqualTo(80));
    expect(size, 10);
  });

  testWidgets('a word wider than the space makes the title smaller', (tester) async {
    final (width, size) = await place(tester, 'Supercalifragilistic', 100);
    expect(size, lessThan(10));
    expect(width, lessThanOrEqualTo(100));
  });
}
