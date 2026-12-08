import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/mini_player.dart';
import 'package:watcher/shell/router.dart';

// Stands in for the player (watch_page.dart, which needs the whole app): it counts how often a
// player is set up and closed, and moves the way the real one does.
class FakePlayer extends StatefulWidget {
  const FakePlayer({super.key, required this.address, required this.router, this.mini = false});

  final Uri address;
  final AppRouter router;
  final bool mini;

  @override
  State<FakePlayer> createState() => FakePlayerState();
}

class FakePlayerState extends State<FakePlayer> {
  static int opened = 0, closed = 0;
  bool playing = true;

  @override
  void initState() {
    super.initState();
    opened++;
  }

  @override
  void dispose() {
    closed++;
    super.dispose();
  }

  void toMini() {
    MiniPlayer.shared.dock(widget.address);
    widget.router.leavePlayer('/title/show');
  }

  void nextEpisode() =>
      MiniPlayer.shared.toEpisode(widget.router, '/watch/show?ep=1:2', mini: widget.mini);

  @override
  Widget build(BuildContext context) => widget.mini
      ? MiniFrame(
          picture: Text('picture ${widget.address}'),
          progress: const MiniProgress(part: 0.5),
          playing: playing,
          loading: false,
          onPlay: () => setState(() => playing = !playing),
          onExpand: () => MiniPlayer.shared.expand(widget.router),
          onClose: MiniPlayer.shared.close,
        )
      : Text('full ${widget.address}');
}

// The shell's part (main.dart): the player full in the window while its address is open, and
// otherwise the pages with the box over them, the player keeping one key for both.
class Harness extends StatefulWidget {
  const Harness({super.key, required this.router, required this.search});

  final AppRouter router;
  final FocusNode search;

  @override
  State<Harness> createState() => _HarnessState();
}

class _HarnessState extends State<Harness> {
  AppRouter get router => widget.router;
  bool get watching => router.path.startsWith('/watch/');

  void onRoute() {
    if (watching) MiniPlayer.shared.close();
    setState(() {});
  }

  void onDock() => setState(() {});

  @override
  void initState() {
    super.initState();
    router.addListener(onRoute);
    MiniPlayer.shared.addListener(onDock);
  }

  @override
  void dispose() {
    router.removeListener(onRoute);
    MiniPlayer.shared.removeListener(onDock);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (watching) {
      return ColoredBox(
        color: Colors.black,
        child: FakePlayer(
          key: MiniPlayer.shared.keyFor(router.here),
          address: router.here,
          router: router,
        ),
      );
    }
    final docked = MiniPlayer.shared.docked;
    return Padding(
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          Positioned.fill(
            child: Column(
              children: [
                TextField(focusNode: widget.search),
                Text('page ${router.here}'),
              ],
            ),
          ),
          if (docked != null)
            MiniDock(
              child: FakePlayer(
                key: MiniPlayer.shared.keyFor(docked),
                address: docked,
                router: router,
                mini: true,
              ),
            ),
        ],
      ),
    );
  }
}

void main() {
  late AppRouter router;
  late FocusNode search;
  // One mouse for the whole test, brought over the box so its buttons show.
  TestGesture? mouse;

  setUp(() {
    FakePlayerState.opened = 0;
    FakePlayerState.closed = 0;
    MiniPlayer.shared
      ..close()
      ..corner = Alignment.bottomRight;
    router = AppRouter();
    search = FocusNode();
    mouse = null;
  });

  tearDown(() async {
    await mouse?.removePointer();
    search.dispose();
  });

  Future<void> start(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Harness(router: router, search: search),
        ),
      ),
    );
    router.go('/title/show');
    await tester.pump();
    router.go('/watch/show?ep=1:1');
    await tester.pump();
    expect(find.text('full /watch/show?ep=1:1'), findsOneWidget);
  }

  FakePlayerState player(WidgetTester tester) => tester.state(find.byType(FakePlayer));

  // The box itself, border and all.
  Rect boxOf(WidgetTester tester) => tester.getRect(
    find.ancestor(of: find.byType(MiniFrame), matching: find.byType(AnimatedPositioned)),
  );

  Future<void> hover(WidgetTester tester, Finder over) async {
    if (mouse == null) {
      final added = mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await added.addPointer(location: Offset.zero);
    }
    await mouse!.moveTo(tester.getCenter(over));
    await tester.pump();
  }

  testWidgets('the film moves into the box as the same player, and the page shows', (tester) async {
    await start(tester);
    final before = player(tester);
    before.toMini();
    await tester.pump();
    expect(router.path, '/title/show');
    expect(find.text('page /title/show'), findsOneWidget);
    expect(find.text('picture /watch/show?ep=1:1'), findsOneWidget);
    expect(identical(player(tester), before), isTrue, reason: 'the same player, not a new one');
    expect(FakePlayerState.opened, 1);
    expect(FakePlayerState.closed, 0);
    // In the bottom right corner, 360 by 202.5 on a 1280 by 720 window.
    final box = boxOf(tester);
    expect(box.size, const Size(360, 202.5));
    expect(box.right, closeTo(1280 - 16, 0.5));
    expect(box.bottom, closeTo(720 - 16, 0.5));
  });

  testWidgets('a click on the box goes back to the full window with the same player', (
    tester,
  ) async {
    await start(tester);
    final before = player(tester);
    before.toMini();
    await tester.pump();
    await tester.tap(find.text('picture /watch/show?ep=1:1'));
    await tester.pump();
    expect(router.here, Uri.parse('/watch/show?ep=1:1'));
    expect(MiniPlayer.shared.docked, isNull);
    expect(find.text('full /watch/show?ep=1:1'), findsOneWidget);
    expect(identical(player(tester), before), isTrue);
    expect(FakePlayerState.opened, 1);
    expect(FakePlayerState.closed, 0);
  });

  testWidgets('the expand button does the same, and Close ends the film where the page is', (
    tester,
  ) async {
    await start(tester);
    player(tester).toMini();
    await tester.pump();
    // Hidden, but still there for the arrows to reach (controller_test.dart).
    final close = find.ancestor(of: find.byIcon(Icons.close), matching: find.byType(Opacity));
    expect(tester.widget<Opacity>(close.first).opacity, 0, reason: 'the buttons wait');
    await hover(tester, find.byType(MiniFrame));
    await tester.tap(find.byIcon(Icons.open_in_full));
    await tester.pump();
    expect(router.path, '/watch/show');
    expect(FakePlayerState.closed, 0);

    player(tester).toMini();
    await tester.pump();
    await hover(tester, find.byType(MiniFrame));
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(MiniPlayer.shared.docked, isNull);
    expect(find.byType(FakePlayer), findsNothing);
    expect(router.path, '/title/show', reason: 'the page being looked at stays');
    expect(FakePlayerState.opened, 1);
    expect(FakePlayerState.closed, 1);
  });

  testWidgets('the next episode plays in the box, and the page stays', (tester) async {
    await start(tester);
    player(tester).toMini();
    await tester.pump();
    player(tester).nextEpisode();
    await tester.pump();
    expect(router.here, Uri.parse('/title/show'));
    expect(MiniPlayer.shared.docked, Uri.parse('/watch/show?ep=1:2'));
    expect(find.text('picture /watch/show?ep=1:2'), findsOneWidget);
    expect(FakePlayerState.opened, 2, reason: 'the next episode has a player of its own');
    expect(FakePlayerState.closed, 1, reason: 'and the last one closes');
    // From the full window, the next episode takes the player's place in the address.
    await tester.tap(find.text('picture /watch/show?ep=1:2'));
    await tester.pump();
    expect(FakePlayerState.opened, 2);
    player(tester).nextEpisode();
    await tester.pump();
    expect(router.here, Uri.parse('/watch/show?ep=1:2'), reason: 'already there: nothing moves');
  });

  testWidgets('another film opened while one is in the box takes over from it', (tester) async {
    await start(tester);
    player(tester).toMini();
    await tester.pump();
    router.go('/watch/other');
    await tester.pump();
    expect(MiniPlayer.shared.docked, isNull);
    expect(find.text('full /watch/other'), findsOneWidget);
    expect(FakePlayerState.opened, 2);
    expect(FakePlayerState.closed, 1);
  });

  testWidgets('the box never takes the keyboard from the search box', (tester) async {
    await start(tester);
    player(tester).toMini();
    await tester.pump();
    search.requestFocus();
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'kn');
    expect(search.hasFocus, isTrue);
    // The next episode's player opening in the box, and its buttons used with the mouse.
    player(tester).nextEpisode();
    await tester.pump();
    await hover(tester, find.byType(MiniFrame));
    await tester.tap(find.byIcon(Icons.pause), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(player(tester).playing, isFalse);
    expect(search.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'knight');
    expect(find.text('knight'), findsOneWidget);
  });

  testWidgets('dragged, the box settles in the nearest corner', (tester) async {
    await start(tester);
    player(tester).toMini();
    await tester.pump();
    await tester.drag(find.byType(MiniFrame), const Offset(-900, -400));
    await tester.pumpAndSettle();
    expect(MiniPlayer.shared.corner, Alignment.topLeft);
    final box = boxOf(tester);
    expect(box.topLeft, const Offset(16, 16));
    expect(FakePlayerState.opened, 1, reason: 'moving the box keeps the player');
  });

  test('the box is 16:9, bigger on big windows and two fifths of a phone', () {
    expect(miniSize(const Size(1280, 720), phone: false), const Size(360, 202.5));
    expect(miniSize(const Size(2560, 1440), phone: false).width, 540);
    expect(miniSize(const Size(3840, 2160), phone: false).width, 540);
    expect(miniSize(const Size(400, 800), phone: true).width, closeTo(176, 0.01));
    // Kept on a narrow window.
    expect(miniSize(const Size(300, 600), phone: false).width, 268);
  });

  test('a very short window keeps the whole box on screen, clear of the header', () {
    const window = Size(1280, 220), clear = EdgeInsets.only(top: 80);
    final box = miniSize(window, phone: false, clear: clear);
    expect(box.height, lessThanOrEqualTo(220 - 80 - 32));
    expect(box.width / box.height, closeTo(16 / 9, 0.001));
    for (final corner in const [Alignment.topLeft, Alignment.bottomRight]) {
      final at = miniPlace(corner, window, box, clear);
      expect(at.dy, greaterThanOrEqualTo(0));
      expect(at.dy + box.height, lessThanOrEqualTo(window.height));
    }
  });
}
