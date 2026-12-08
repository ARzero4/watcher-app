// Which subtitle tracks inside a file the player takes by itself (watch_page.dart's
// restoreSubtitles): every line as text, not pictures and not forced.
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:watcher/player/watch_page.dart';

SubtitleTrack track(String id, {String? codec, String? title}) =>
    SubtitleTrack(id, title, 'eng', codec: codec);

void main() {
  test('picture subtitles and forced ones are not whole text', () {
    expect(WatchPageState.wholeTextTrack(track('1', codec: 'subrip', title: 'English')), isTrue);
    expect(WatchPageState.wholeTextTrack(track('2', codec: 'ass')), isTrue);
    expect(WatchPageState.wholeTextTrack(track('3', codec: 'hdmv_pgs_subtitle')), isFalse);
    expect(WatchPageState.pictureTrack(track('3', codec: 'hdmv_pgs_subtitle')), isTrue);
    expect(WatchPageState.wholeTextTrack(track('4', codec: 'dvd_subtitle')), isFalse);
    expect(
      WatchPageState.wholeTextTrack(track('5', codec: 'subrip', title: 'English Forced')),
      isFalse,
    );
    expect(
      WatchPageState.wholeTextTrack(track('6', codec: 'ass', title: 'Signs & Songs')),
      isFalse,
    );
    expect(
      WatchPageState.wholeTextTrack(track('7', codec: 'subrip', title: 'English SDH')),
      isTrue,
    );
  });
}
