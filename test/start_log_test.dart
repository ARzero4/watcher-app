// The start log (start_log.dart): each Play's start kept on the device, the last hundred, with
// hosts only, never an address's path or query (where a debrid or add-on token lives).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/start_log.dart';

void main() {
  test('keeps the last hundred starts, oldest gone first', () async {
    final folder = Directory.systemTemp.createTempSync('starts');
    addTearDown(() => folder.deleteSync(recursive: true));
    final log = StartLog(File('${folder.path}/starts.json'));
    expect(log.read(), isEmpty);
    for (var i = 0; i < StartLog.most + 5; i++) {
      await log.add({'n': i});
    }
    final kept = log.read();
    expect(kept, hasLength(StartLog.most));
    expect(kept.first['n'], 5);
    expect(kept.last['n'], StartLog.most + 4);
  });

  test('a link is kept as its host alone', () {
    expect(hostOnly('https://dl.example.com/d/ABC123TOKEN/film.mkv?key=secret'), 'dl.example.com');
    expect(hostOnly(null), '');
    expect(hostOnly('magnet:?xt=urn:btih:abc'), '');
  });
}
