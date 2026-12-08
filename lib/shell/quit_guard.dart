// On a computer, closing Watcher or restarting it to update stops what's under way: downloads
// running or waiting, and a film in the small window (or the mini player). Then it asks first;
// an update can wait until Watcher closes instead ("Update when Watcher closes"). With nothing
// under way, nothing is asked.
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/mini_player.dart';
import 'window_bar.dart';

abstract final class QuitGuard {
  // Set up once at the start (main.dart). Nothing on a phone, which doesn't quit this way.
  static void watch() {
    if (Platform.isAndroid || Platform.isIOS) return;
    mayClose = () async => await _ask(updating: false) != null;
    whenClosed = app.updates.installAtClose;
    app.updates.askBeforeUpdate = () async {
      final busy = underWay();
      if (busy == null) return 'now';
      return _ask(updating: true, busy: busy);
    };
  }

  // What quitting would stop, said as a sentence, or null when nothing is under way.
  static String? underWay() {
    final d = app.downloads;
    final downloading = d.active.length + d.waiting.length + d.retrying.length;
    final film = pictureInPicture.value || MiniPlayer.shared.docked != null;
    if (downloading == 0 && !film) return null;
    final what = [
      if (downloading > 0) downloading == 1 ? 'a download' : '$downloading downloads',
      if (film) 'the film in the small window',
    ].join(' and ');
    return 'This stops $what. Downloads carry on from where they were the next time.';
  }

  // 'now' (or, for closing, anything but null) goes ahead; 'later' updates when Watcher closes;
  // null stays.
  static Future<String?> _ask({required bool updating, String? busy}) async {
    final said = busy ?? underWay();
    if (said == null) return 'now';
    final context = _navigatorContext();
    if (context == null) return 'now';
    return showDialog<String>(
      context: context,
      barrierColor: Tone.veil,
      builder: (context) => Center(
        child: Container(
          width: 420,
          margin: const EdgeInsets.symmetric(horizontal: Space.s4),
          padding: const EdgeInsets.all(Space.s6),
          decoration: BoxDecoration(
            color: Tone.surface2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Tone.edgeSide),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  updating ? 'Restart to update now?' : 'Quit Watcher?',
                  style: textStyle(size: TypeSize.fs21, weight: 600),
                ),
                const SizedBox(height: Space.s3),
                Text(said, style: textStyle(color: Tone.silver)),
                const SizedBox(height: Space.s6),
                Wrap(
                  spacing: Space.s2,
                  runSpacing: Space.s2,
                  children: [
                    FilterButton(
                      label: updating ? 'Update now' : 'Quit',
                      onTap: () => Navigator.of(context).pop('now'),
                    ),
                    if (updating)
                      FilterButton(
                        label: 'Update when Watcher closes',
                        onTap: () => Navigator.of(context).pop('later'),
                      ),
                    FilterButton(label: 'Cancel', onTap: () => Navigator.of(context).pop()),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The app's navigator, for a question asked from outside any page (the window's close).
  static BuildContext? _navigatorContext() {
    BuildContext? found;
    void look(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is NavigatorState) {
        found = e;
        return;
      }
      e.visitChildElements(look);
    }

    WidgetsBinding.instance.rootElement?.visitChildElements(look);
    return found;
  }
}
