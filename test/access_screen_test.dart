import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/access/code_field.dart';

// Answers the code check as told, and counts how often it was asked.
class _Api implements Api {
  _Api(this.state);

  final String state;
  int checks = 0;

  @override
  Future<Answer> checkCode(String code, {bool reset = false}) async {
    checks++;
    return Answer(http: 200, data: {'state': state, 'days': 12});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('a code keeps only its own characters, in capitals, 16 at most', () {
    expect(cleanCode('k7qm-2hxp 9rta_w4nc'), 'K7QM2HXP9RTAW4NC');
    // I, L, O, 0 and 1 are never in a code.
    expect(cleanCode('IL0O1ABC'), 'ABC');
    expect(cleanCode('K7QM2HXP9RTAW4NCEXTRA'), 'K7QM2HXP9RTAW4NC');
    expect(showCode('K7QM2HXP9RTAW4NC'), 'K7QM-2HXP-9RTA-W4NC');
    expect(showCode('K7QM2H'), 'K7QM-2H');
  });

  // Scrolled into view first, as the form can be taller than the screen.
  Future<void> press(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.pump();
    await tester.tap(find.text(text));
    await tester.pump();
  }

  Future<_Api> open(WidgetTester tester, String state) async {
    final api = _Api(state);
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccessScreen(api: api, pointer: ValueNotifier<Offset?>(null), onSignedIn: () {}),
        ),
      ),
    );
    return api;
  }

  testWidgets('sign in comes first; an invite goes code, then account', (tester) async {
    final api = await open(tester, 'valid');
    expect(find.text('Welcome back.'), findsOneWidget);
    await press(tester, 'I have an invite');
    expect(find.text('You’re invited.'), findsOneWidget);
    // A pasted code, any case, with its dashes: checked once all 16 are in.
    await tester.enterText(find.byType(TextField).first, 'k7qm-2hxp-9rta-w4nc');
    await tester.pump();
    await tester.pump();
    expect(api.checks, 1);
    expect(find.text('Valid for 12 more days'), findsOneWidget);
    await press(tester, 'Continue');
    expect(find.text('Choose your account.'), findsOneWidget);
    expect(find.text('Invite K7QM-2HXP-9RTA-W4NC'), findsOneWidget);
    // The rules say when they're met.
    await tester.enterText(find.byType(TextField).at(1), 'shortpw');
    await tester.pump();
    expect(find.text('7 of at least 10 characters'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(1), 'correct horse');
    await tester.pump();
    expect(find.text('Long enough'), findsOneWidget);
    // Back goes to the code, then to sign in.
    await press(tester, 'Back');
    expect(find.text('You’re invited.'), findsOneWidget);
    await press(tester, 'Back to sign in');
    expect(find.text('Welcome back.'), findsOneWidget);
  });

  testWidgets('a used code says so, and Continue stays closed', (tester) async {
    await open(tester, 'used');
    await press(tester, 'I have an invite');
    await tester.enterText(find.byType(TextField).first, 'K7QM2HXP9RTAW4NC');
    await tester.pump();
    await tester.pump();
    expect(find.text('This code has been used. Ask for a new one.'), findsOneWidget);
    await press(tester, 'Continue');
    expect(find.text('You’re invited.'), findsOneWidget);
  });
}
