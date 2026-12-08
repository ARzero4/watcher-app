// The mini player: the film shrinks into a box in a corner of Watcher, and the rest of the app
// stays usable at full size around it (browsing, search, title pages). It's the same player, not
// a new one: the shell (main.dart) gives it the same key in the box as in the full window, so the
// film, its copy and what's loaded ahead carry on as it moves between them.
import 'dart:async';
import 'dart:math' show max, min;

import 'package:material_ui/material_ui.dart';

import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/router.dart';

class MiniPlayer extends ChangeNotifier {
  MiniPlayer();

  static final shared = MiniPlayer();

  Uri? _docked;
  // The film in the box, by its player's address; null with no box.
  Uri? get docked => _docked;

  // The corner the box was left in, kept while Watcher runs.
  Alignment corner = Alignment.bottomRight;

  Uri? _keyed;
  GlobalKey? _key;

  // One key for the player at an address, the same in the box and in the full window. Another
  // address (the next episode, another film) gets a new one, so it opens a player of its own.
  GlobalKey keyFor(Uri address) {
    if (_key == null || _keyed != address) {
      _keyed = address;
      _key = GlobalKey(debugLabel: 'player');
    }
    return _key!;
  }

  void dock(Uri address) {
    if (_docked == address) return;
    _docked = address;
    notifyListeners();
  }

  // The box goes; its player closes with it, keeping its place as any player does.
  void close() {
    if (_docked == null) return;
    _docked = null;
    notifyListeners();
  }

  // Back to the full window, with the same player.
  void expand(AppRouter router) {
    final to = _docked;
    if (to == null) return;
    _docked = null;
    router.go('$to');
    notifyListeners();
  }

  // The next or the previous episode. In the box it takes the box's place, and the page being
  // looked at stays; in the full window the player moves to it.
  void toEpisode(AppRouter router, String href, {required bool mini}) {
    if (mini) return dock(Uri.parse(href));
    router.go(href, replace: true);
  }
}

// The box's size: 360 wide on a computer, a little bigger on a big window (up to half as big
// again at 2560 by 1440), and about two fifths of a phone's width. Always 16:9, and never taller
// than the window has room for, [clear] of the header and bars (a very short window).
@visibleForTesting
Size miniSize(Size window, {required bool phone, EdgeInsets clear = EdgeInsets.zero}) {
  final scale = min(window.width / 1280, window.height / 720).clamp(1.0, 1.5);
  final wanted = phone ? window.width * 0.44 : 360 * scale;
  final tall = window.height - clear.vertical - Space.s4 * 2;
  final width = max(0.0, min(min(wanted, window.width - Space.s4 * 2), tall * 16 / 9));
  return Size(width, width * 9 / 16);
}

// Where the box sits in [corner], [clear] of the header and a phone's bars.
@visibleForTesting
Offset miniPlace(Alignment corner, Size area, Size box, EdgeInsets clear) {
  const gap = Space.s4;
  final left = corner.x < 0 ? clear.left + gap : area.width - clear.right - gap - box.width;
  final top = corner.y < 0 ? clear.top + gap : area.height - clear.bottom - gap - box.height;
  return Offset(max(0, left), max(0, top));
}

// The box in its corner, over the pages. Dragged, it follows the pointer and settles in the
// nearest corner when let go. Place it as the last child of a Stack that fills the pages.
class MiniDock extends StatefulWidget {
  const MiniDock({
    super.key,
    required this.child,
    this.clear = EdgeInsets.zero,
    this.phone = false,
  });

  final Widget child;
  // What the box keeps clear of: the header, a phone's bar and its row of tabs.
  final EdgeInsets clear;
  final bool phone;

  @override
  State<MiniDock> createState() => _MiniDockState();
}

class _MiniDockState extends State<MiniDock> {
  Offset? dragged;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: LayoutBuilder(
      builder: (context, area) {
        final full = area.biggest;
        final box = miniSize(full, phone: widget.phone, clear: widget.clear);
        final at = dragged ?? miniPlace(MiniPlayer.shared.corner, full, box, widget.clear);
        final still = dragged != null || MediaQuery.disableAnimationsOf(context);
        // Empty space around the box lets clicks and taps through to the page.
        return Stack(
          children: [
            AnimatedPositioned(
              duration: still ? Duration.zero : const Duration(milliseconds: 160),
              curve: ease,
              left: at.dx,
              top: at.dy,
              width: box.width,
              height: box.height,
              child: GestureDetector(
                onPanStart: (_) => setState(() => dragged = at),
                onPanUpdate: (e) => setState(() {
                  final next = (dragged ?? at) + e.delta;
                  dragged = Offset(
                    next.dx.clamp(0.0, max(0.0, full.width - box.width)),
                    next.dy.clamp(0.0, max(0.0, full.height - box.height)),
                  );
                }),
                onPanEnd: (_) => settle(full, box),
                onPanCancel: () => settle(full, box),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Tone.screen,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Tone.ruleStrong),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, 0.5),
                        blurRadius: 24,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  // The nearest corner, by where the box's middle was let go.
  void settle(Size full, Size box) {
    final at = dragged;
    if (at == null) return;
    final middle = at + Offset(box.width / 2, box.height / 2);
    MiniPlayer.shared.corner = Alignment(
      middle.dx < full.width / 2 ? -1 : 1,
      middle.dy < full.height / 2 ? -1 : 1,
    );
    setState(() => dragged = null);
  }
}

// What the box shows over the film: a thin line for how far it's played, a spinner while it
// loads, and on hover (or a tap, on a touch screen) Play or Pause, back to the full window, and
// Close. A click on the picture, or a second tap, goes back to the full window too. Nothing here
// takes the keyboard from the page, but the three buttons are there for the arrows of a
// keyboard, a remote or a controller to reach, and show while one of them has the focus.
class MiniFrame extends StatefulWidget {
  const MiniFrame({
    super.key,
    required this.picture,
    required this.progress,
    required this.playing,
    required this.loading,
    required this.onPlay,
    required this.onExpand,
    required this.onClose,
    this.subtitles,
  });

  final Widget picture;
  final Widget? subtitles;
  final Widget progress;
  final bool playing, loading;
  final VoidCallback onPlay, onExpand, onClose;

  @override
  State<MiniFrame> createState() => _MiniFrameState();
}

class _MiniFrameState extends State<MiniFrame> {
  bool over = false, tapped = false, focused = false;
  Timer? hide;

  @override
  void dispose() {
    hide?.cancel();
    super.dispose();
  }

  // A tap shows the controls for a few seconds.
  void showForAWhile() {
    setState(() => tapped = true);
    hide?.cancel();
    hide = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => tapped = false);
    });
  }

  void pressed(VoidCallback action) {
    if (tapped) showForAWhile();
    action();
  }

  @override
  Widget build(BuildContext context) {
    final touch = touchOf(context);
    final controls = (over && !touch) || tapped || focused;
    // Kept in place while hidden, so the arrows can still reach them; a pointer can't press them.
    Widget button(Widget b) => IgnorePointer(
      ignoring: !controls,
      child: Opacity(opacity: controls ? 1 : 0, child: b),
    );
    // A click here leaves a search being typed as it is, cursor and all.
    return TextFieldTapRegion(
      child: MouseRegion(
        onEnter: (_) => setState(() => over = true),
        onExit: (_) => setState(() => over = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: touch && !tapped ? showForAWhile : widget.onExpand,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Tone.screen),
              widget.picture,
              ?widget.subtitles,
              if (widget.loading)
                const Center(
                  child: IgnorePointer(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Tone.print),
                    ),
                  ),
                ),
              if (controls)
                const IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.45))),
              Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (on) => setState(() => focused = on),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      top: Space.s1,
                      left: Space.s1,
                      child: button(
                        _MiniButton(
                          icon: Icons.open_in_full,
                          label: 'Back to the full player',
                          onTap: () => pressed(widget.onExpand),
                        ),
                      ),
                    ),
                    Positioned(
                      top: Space.s1,
                      right: Space.s1,
                      child: button(
                        _MiniButton(
                          icon: Icons.close,
                          label: 'Close the film',
                          onTap: () => pressed(widget.onClose),
                        ),
                      ),
                    ),
                    Center(
                      child: button(
                        _MiniButton(
                          icon: widget.playing ? Icons.pause : Icons.play_arrow,
                          label: widget.playing ? 'Pause' : 'Play',
                          big: true,
                          onTap: () => pressed(widget.onPlay),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(left: 0, right: 0, bottom: 0, height: 3, child: widget.progress),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.big = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool big;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    ring: 0,
    builder: (_, hover) => Container(
      width: big ? 44 : 32,
      height: big ? 44 : 32,
      decoration: BoxDecoration(
        color: hover ? const Color.fromRGBO(255, 255, 255, 0.16) : null,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(icon, size: big ? 30 : 18, color: Tone.print),
    ),
  );
}

// The thin line along the bottom: how far the film has played.
class MiniProgress extends StatelessWidget {
  const MiniProgress({super.key, required this.part});

  final double part;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ColoredBox(
      color: const Color.fromRGBO(255, 255, 255, 0.24),
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: part.clamp(0.0, 1.0),
        child: const ColoredBox(color: Tone.print),
      ),
    ),
  );
}
