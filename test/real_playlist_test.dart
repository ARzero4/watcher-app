// Reads a real, public HLS list (an open film hosted for player testing). Run by hand: it uses the
// internet. flutter test test/real_playlist_test.dart with REAL=yes set
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/playlists.dart';

void main() {
  test('a real HLS list', () async {
    final plan = await planHls(
      'https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8',
      (url) => fetchText(url, const {}),
    );
    // ignore: avoid_print
    print(
      'pieces ${plan.video.pieces.length}, ${plan.video.type}, first ${plan.video.pieces.first.url}',
    );
    expect(plan.video.pieces.length, greaterThan(10));
  }, skip: Platform.environment['REAL'] == 'yes' ? false : 'uses the internet');
}
