import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/prefs.dart';

void main() {
  test('a series keeps its own sound and subtitle language; films keep the general ones', () {
    final dir = Directory.systemTemp.createTempSync('watcher-prefs-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/prefs.json');
    final prefs = PlayerPrefs(file);
    expect(prefs.get<String>('audioLang'), 'hin');

    // Japanese while an anime plays: that anime's own.
    prefs.series = 'an-anime';
    prefs.set({'audioLang': 'jpn', 'subLang': 'eng', 'volume': 0.5});
    expect(prefs.get<String>('audioLang'), 'jpn');
    // A film afterwards keeps Hindi; the volume, not a language, is everyone's.
    prefs.series = null;
    expect(prefs.get<String>('audioLang'), 'hin');
    expect(prefs.number('volume'), 0.5);
    // Another series has nothing of its own yet: the general ones.
    prefs.series = 'a-drama';
    expect(prefs.get<String>('audioLang'), 'hin');
    // Chosen outside any series, the general one changes.
    prefs.series = null;
    prefs.set({'subLang': 'hin'});
    prefs.series = 'an-anime';
    expect(prefs.get<String>('subLang'), 'eng');

    // Remembered after a restart.
    final again = PlayerPrefs(file)..series = 'an-anime';
    expect(again.get<String>('audioLang'), 'jpn');
    again.series = null;
    expect(again.get<String>('audioLang'), 'hin');
    expect(again.get<String>('subLang'), 'hin');
  });
}
