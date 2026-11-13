// A still from the film under the pointer on the timeline, on a computer: a second, silent
// player with no picture of its own opens the same copy, goes to the point and takes a still.
// Only for what's already on this device (through the fast lane, or a downloaded file), and only
// over the part already loaded, so a preview costs no extra download: through the lane it reads
// an address of its own (FastLane.stills) that hands over only what the lane has, and the lane
// fetches nothing around the points it looks at. Where the engine can't take a still, or the
// lane has nothing there yet, the timeline shows the time alone, as before.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'fast_lane.dart';

class SeekPreview {
  SeekPreview(String url, this.headers) : url = FastLane.stills(url);

  final String url;
  final Map<String, String> headers;

  // The still last taken and where it's from.
  final shown = ValueNotifier<({Duration at, Uint8List image})?>(null);

  Player? _player;
  Future<bool>? _ready;
  Timer? _wait;
  Duration? _asked;
  bool _busy = false;
  bool _closed = false;

  // A copy that's local: the fast lane on this device, or a downloaded file. Not a file Android
  // handed over (fd://N): a second player reading the same descriptor would move the film's own
  // place in it. Not a torrent either (the helper's http://127.0.0.1:<port>/film/<id>/<file>):
  // each point a preview looked at would become a place the helper fetches first, competing with
  // the film itself.
  static bool fits(String url) {
    if (url.startsWith('http://127.0.0.1')) {
      return !(Uri.tryParse(url)?.path.startsWith('/film/') ?? true);
    }
    return url.startsWith('file:') || !url.contains('://');
  }

  // The pointer rests near [at]: a still is taken once it settles.
  void want(Duration at) {
    if (_closed) return;
    final last = shown.value?.at;
    // Close enough to the one showing.
    if (last != null && (last - at).abs() < const Duration(seconds: 4)) return;
    // The same point asked again while its wait runs: the timeline redraws with every move of a
    // playing film, and starting the wait over each time meant a still came only when paused.
    final asked = _asked;
    if (asked != null &&
        _wait?.isActive == true &&
        (asked - at).abs() < const Duration(seconds: 1)) {
      return;
    }
    _asked = at;
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 180), () => unawaited(_take()));
  }

  Future<bool> _start() async {
    try {
      final p = _player = Player(
        configuration: const PlayerConfiguration(
          title: 'Watcher preview',
          muted: true,
          bufferSize: 8 * 1024 * 1024,
        ),
      );
      final native = p.platform;
      if (native is NativePlayer) {
        // Nothing but the picture, decoded on the processor, at the nearest whole frame, made
        // 320 wide before the still is taken (stills come after the picture's filters): a 4K
        // film's still was taken and made into a JPEG at full size, up to two seconds of work
        // and tens of megabytes each, for a box 160 wide. Decoding skips the smoothing a still
        // that small can't show.
        for (final (name, value) in const [
          ('aid', 'no'),
          ('sid', 'no'),
          ('hwdec', 'no'),
          ('hr-seek', 'no'),
          ('vf', 'scale=320:-2'),
          ('vd-lavc-skiploopfilter', 'all'),
          ('vd-lavc-fast', 'yes'),
          ('cache', 'no'),
          ('demuxer-max-bytes', '8388608'),
        ]) {
          await native.setProperty(name, value);
        }
      }
      await p.open(Media(url, httpHeaders: headers), play: false);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _take() async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      if (!await (_ready ??= _start())) return;
      final p = _player;
      while (!_closed && p != null && _asked != null) {
        final at = _asked!;
        _asked = null;
        await p.seek(at);
        // A moment for the frame at the new place to be decoded.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final image = await p.screenshot(format: 'image/jpeg');
        if (_closed) return;
        if (image != null && image.isNotEmpty) shown.value = (at: at, image: image);
      }
    } on Object {
      // No still this time; the time still shows.
    } finally {
      _busy = false;
    }
  }

  Future<void> dispose() async {
    _closed = true;
    _wait?.cancel();
    shown.dispose();
    await _player?.dispose();
  }
}
