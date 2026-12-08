import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/shell/account_card.dart';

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
}
