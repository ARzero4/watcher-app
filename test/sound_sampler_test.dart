// The hidden player's sound files (for intro fingerprints): each its own.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/sound_sampler.dart';

void main() {
  test('every sound file has a name of its own, so two players never share one', () {
    final names = {for (var i = 0; i < 5; i++) soundFileName('print')};
    expect(names, hasLength(5));
    expect(names.every((n) => n.endsWith('.wav') && n.contains('$pid')), isTrue);
  });
}
