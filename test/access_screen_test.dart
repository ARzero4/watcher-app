import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/access/code_field.dart';
import 'package:watcher/access/invite_link.dart';
import 'package:watcher/access/last_username.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/wordmark.dart';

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

  // What signing in answers.
  Answer signInAnswer = const Answer(http: 0);
  String? signedInAs;

  @override
  Future<Answer> signIn(String name, String password) async {
    signedInAs = name;
    return signInAnswer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (max(la, lb) + 0.05) / (min(la, lb) + 0.05);
}

void main() {
  test('a code keeps only its own characters, in capitals, 16 at most', () {
    expect(cleanCode('k7qm-2hxp 9rta_w4nc'), 'K7QM2HXP9RTAW4NC');
    // I, L, O, 0 and 1 are never in a code.
    expect(cleanCode('IL0O1ABC'), 'ABC');
    expect(cleanCode('K7QM2HXP9RTAW4NCEXTRA'), 'K7QM2HXP9RTAW4NC');
    expect(showCode('K7QM2HXP9RTAW4NC'), 'K7QM-2HXP-9RTA-W4NC');
    expect(showCode('K7QM2H'), 'K7QM-2H');
    // A code inside a message or a link is found, and the message's words are left out.
    expect(findCode('Your Watcher invite code: k7qm-2hxp-9rta-w4nc (one use)'), 'K7QM2HXP9RTAW4NC');
    expect(findCode('https://watcher.abhiman.dev/invite/K7QM2HXP9RTAW4NC'), 'K7QM2HXP9RTAW4NC');
    expect(findCode('K7QM 2HXP 9RTA W4NC'), 'K7QM2HXP9RTAW4NC');
    expect(findCode('no code here at all, just words'), isNull);
  });

  // Scrolled into view first, as the form can be taller than the screen.
  Future<void> press(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.pump();
    await tester.tap(find.text(text));
    await tester.pump();
  }

  Future<_Api> open(
    WidgetTester tester,
    String state, {
    Size size = const Size(412, 915),
    double text = 1,
    LastUsername? remembered,
    bool offline = false,
    bool clipboard = false,
    VoidCallback? onSignedIn,
  }) async {
    final api = _Api(state);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccessScreen(
            api: api,
            pointer: ValueNotifier<Offset?>(null),
            onSignedIn: onSignedIn ?? () {},
            remembered: remembered,
            offline: () async => offline,
            clipboardHasText: clipboard ? () async => true : null,
          ),
        ),
      ),
    );
    await tester.pump();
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

  test('messages say what happened and what to do', () {
    expect(accessMessage(const Answer(http: 0), offline: true), contains('offline'));
    expect(accessMessage(const Answer(http: 0)), startsWith('Can’t reach Watcher'));
    expect(
      accessMessage(const Answer(http: 429, retryAfter: Duration(seconds: 90))),
      'Too many tries. Try again in 2 minutes.',
    );
    expect(
      accessMessage(const Answer(http: 429, retryAfter: Duration(seconds: 20))),
      'Too many tries. Try again in 1 minute.',
    );
    expect(accessMessage(const Answer(http: 429)), 'Too many tries. Try again in a few minutes.');
    expect(accessMessage(const Answer(http: 503)), contains('busy'));
    const held = Answer(
      http: 403,
      data: {
        'error': {
          'code': 'DEVICE_LIMIT',
          'message': 'This account is linked to another phone. Ask the admin to move it.',
          'device': 'Pixel 8',
        },
      },
    );
    expect(accessMessage(held), contains('linked to Pixel 8'));
    // A service that doesn't name the device: its own words.
    const unnamed = Answer(
      http: 403,
      data: {
        'error': {'code': 'DEVICE_LIMIT', 'message': 'Linked to another PC.'},
      },
    );
    expect(accessMessage(unnamed), 'Linked to another PC.');
    expect(retryAfterOf('120', null), const Duration(minutes: 2));
    final now = DateTime.utc(2026, 12, 9, 10);
    expect(
      retryAfterOf(HttpDate.format(now.add(const Duration(minutes: 3))), now),
      const Duration(minutes: 3),
    );
    expect(retryAfterOf('soon', now), isNull);
    expect(retryAfterOf(null, now), isNull);
  });

  test('the sign-in page reads clearly on its black', () {
    expect(_contrast(Tone.silver, Tone.screen), greaterThanOrEqualTo(4.5));
    expect(_contrast(Tone.print, Tone.control), greaterThanOrEqualTo(4.5));
    // A box's edge stands out from the page, focused or not.
    expect(_contrast(Tone.controlEdge, Tone.screen), greaterThanOrEqualTo(3));
    expect(_contrast(Tone.print, Tone.screen), greaterThanOrEqualTo(3));
  });

  testWidgets('a too-many-tries or offline answer is said plainly', (tester) async {
    final api = await open(tester, 'valid', offline: true);
    await tester.enterText(find.byType(TextField).at(0), 'friend');
    await tester.enterText(find.byType(TextField).at(1), 'a password');
    await tester.pump();
    await press(tester, 'Sign in');
    await tester.pump();
    expect(find.textContaining('This device is offline'), findsOneWidget);
    api.signInAnswer = const Answer(http: 429, retryAfter: Duration(minutes: 5));
    await press(tester, 'Sign in');
    await tester.pump();
    expect(find.text('Too many tries. Try again in 5 minutes.'), findsOneWidget);
  });

  testWidgets('the last username is filled in, and Enter goes on to the password', (tester) async {
    final folder = Directory.systemTemp.createTempSync('watcher-last-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final last = LastUsername.at(folder)..write('friend');
    var signedIn = false;
    final api = await open(tester, 'valid', remembered: last, onSignedIn: () => signedIn = true);
    expect(find.text('friend'), findsOneWidget);
    final boxes = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(boxes[0].autofillHints, [AutofillHints.username]);
    expect(boxes[1].autofillHints, [AutofillHints.password]);
    expect(boxes[0].textInputAction, TextInputAction.next);
    await tester.enterText(find.byType(TextField).at(0), 'Someone');
    await tester.enterText(find.byType(TextField).at(1), '');
    await tester.showKeyboard(find.byType(TextField).at(0));
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(boxes[1].focusNode!.hasFocus, isTrue, reason: 'Enter in the name goes to the password');
    await tester.enterText(find.byType(TextField).at(1), 'a password');
    api.signInAnswer = const Answer(
      http: 200,
      data: {'renewal': 'r', 'session': 's', 'sessionExpiresAt': 0},
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.signedInAs, 'Someone');
    expect(signedIn, isTrue);
    expect(last.read(), 'Someone', reason: 'kept for the next sign-in');
  });

  testWidgets('an invite link opens Join with its code', (tester) async {
    addTearDown(() => InviteLinks.waiting.value = null);
    final api = await open(tester, 'valid');
    InviteLinks.heard('watcher://invite/K7QM-2HXP-9RTA-W4NC');
    await tester.pump();
    await tester.pump();
    expect(find.text('You’re invited.'), findsOneWidget);
    expect(api.checks, 1);
    expect(find.text('Valid for 12 more days'), findsOneWidget);
    expect(InviteLinks.waiting.value, isNull);
    // Escape (a remote's Back, a controller's B) goes back a step.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.text('Welcome back.'), findsOneWidget);
    await press(tester, 'I have an invite');
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonB);
    await tester.pump();
    expect(find.text('Welcome back.'), findsOneWidget);
  });

  testWidgets('a copied code goes in with Paste code', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': 'Your Watcher invite: K7QM-2HXP-9RTA-W4NC'};
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final api = await open(tester, 'valid', clipboard: true);
    await press(tester, 'I have an invite');
    await tester.pump();
    await press(tester, 'Paste code');
    await tester.pump();
    await tester.pump();
    expect(api.checks, 1);
    expect(find.text('Valid for 12 more days'), findsOneWidget);
    expect(find.text('Paste code'), findsNothing);
  });

  for (final (name, size, text) in [
    ('phone 360 at 1.6', const Size(360, 740), 1.6),
    ('TV', const Size(960, 540), 1.0),
    ('laptop', const Size(1366, 768), 1.0),
  ]) {
    testWidgets('fits a $name: no box or button cut off', (tester) async {
      await open(tester, 'valid', size: size, text: text);
      expect(tester.takeException(), isNull);
      await press(tester, 'I have an invite');
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField).first, 'K7QM2HXP9RTAW4NC');
      await tester.pump();
      await tester.pump();
      await press(tester, 'Continue');
      expect(tester.takeException(), isNull);
      final width = size.width;
      for (final box in find.byType(TextField).evaluate()) {
        final r = tester.getRect(find.byWidget(box.widget));
        expect(r.left >= 0 && r.right <= width, isTrue, reason: '$r in $width');
      }
    });
  }

  group('sign-in on a computer', () {
    for (final size in [const Size(1366, 768), const Size(1920, 1080)]) {
      testWidgets('at ${size.width.toInt()}x${size.height.toInt()}: art left, a 420 form right', (
        tester,
      ) async {
        await open(tester, 'valid', size: size);
        expect(tester.takeException(), isNull);
        final name = tester.getRect(find.byType(AccessField).first);
        // The form, 420 across, on the right half.
        expect(name.width, moreOrLessEquals(signInFormWidth, epsilon: 1));
        expect(name.left, greaterThan(size.width / 2));
        // The wordmark on the left, not over the form.
        final mark = tester.getRect(find.byType(Wordmark));
        expect(mark.right, lessThan(name.left));
        expect(mark.center.dy, moreOrLessEquals(size.height / 2, epsilon: 2));
        // Every part of the form on screen, nothing against the bottom edge.
        final last = tester.getRect(find.text('I have an invite'));
        expect(last.bottom, lessThan(size.height - Space.s10));
        expect(tester.getRect(find.text('Welcome back.')).top, greaterThan(Space.s10));
      });
    }

    testWidgets('a password box is as tall as a name box, its eye inside', (tester) async {
      await open(tester, 'valid', size: const Size(1366, 768));
      final boxes = [
        for (final f in find.byType(TextField).evaluate())
          tester
              .getSize(
                find.ancestor(of: find.byWidget(f.widget), matching: find.byType(Container)).first,
              )
              .height,
      ];
      expect(boxes, hasLength(2));
      expect(boxes[0], boxes[1]);
    });

    testWidgets('a TV and a phone keep the one column', (tester) async {
      onTv = true;
      addTearDown(() => onTv = false);
      await open(tester, 'valid', size: const Size(960, 540));
      expect(signInColumns(const Size(960, 540)), isFalse);
      final mark = tester.getRect(find.byType(Wordmark));
      final name = tester.getRect(find.byType(AccessField).first);
      expect(mark.left, moreOrLessEquals(name.left, epsilon: 1));
      expect(signInColumns(const Size(412, 915)), isFalse);
    });
  });
}
