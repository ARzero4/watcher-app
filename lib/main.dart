import 'dart:async';
import 'dart:io';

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
import 'data/filters.dart' show browsePaths;
import 'design/tap.dart' show TouchWatch, openLink;
import 'home/widgets.dart' show LinkButton;
import 'shell/about_page.dart';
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
  await AndroidHost.start(selfTest: shots.isNotEmpty);
  if (Platform.isAndroid && shots.isNotEmpty) await Directory(shots).create(recursive: true);
  await setUpWindow();
  app = await App.start();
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
  runApp(const Watcher());
}

final _phone = Platform.isAndroid || Platform.isIOS;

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
    builder: (context, child) => TouchWatch(child: portraitFrame(context, child)),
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

  // Watcher is shared by hand now, with no release page to ask, so the check stays off. Set this
  // to true if releases are published again (lib/shell/update_check.dart says where).
  static const _askForUpdates = false;
  void lookForUpdate() {
    if (_askForUpdates && !preview && shots.isEmpty) unawaited(app.updates.run());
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
      // Any newer catalogue arrives quietly, for the next start.
      unawaited(app.file.update());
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
  }

  void scheduleRenewal() {
    renewal?.cancel();
    renewal = Timer(app.api.renewIn, () async {
      final answer = await app.api.renew();
      if (!mounted) return;
      if (answer.ok && app.offline.value) {
        app.offline.value = false;
        unawaited(app.pullSync());
        unawaited(app.file.update());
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
    // A phone keeps clear of notches, the status bar and the gesture bar.
    body: SafeArea(
      left: _phone,
      top: _phone,
      right: _phone,
      bottom: _phone,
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

class _ShellState extends State<Shell> {
  final router = AppRouter();
  final scroll = ScrollController();
  // Where each address was left, so going back lands in the same place.
  final left = <Uri, double>{};
  late Uri at = router.here;
  bool raised = false;
  double? headerHeight;

  void onRoute() {
    if (scroll.hasClients) left[at] = scroll.offset;
    at = router.here;
    setState(() {});
    if (router.refined) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      scroll.jumpTo((left[router.here] ?? 0).clamp(0, scroll.position.maxScrollExtent));
    });
  }

  @override
  void initState() {
    super.initState();
    router.addListener(onRoute);
    if (shots.isNotEmpty) selfPortrait();
    scroll.addListener(() {
      final now = scroll.offset > 4;
      if (now != raised) setState(() => raised = now);
    });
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
      '/about' => box(const AboutPage()),
      _ => box(NotFoundPage(router: router)),
    };
  }

  // Android's back: whatever is open closes first, then the app's own history, and only Home
  // leaves the app. Dialogs and sheets are routes, so they close before this is asked.
  void onBack() => BackSteps.press(router, leave: () => unawaited(SystemNavigator.pop()));

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) onBack();
    },
    child: content(context),
  );

  Widget content(BuildContext context) {
    // The player fills the window: no header, nothing to scroll.
    final parts = router.path.split('/');
    if (parts.length == 3 && parts[1] == 'watch') {
      return WatchPage(key: ValueKey(router.here), slug: parts[2], router: router);
    }
    // Back and forward as in a browser: the mouse's side buttons, Alt+Left and Alt+Right, or
    // ⌘[ and ⌘] on a Mac.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): router.back,
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): router.forward,
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): router.back,
        const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true): router.forward,
      },
      child: Focus(autofocus: true, child: browsing()),
    );
  }

  Widget browsing() {
    final top = headerHeight ?? Header.heightFor(MediaQuery.sizeOf(context).width);
    return Listener(
      onPointerDown: (e) {
        if (e.buttons == kBackMouseButton) router.back();
        if (e.buttons == kForwardMouseButton) router.forward();
      },
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Tone.screen)),
          CustomScrollView(
            key: ValueKey(router.path),
            controller: scroll,
            slivers: [
              SliverPadding(padding: EdgeInsets.only(top: top)),
              page(top),
            ],
          ),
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
          Positioned(
            left: 0,
            right: 0,
            bottom: Space.s6,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ValueListenableBuilder<UpdateNotice?>(
                  valueListenable: app.updates.available,
                  builder: (_, found, _) => found == null ? const SizedBox.shrink() : UpdateNote(found),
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

// A newer Watcher is out: one line, with the release page a click away. "Not now" hides it until
// a still newer one appears.
class UpdateNote extends StatelessWidget {
  const UpdateNote(this.found, {super.key});

  final UpdateNotice found;

  @override
  Widget build(BuildContext context) => Container(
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
        Text(
          'Watcher ${found.version} is ready.',
          style: textStyle(size: TypeSize.fs15, height: 1.4),
        ),
        LinkButton(label: 'Get it', onTap: () => openLink(found.page.toString())),
        LinkButton(label: 'Not now', onTap: () => unawaited(app.updates.dismiss())),
      ],
    ),
  );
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
