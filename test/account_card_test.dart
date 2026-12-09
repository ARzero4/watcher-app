import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/account_card.dart';
import 'package:watcher/shell/dialog_buttons.dart';

void main() {
  testWidgets('a new password needs the current one and 10 characters, and says what went wrong', (
    tester,
  ) async {
    final asked = <(String, String)>[];
    var answer = const Answer(
      http: 400,
      data: {
        'error': {'code': 'BAD_CREDENTIALS', 'message': 'That isn’t your current password.'},
      },
    );
    bool? closed;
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
                      child: PasswordForm(
                        change: (current, password) async {
                          asked.add((current, password));
                          return answer;
                        },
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
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'old one');
    await tester.enterText(fields.at(1), 'too short');
    await tester.pump();
    // Nine characters: not sent.
    await tester.tap(find.text('Change password').last);
    await tester.pump();
    expect(asked, isEmpty);
    await tester.enterText(fields.at(1), 'long enough now');
    await tester.pump();
    await tester.tap(find.text('Change password').last);
    await tester.pumpAndSettle();
    expect(asked, [('old one', 'long enough now')]);
    expect(find.text('That isn’t your current password.'), findsOneWidget);
    expect(closed, isNull, reason: 'still open');
    // Right this time: the form closes, saying it changed.
    answer = const Answer(http: 200);
    await tester.tap(find.text('Change password').last);
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });

  for (final (size, tv) in [
    (const Size(1366, 768), false),
    (const Size(1920, 1080), false),
    (const Size(960, 540), true),
  ]) {
    testWidgets('Sign out asks first: [Cancel] [Sign out] side by side at the right, $size', (
      tester,
    ) async {
      onTv = tv;
      addTearDown(() => onTv = false);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: AccountCard(now: DateTime(2026, 6, 1))),
          ),
        ),
      );
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(find.text('Sign out?'), findsOneWidget);
      final cancel = tester.getRect(find.widgetWithText(DialogButton, 'Cancel'));
      final out = tester.getRect(find.widgetWithText(DialogButton, 'Sign out'));
      // Side by side, the thing asked for last, each as wide as its words.
      expect(cancel.top, out.top);
      expect(cancel.right, lessThan(out.left));
      expect(out.left - cancel.right, Space.s3);
      expect(cancel.height, tv ? 48 : 44);
      expect(out.width, lessThan(200));
      // At the right of the box, in line with its words' right edge.
      final words = tester.getRect(find.textContaining('Your list and where you stopped'));
      expect(out.right, moreOrLessEquals(words.right, epsilon: 2));
      expect(cancel.left, greaterThan(words.left));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Sign out?'), findsNothing);
    });
  }
}
