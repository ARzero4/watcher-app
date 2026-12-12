// The hidden player's sound files: each its own, and one that was never written is heard as
// nothing rather than an error.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/sound_sampler.dart';

void main() {
  test('every sound file has a name of its own, so two players never share one', () {
    final names = {for (var i = 0; i < 5; i++) soundFileName('listen'), soundFileName('print')};
    expect(names, hasLength(6));
    expect(names.every((n) => n.endsWith('.wav') && n.contains('$pid')), isTrue);
  });

  test('a sound file the decode never wrote is heard as nothing, not an error', () async {
    final missing = File('${Directory.systemTemp.path}/${soundFileName('listen')}');
    expect(await hearFile(missing, 0), isNull);
  });
}
