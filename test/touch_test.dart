// Phones and touch screens: no hover styling, big enough targets, Android's back order, and
// downloads that wait for Wi-Fi.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/android/back.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/design/tap.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/home/conveyor.dart';
import 'package:watcher/shell/router.dart';

Widget _frame(Widget child) => MaterialApp(
  home: TouchWatch(child: Center(child: child)),
);

data.Title _film(int i) => data.Title(
  slug: 'film-$i',
  title: 'Film $i',
  year: 2000,
  type: 'movie',
  genres: const [],
  runtime: 90,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: null,
);

// Lays nothing out below it while `hold` is on, as a page that isn't placed yet: on Android the
// shelf's first tick came before its page transition had been laid out.
class _Hold extends SingleChildRenderObjectWidget {
  const _Hold({required this.hold, super.child});

  final bool hold;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHold(hold);

  @override
  void updateRenderObject(BuildContext context, _RenderHold renderObject) =>
      renderObject.hold = hold;
}

class _RenderHold extends RenderProxyBox {
  _RenderHold(this._hold);

  bool _hold;
  set hold(bool value) {
    if (value == _hold) return;
    _hold = value;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  @override
  void performLayout() {
    if (!_hold) return super.performLayout();
    size = constraints.biggest;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_hold) super.paint(context, offset);
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (!_hold) super.visitChildrenForSemantics(visitor);
  }
}

// A shelf as Home shows it, on a page that has just slid in, as Android's page transition does.
// With `late`, the page isn't placed until the shelf has already ticked.
Future<Finder> _shelf(WidgetTester tester, {bool still = false, bool late = false}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final trail = Trail();
  addTearDown(trail.dispose);
  final hold = ValueNotifier<bool>(late);
  addTearDown(hold.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: hold,
              builder: (_, held, page) => _Hold(hold: held, child: page),
              child: SlideTransition(
                position: const AlwaysStoppedAnimation(Offset.zero),
                child: SingleChildScrollView(
                  child: Conveyor(
                    shelf: data.Shelf(
                      title: 'Shelf',
                      href: null,
                      rows: [for (var i = 0; i < 40; i++) _film(i)],
                    ),
                    seen: {},
                    direction: 1,
                    trail: trail,
                    onOpen: (_) {},
                    onHead: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  if (late) {
    // The shelf ticks while nothing above it has a size yet, then the page is placed.
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    hold.value = false;
    await tester.pump(const Duration(milliseconds: 16));
  }
  // The shelf shuffles its titles, so any card on show will do.
  final names = tester
      .widgetList<Text>(find.byType(Text))
      .map((t) => t.data)
      .whereType<String>()
      .where((s) => s.startsWith('Film '))
      .toList();
  return find.text(names[1]).first;
}

Future<void> _wait(WidgetTester tester, Duration time) async {
  for (var t = Duration.zero; t < time; t += const Duration(milliseconds: 16)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Widget _hoverable() => Tap(
  onTap: () {},
  builder: (_, hover) => SizedBox(width: 100, height: 40, child: Text(hover ? 'hover' : 'rest')),
);

void main() {
  // Each shelf starts afresh, not where another test's was left.
  setUp(forgetShelves);

  final wasTouch = touchDevice.value;
  final wasBig = bigTargets;
  tearDown(() {
    touchDevice.value = wasTouch;
    bigTargets = wasBig;
  });

  testWidgets('a mouse hover shows, and the touch switch hides it', (tester) async {
    touchDevice.value = false;
    bigTargets = false;
    // As on a desktop, where hover highlights are on.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    await tester.pumpWidget(_frame(_hoverable()));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(Tap)));
    await tester.pump();
    expect(find.text('hover'), findsOneWidget);

    touchDevice.value = true;
    await tester.pump();
    expect(find.text('rest'), findsOneWidget, reason: 'no hover styling under touch');
  });

  testWidgets('nothing starts hovering under touch', (tester) async {
    touchDevice.value = true;
    bigTargets = false;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    final hovers = <bool>[];
    await tester.pumpWidget(
      _frame(
        Tap(
          onTap: () {},
          onHover: hovers.add,
          builder: (_, hover) => Text(hover ? 'hover' : 'rest'),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.stylus);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(Tap)));
    await tester.pump();
    expect(find.text('rest'), findsOneWidget);
    expect(hovers, isEmpty, reason: 'a shelf is never told to pause');
  });

  testWidgets('a touch on a desktop screen turns touch on, the mouse turns it off', (tester) async {
    touchDevice.value = false;
    bigTargets = false;
    await tester.pumpWidget(_frame(_hoverable()));
    await tester.tap(find.byType(Tap));
    if (Platform.isAndroid || Platform.isIOS) return;
    expect(touchDevice.value, isTrue);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(5, 5));
    expect(touchDevice.value, isFalse);
  });

  testWidgets('phones get 48-point targets without moving what is drawn', (tester) async {
    bigTargets = true;
    var taps = 0;
    await tester.pumpWidget(
      _frame(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Tap(
                onTap: () => taps++,
                builder: (_, _) => const SizedBox(key: Key('small'), width: 20, height: 20),
              ),
            ),
            Tap(
              onTap: () {},
              builder: (_, _) => Container(key: const Key('wide'), height: 60, color: Colors.red),
            ),
          ],
        ),
      ),
    );
    final small = find.byKey(const Key('small'));
    expect(tester.getSize(small), const Size(20, 20), reason: 'the drawing keeps its size');
    final target = find.ancestor(of: small, matching: find.byType(MinTarget));
    expect(tester.getSize(target).height, 48);
    // A press just outside the drawing, inside the 48-point target, still counts.
    await tester.tapAt(tester.getTopLeft(target) + const Offset(2, 2));
    expect(taps, 1);
    // Something already big and stretched by its parent stays as it was.
    expect(tester.getSize(find.byKey(const Key('wide'))).height, 60);
    expect(tester.getSize(find.byKey(const Key('wide'))).width, 800);

    bigTargets = false;
    touchDevice.value = false;
    await tester.pumpWidget(_frame(_hoverable()));
    expect(find.byType(MinTarget), findsNothing, reason: 'desktops are unchanged');
    // A computer's touch screen in use: a finger's targets there too, and back off with the
    // mouse.
    if (Platform.isAndroid || Platform.isIOS) return;
    touchDevice.value = true;
    await tester.pump();
    expect(find.byType(MinTarget), findsOneWidget, reason: 'a touch laptop under touch');
    touchDevice.value = false;
    await tester.pump();
    expect(find.byType(MinTarget), findsNothing, reason: 'the mouse back');
  });

  testWidgets('back closes a dialog, then an open menu, then goes back, then leaves', (
    tester,
  ) async {
    final router = AppRouter()..go('/movies');
    var menuOpen = true;
    var left = false;
    bool closeMenu() {
      if (!menuOpen) return false;
      menuOpen = false;
      return true;
    }

    BackSteps.add(closeMenu);
    addTearDown(() => BackSteps.remove(closeMenu));
    await tester.pumpWidget(
      MaterialApp(
        home: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) BackSteps.press(router, leave: () => left = true);
          },
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const Dialog(child: Text('a dialog')),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('a dialog'), findsOneWidget);

    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await back();
    expect(find.text('a dialog'), findsNothing);
    expect((menuOpen, router.path), (true, '/movies'), reason: 'the dialog went first');

    await back();
    expect((menuOpen, router.path), (false, '/movies'), reason: 'then the menu');

    await back();
    expect(router.path, '/', reason: 'then the app’s own history');
    expect(left, isFalse);

    await back();
    expect(left, isTrue, reason: 'only Home leaves the app');
  });

  testWidgets('a shelf on a sliding page moves by itself', (tester) async {
    final card = await _shelf(tester);
    final before = tester.getTopLeft(card).dx;
    await _wait(tester, const Duration(seconds: 2));
    expect(tester.getTopLeft(card).dx, lessThan(before - 20), reason: 'it slid along');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shelf that ticks before its page is placed still moves', (tester) async {
    final card = await _shelf(tester, late: true);
    final before = tester.getTopLeft(card).dx;
    await _wait(tester, const Duration(seconds: 2));
    expect(tester.getTopLeft(card).dx, lessThan(before - 20), reason: 'it wasn’t stopped');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('less motion holds a shelf still, and a hand still moves it', (tester) async {
    final card = await _shelf(tester, still: true);
    final before = tester.getTopLeft(card).dx;
    await _wait(tester, const Duration(seconds: 2));
    expect(tester.getTopLeft(card).dx, before, reason: 'no sliding by itself');
    await tester.drag(find.byType(Conveyor), const Offset(-200, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getTopLeft(card).dx, lessThan(before), reason: 'still swipeable');
    await tester.pumpWidget(const SizedBox());
  });

  test('a page reached without history goes Home before leaving', () {
    final router = AppRouter()..go('/series', replace: true);
    var left = false;
    BackSteps.press(router, leave: () => left = true);
    expect((router.path, left), ('/', false));
    BackSteps.press(router, leave: () => left = true);
    expect(left, isTrue);
  });

  test('downloads wait for Wi-Fi unless that is turned off', () async {
    final folder = await Directory.systemTemp.createTemp('watcher-wifi-');
    addTearDown(() => folder.delete(recursive: true));
    // A host that takes the request and never answers, so only stopping ends it.
    final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => host.close(force: true));
    host.listen((_) {});
    final list = File('${folder.path}/list.json')
      ..writeAsStringSync(
        jsonEncode({
          'items': [
            {
              'id': '1',
              'slug': 'a-film-1940',
              'title': 'A Film',
              'url': 'http://127.0.0.1:${host.port}/film.mp4',
              'kind': 'file',
              'file': '${folder.path}/A Film.mp4',
              'state': 'queued',
            },
          ],
          'settings': {'folder': folder.path},
        }),
      );
    final d = Downloads(list);
    addTearDown(d.dispose);
    expect(d.wifiOnly, isTrue, reason: 'on by default');
    d.setNetwork(false);
    await Future<void>.delayed(Duration.zero);
    expect(d.items.single.state, DownloadState.queued);
    expect(d.mayDownload, isFalse);

    d.setSettings(mobileData: MobileData.save);
    expect(d.items.single.state, DownloadState.downloading);
    expect(
      (jsonDecode(list.readAsStringSync()) as Map)['settings']['mobileData'],
      'save',
      reason: 'the choice is kept, as the one Mobile data choice',
    );

    d.setSettings(mobileData: MobileData.wifi);
    expect(
      d.items.single.state,
      DownloadState.queued,
      reason: 'off Wi-Fi, it goes back to waiting',
    );
    // The stopped job finishes before the folder goes.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(d.items.single.state, DownloadState.queued);
  });
}
