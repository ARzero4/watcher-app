import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import 'access/access_screen.dart';
import 'android/back.dart';
import 'android/host.dart';
import 'app.dart';
import 'browse/addons_page.dart';
import 'browse/browse_page.dart';
import 'browse/filter_sheet.dart';
import 'browse/my_list_page.dart';
import 'design/display_size.dart';
import 'design/picture.dart' show NetPicture;
import 'design/tokens.dart';
import 'downloads/downloads_page.dart';
import 'home/home_page.dart';
import 'player/torrents.dart';
import 'player/watch_page.dart';
import 'shell/header.dart';
import 'shell/portrait.dart';
import 'shell/router.dart';
import 'shell/window_bar.dart';
import 'title/title_page.dart';
import 'data/filters.dart' show browsePaths, phoneAddress;
import 'design/tap.dart' show TouchWatch, typingInBox;
import 'home/widgets.dart' show LinkButton;
import 'shell/settings_page.dart';
import 'shell/licences.dart';
import 'shell/update_check.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Run by the uninstaller, with no window: the app's films and data go with it.
  if (Platform.isWindows && args.contains('--uninstall')) {
    await App.removeEverything();
    exit(0);
  }
  // The engine's, the fonts' and the torrent helper's licences, beside the Dart packages'.
  registerLicences();
  MediaKit.ensureInitialized();
  // Cards are small, so twice Flutter's usual count of decoded pictures fits in its usual 100 MB,
  // and scrolling back doesn't read and decode them again.
  PaintingBinding.instance.imageCache.maximumSize = 2000;
  await AndroidHost.start(selfTest: shots.isNotEmpty);
  if (Platform.isAndroid && shots.isNotEmpty) await Directory(shots).create(recursive: true);
  await setUpWindow();
  app = await App.start();
  // How big everything is drawn: the recommended size for this screen, or the one chosen in
  // Settings, kept beside the app's other files on this device.
  displaySize.phone = _phone;
  await displaySize.load(File('${app.store.file.parent.path}/display.json'));
  // Self-test only: shows the device was identified, without the ID itself.
  if (shots.isNotEmpty && Platform.isAndroid) {
    final d = app.api.device;
    debugPrint('watcher-device ${d?.platform} "${d?.label}" ${d?.hardware.substring(0, 12)}');
    // And that the torrent helper starts from the APK.
    unawaited(Torrents.shared.then((t) => debugPrint('watcher-torrent ${t != null}')));
  }
  if (Platform.isAndroid) {
    await AndroidHost.watchNetwork(app.downloads.setNetwork);
    AndroidHost.watchDownloads(app.downloads);
  }
  // Closing the window first sends any list or progress change the account hasn't got yet.
  await saveBeforeClosing(() async {
    app.flushSync();
    final until = DateTime.now().add(const Duration(seconds: 3));
    while (app.store.unsent && !app.offline.value && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  });
  runApp(const Watcher());
}

final _phone = Platform.isAndroid || Platform.isIOS || portraitPhone;
const _toTop = Duration(milliseconds: 350);

class Watcher extends StatelessWidget {
  const Watcher({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Watcher',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: Tone.screen,
      fontFamily: Face.text,
      textSelectionTheme: const TextSelectionThemeData(
        selectionColor: Tone.print,
        cursorColor: Tone.print,
      ),
    ),
    scrollBehavior: const _Scrolling(),
    // A phone set to very large text still fits the bars and cards; the page reflows up to 1.3×.
    builder: (context, child) => TouchWatch(
      child: ResizeEdges(
        child: portraitFrame(
          context,
          DisplayScaled(
            child: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: child!),
          ),
        ),
      ),
    ),
    home: const Gate(),
  );
}

// No visible scrollbars anywhere, as on the site.
class _Scrolling extends MaterialScrollBehavior {
  const _Scrolling();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) => child;
}

// Nothing past this is reachable until the service accepts this account and device. The
// session is short, so it's renewed as it runs out, and a disabled account or an unlinked
// device comes back here.
enum Stage { starting, offline, signIn, catalogue, ready }

class Gate extends StatefulWidget {
  const Gate({super.key});

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  // Set only by a development build, to view pages without an account.
  static const preview = bool.fromEnvironment('WATCHER_PREVIEW');

  final pointer = ValueNotifier<Offset?>(null);
  Stage stage = Stage.starting;
  String? notice;
  String? catalogueProblem;
  double catalogueDone = 0;
  Timer? renewal;

  @override
  void initState() {
    super.initState();
    if (shots.isNotEmpty && portraitAccess) {
      stage = Stage.signIn;
      Future<void>.delayed(const Duration(seconds: 5), () async {
        await saveShot('signin');
        exit(0);
      });
    } else if (preview) {
      stage = Stage.ready;
    } else {
      resume();
    }
  }

  @override
  void dispose() {
    renewal?.cancel();
    super.dispose();
  }

  Future<void> resume() async {
    setState(() => stage = Stage.starting);
    final answer = await app.api.renew();
    if (!mounted) return;
    if (answer.ok) return afterSignIn();
    // A saved sign-in that just can't reach Watcher opens anyway, so downloaded films play
    // offline for as long as it takes. Only a first start, with no catalogue yet, has to wait.
    if (answer.passing && app.file.present) return startOffline();
    setState(() => stage = answer.passing ? Stage.offline : Stage.signIn);
    if (!answer.passing && answer.http != 401) notice = answer.message;
  }

  // Watcher looks for a newer version of itself now and every few hours, from the service.
  void lookForUpdate() {
    if (!preview && shots.isEmpty) {
      app.updates.start();
      // An install answer that came as the app started is handed over now there's a listener.
      unawaited(AndroidHost.installsReady());
    }
    unawaited(clearReplacedFiles());
  }

  void startOffline() {
    notice = null;
    app.offline.value = true;
    lookForUpdate();
    scheduleRenewal();
    unawaited(app.pullSync());
    setState(() => stage = Stage.ready);
  }

  Future<void> afterSignIn() async {
    notice = null;
    // A list and progress left by another person's account on this device don't carry over.
    app.store.belongTo(app.api.username);
    lookForUpdate();
    scheduleRenewal();
    unawaited(app.pullSync());
    if (app.file.present) {
      setState(() => stage = Stage.ready);
      // Any newer catalogue arrives quietly and takes over once it's here.
      unawaited(app.updateCatalogue());
      unawaited(NetPicture.warm());
      return;
    }
    setState(() {
      stage = Stage.catalogue;
      catalogueProblem = null;
      catalogueDone = 0;
    });
    final problem = await app.file.update(
      onProgress: (done) => mounted ? setState(() => catalogueDone = done) : null,
    );
    if (!mounted) return;
    setState(() {
      catalogueProblem = problem;
      if (problem == null) stage = Stage.ready;
    });
    if (problem == null) unawaited(NetPicture.warm());
  }

  void scheduleRenewal() {
    renewal?.cancel();
    renewal = Timer(app.api.renewIn, () async {
      final answer = await app.api.renew();
      if (!mounted) return;
      if (answer.ok && app.offline.value) {
        app.offline.value = false;
        unawaited(app.pullSync());
        unawaited(app.updateCatalogue());
      }
      if (answer.ok || answer.passing) return scheduleRenewal();
      app.offline.value = false;
      setState(() {
        notice = answer.http == 401 ? 'Please sign in again.' : answer.message;
        stage = Stage.signIn;
      });
    });
  }

  Widget get screen => switch (stage) {
    Stage.starting => WaitScreen(pointer: pointer, title: 'Watcher', text: 'One moment…'),
    Stage.offline => WaitScreen(
      pointer: pointer,
      title: 'Can’t reach Watcher',
      text: 'Check your connection and try again.',
      action: 'Try again',
      onAction: resume,
    ),
    Stage.signIn => AccessScreen(
      api: app.api,
      pointer: pointer,
      notice: notice,
      onSignedIn: afterSignIn,
    ),
    Stage.catalogue => WaitScreen(
      pointer: pointer,
      title: 'Getting Watcher ready',
      text: catalogueProblem ?? '',
      progress: catalogueDone,
      action: catalogueProblem == null ? null : 'Try again',
      onAction: afterSignIn,
    ),
    Stage.ready => Shell(pointer: pointer),
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Tone.screen,
    // A phone keeps clear of notches, the status bar and the gesture bar. Once signed in the
    // shell does that itself, as the player fills the whole screen.
    body: SafeArea(
      left: _phone && stage != Stage.ready,
      top: _phone && stage != Stage.ready,
      right: _phone && stage != Stage.ready,
      bottom: _phone && stage != Stage.ready,
      child: Listener(
        onPointerHover: (e) => pointer.value = e.position,
        onPointerMove: (e) => pointer.value = e.position,
        child: Stack(
          children: [
            Positioned.fill(child: screen),
            // Before the header exists, this strip moves the window.
            if (stage != Stage.ready)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: buttonsHeight,
                child: WindowDrag(),
              ),
            // A narrow window, once signed in, has them at the end of its bar instead.
            if (stage != Stage.ready || MediaQuery.sizeOf(context).width > phoneWidth)
              const Positioned(top: 0, right: 0, child: WindowButtons()),
          ],
        ),
      ),
    ),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key, required this.pointer});

  final ValueNotifier<Offset?> pointer;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  final router = AppRouter();
  // Flutter's own memory of the offset would hand one page's to the next; `left` does the job.
  final scroll = ScrollController(keepScrollOffset: false);
  // Where each address was left, so going back lands in the same place.
  final left = <Uri, double>{};
  late Uri at = router.here;
  // The address of the page the scroll view is showing now.
  Uri? built;
  bool raised = false;
  double? headerHeight;
  // Whether a phone's keyboard is up, which hides the bar along the bottom.
  bool keyboard = false;

  void onCatalogue() {
    if (mounted) setState(() {});
  }

  void onRoute() {
    // Two moves before a frame (a page that tidies its own address) would otherwise save the
    // page still on screen as the one just left.
    if (scroll.hasClients && built == at) left[at] = scroll.offset;
    at = router.here;
    setState(() => raised = false);
    // New results and new filters start at the top.
    if (router.refined) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.jumpTo(0);
      });
      return;
    }
    // A new page, not a search being typed: a newer catalogue, downloaded, can take over now.
    app.takeCatalogueIfFree();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      scroll.jumpTo((left[router.here] ?? 0).clamp(0, scroll.position.maxScrollExtent));
    });
  }

  @override
  void initState() {
    super.initState();
    router.addListener(onRoute);
    // A newer catalogue taking over redraws the page from it.
    app.catalogueChanged.addListener(onCatalogue);
    if (shots.isNotEmpty) selfPortrait();
    HardwareKeyboard.instance.addHandler(onKey);
    WidgetsBinding.instance.addObserver(this);
    // The downloads notification, tapped: to Downloads, also when the tap is what opened Watcher.
    AndroidHost.openDownloads.addListener(toDownloads);
    if (AndroidHost.openDownloads.value > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => toDownloads());
    }
    scroll.addListener(() {
      final now = scroll.offset > raiseAt;
      if (now != raised) setState(() => raised = now);
    });
  }

  // How far the page scrolls before the header frosts over it. On a phone, a page that opens
  // with a picture keeps its bar see-through until the picture has gone by.
  double get raiseAt {
    if (!mounted || !narrow || !pictureOnTop(router.path)) return 4;
    final width = MediaQuery.sizeOf(context).width;
    return max(4, width * 9 / 16 - phoneBarSpace(context));
  }

  void toDownloads() {
    if (mounted && router.path != '/downloads') router.go('/downloads');
  }

  // The tab already showing, tapped again: back to the top of its page.
  void toTop() {
    if (scroll.hasClients) unawaited(scroll.animateTo(0, duration: _toTop, curve: ease));
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(onKey);
    WidgetsBinding.instance.removeObserver(this);
    AndroidHost.openDownloads.removeListener(toDownloads);
    router.removeListener(onRoute);
    app.catalogueChanged.removeListener(onCatalogue);
    router.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> selfPortrait() async {
    for (final step in portraitTour) {
      final name = step.substring(0, step.indexOf('='));
      final address = step.substring(name.length + 1);
      final filter = address.endsWith('!filter');
      final [to, ...scrolled] = address.replaceAll('!filter', '').split('@');
      final pixels = scrolled.firstOrNull ?? '0';
      router.go(to);
      await Future<void>.delayed(const Duration(seconds: 6));
      if (filter && mounted) {
        unawaited(app.library.load(app.store.region));
        unawaited(showFilters(context, router));
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      if (pixels != '0') {
        scroll.jumpTo(double.parse(pixels));
        await Future<void>.delayed(const Duration(seconds: 3));
      }
      await saveShot(name);
      if (filter && mounted) Navigator.of(context).pop();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    // The player's sampling (watch_page.dart) runs on after the picture.
    final sampling = int.tryParse(Platform.environment['WATCHER_SAMPLE'] ?? '') ?? 0;
    if (sampling > 0) await Future<void>.delayed(Duration(seconds: sampling + 3));
    exit(0);
  }

  Widget box(Widget child) => SliverToBoxAdapter(child: child);

  Widget page(double top) {
    final parts = router.path.split('/');
    if (browsePaths.contains(router.path)) {
      return BrowsePage(key: ValueKey(router.path), kind: parts[1], router: router);
    }
    if (parts.length == 3 && parts[1] == 'title') {
      return box(TitlePage(key: ValueKey(router.path), slug: parts[2], router: router, top: top));
    }
    return switch (router.path) {
      '/' => box(HomePage(router: router, top: top)),
      '/list' => MyListPage(router: router),
      '/addons' => box(const AddonsPage()),
      '/downloads' => box(DownloadsPage(router: router)),
      '/settings' => box(SettingsPage(router: router)),
      _ => box(NotFoundPage(router: router)),
    };
  }

  // The keyboard's height reaches the page as the space it takes; the bar along the bottom
  // steps aside while it's up, rather than sitting on top of it.
  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final up = View.of(context).viewInsets.bottom > 0;
    if (up != keyboard) setState(() => keyboard = up);
  }

  // Android's back: whatever is open closes first, then the app's own history, and only Home
  // leaves the app. Dialogs and sheets are routes, so they close before this is asked. The
  // router forgets the way to Movies, Series, My list, Settings and the like, so Back from one
  // goes Home, as streaming apps do. Leaving puts Watcher in the background, as Home does, so
  // its downloads carry on; closing it would end them.
  void onBack() => BackSteps.press(
    router,
    leave: () => unawaited(Platform.isAndroid ? AndroidHost.toBack() : SystemNavigator.pop()),
  );

  bool get watching {
    final parts = router.path.split('/');
    return parts.length == 3 && parts[1] == 'watch';
  }

  // Back and forward as in a browser: Alt+Left and Alt+Right, or ⌘[ and ⌘] on a Mac. Heard by
  // the whole app, not a focus on the page, so they still work after a click away from a text
  // box. Not while typing in a box, where those keys move through the text; not in the player,
  // which has keys of its own; not with a dialog or menu over the page; and once per press, not
  // again as the key repeats.
  bool onKey(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || watching || typingInBox()) return false;
    if (Navigator.maybeOf(context)?.canPop() ?? false) return false;
    final keys = HardwareKeyboard.instance;
    final key = e.logicalKey;
    final back =
        (keys.isAltPressed && key == LogicalKeyboardKey.arrowLeft) ||
        (keys.isMetaPressed && key == LogicalKeyboardKey.bracketLeft);
    final forward =
        (keys.isAltPressed && key == LogicalKeyboardKey.arrowRight) ||
        (keys.isMetaPressed && key == LogicalKeyboardKey.bracketRight);
    if (back) router.back();
    if (forward) router.forward();
    return back || forward;
  }

  bool get narrow => MediaQuery.sizeOf(context).width <= phoneWidth;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) onBack();
    },
    child: content(context),
  );

  Widget content(BuildContext context) {
    // The player fills the window: no header, nothing to scroll. On a phone, fullscreen reaches
    // past the camera cutout and the bars too, so the film sits in the middle of the screen.
    if (watching) {
      return ValueListenableBuilder<bool>(
        valueListenable: fullscreen,
        child: WatchPage(
          key: ValueKey(router.here),
          slug: router.path.split('/')[2],
          router: router,
        ),
        builder: (_, full, player) => SafeArea(
          left: _phone && !full,
          top: _phone && !full,
          right: _phone && !full,
          bottom: _phone && !full,
          child: player!,
        ),
      );
    }
    // A phone keeps the pages clear of notches. The bars run under the status bar and the
    // gesture bar, and keep their own contents clear of them.
    return SafeArea(
      left: _phone,
      top: _phone && !narrow,
      right: _phone,
      bottom: _phone && !narrow,
      child: Focus(autofocus: true, child: browsing()),
    );
  }

  Widget browsing() {
    final phone = narrow;
    // A phone has one list, the search page: /movies and the like become search with a chip on,
    // in the address too, as a window narrowed to a phone's width would otherwise keep them.
    router.rewrite = phone ? phoneAddress : null;
    if (phone && phoneAddress(router.here) != router.here) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && narrow) router.go(phoneAddress(router.here).toString(), replace: true);
      });
    }
    // A phone's bar is a known height on each page, so a page never starts beneath the last
    // one's bar for a frame; a page with a picture starts under it.
    final top = !phone
        ? headerHeight ?? Header.heightFor(MediaQuery.sizeOf(context).width)
        : pictureOnTop(router.path)
        ? 0.0
        : phoneBarSpace(context, router.path);
    final nav = phone && !keyboard;
    final under = phone ? MediaQuery.paddingOf(context).bottom : 0.0;
    final bottom = (nav ? phoneNavHeight : 0.0) + under;
    built = router.here;
    // The mouse's side buttons go back and forward too, as in a browser.
    return Listener(
      onPointerDown: (e) {
        if (e.buttons == kBackMouseButton) router.back();
        if (e.buttons == kForwardMouseButton) router.forward();
      },
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Tone.screen)),
          CustomScrollView(
            key: ValueKey('${router.path}#${app.catalogueChanged.value}'),
            controller: scroll,
            // Scrolling a phone's results puts the keyboard away.
            keyboardDismissBehavior: phone
                ? ScrollViewKeyboardDismissBehavior.onDrag
                : ScrollViewKeyboardDismissBehavior.manual,
            slivers: [
              SliverPadding(padding: EdgeInsets.only(top: top)),
              page(top),
              SliverPadding(padding: EdgeInsets.only(bottom: bottom)),
            ],
          ),
          // Pinned on every screen, phones too.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: HeightReport(
              onHeight: (height) {
                if (mounted) setState(() => headerHeight = height);
              },
              child: Header(router: router, raised: raised, pointer: widget.pointer),
            ),
          ),
          if (nav)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: PhoneNav(router: router, onTop: toTop),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: Space.s6 + bottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ValueListenableBuilder<UpdateState>(
                  valueListenable: app.updates.state,
                  builder: (_, now, _) => now.stage == UpdateStage.none || now.hidden
                      ? const SizedBox.shrink()
                      : UpdateNote(now),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: app.offline,
                  builder: (_, offline, _) =>
                      offline ? const OfflineNote() : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// A newer Watcher, as one line at the bottom: found, downloading, then a tap to install. A
// computer restarts as the new version; a phone hands it to Android's installer. "Not now"
// hides it, and Settings still offers it.
class UpdateNote extends StatelessWidget {
  const UpdateNote(this.now, {super.key});

  final UpdateState now;

  @override
  Widget build(BuildContext context) {
    final found = now.update!;
    final v = found.version;
    final phone = Platform.isAndroid;
    final (String said, String? act) = switch (now.stage) {
      UpdateStage.found => ('Watcher $v is out.', 'Update'),
      UpdateStage.downloading => ('Downloading Watcher $v… ${(now.progress * 100).round()}%', null),
      UpdateStage.ready => ('Watcher $v is ready.', phone ? 'Install' : 'Restart to update'),
      UpdateStage.installing => ('Updating Watcher…', null),
      UpdateStage.waiting => (now.message, 'Install'),
      UpdateStage.failed => (now.message, 'Try again'),
      UpdateStage.none => ('', null),
    };
    return Container(
      margin: const EdgeInsets.fromLTRB(Space.s4, 0, Space.s4, Space.s2),
      padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s1),
      decoration: BoxDecoration(
        color: Tone.surface2,
        border: Border.all(color: Tone.rule),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.s4,
        children: [
          Text(said, style: textStyle(size: TypeSize.fs15, height: 1.4)),
          if (act != null) LinkButton(label: act, onTap: () => unawaited(app.updates.install())),
          if (now.stage != UpdateStage.installing)
            LinkButton(label: 'Not now', onTap: app.updates.dismiss),
        ],
      ),
    );
  }
}

// Said while the device can't reach Watcher, so it's clear why only some things work.
class OfflineNote extends StatelessWidget {
  const OfflineNote({super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Flexible(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: Space.s4),
          padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s2),
          decoration: BoxDecoration(
            color: Tone.surface2,
            border: Border.all(color: Tone.rule),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            'Offline. Downloaded films still play, and Watcher reconnects by itself.',
            textAlign: TextAlign.center,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
          ),
        ),
      ),
    ],
  );
}
