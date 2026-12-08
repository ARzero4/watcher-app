// Which pages a screen gets (phone, computer or TV), the phone's one bar height, and the search
// chips that moved out of the bar into the search page.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_screen.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/router.dart';

void main() {
  tearDown(() {
    handheld = false;
    onTv = false;
  });

  test('phone pages for narrow windows and for phones held sideways, never for a TV', () {
    // A computer: by width alone, whatever its height.
    expect(phoneLayout(const Size(700, 900)), isTrue);
    expect(phoneLayout(const Size(1280, 500)), isFalse);
    // A phone upright and sideways.
    handheld = true;
    expect(phoneLayout(const Size(412, 915)), isTrue);
    expect(phoneLayout(const Size(915, 412)), isTrue);
    // A tablet sideways keeps the computer's pages.
    expect(phoneLayout(const Size(1280, 800)), isFalse);
    // A TV's short side is small in points, but it's a big screen.
    handheld = false;
    onTv = true;
    expect(phoneLayout(const Size(960, 540)), isFalse);
  });

  testWidgets('the phone bar is one height on every page, search included', (tester) async {
    late double home, search;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            home = phoneBarSpace(context);
            search = phoneBarSpace(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(home, phoneBarHeight);
    expect(search, home);
  });

  testWidgets('the search page\'s chips pick a type, and the lit one takes it off', (tester) async {
    final router = AppRouter()..go('/all?q=dark');
    Future<void> show() => tester.pumpWidget(
      MaterialApp(
        home: Material(child: SearchChips(router: router)),
      ),
    );
    await show();
    await tester.tap(find.text('Series'));
    await tester.pump();
    expect(router.here.queryParameters, {'q': 'dark', 'type': 'series'});
    await show();
    await tester.tap(find.text('Series'));
    await tester.pump();
    expect(router.here.queryParameters, {'q': 'dark'});
    // From anywhere else a chip opens search with that type.
    router.go('/');
    pickType(router, 'anime');
    expect(router.here.toString(), '/all?type=anime');
  });

  testWidgets('while only waiting, the logo shows alone; a problem still says what to do', (
    tester,
  ) async {
    final pointer = ValueNotifier<Offset?>(null);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WaitScreen(pointer: pointer, title: '', text: '', progress: 0.4),
        ),
      ),
    );
    expect(find.byType(Text), findsNothing);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WaitScreen(
            pointer: pointer,
            title: 'Can’t reach Watcher',
            text: 'Check your connection and try again.',
            action: 'Try again',
            onAction: () {},
          ),
        ),
      ),
    );
    expect(find.text('Try again'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
