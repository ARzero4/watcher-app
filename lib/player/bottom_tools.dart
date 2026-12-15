// Which of the player's buttons fit along its bottom row. A small window, a phone or a larger
// display size has room for fewer; the ones left out first are also in the player's menu or have
// keys of their own. Aspect ratio and Previous episode aren't on the row at all (the A key, the
// menu's Picture and Episodes have them). Audio has a button of its own beside Subtitles.

// Each button's width, and the volume slider's when it slides out.
const toolWidth = 44.0;
const sliderWidth = 92.0;
// The gap before the time, and the room the time takes when it sits in the row.
const _gap = 8.0;
const timesWidth = 110.0;

class BottomTools {
  const BottomTools({
    required this.subtitles,
    required this.audio,
    required this.next,
    required this.sound,
    required this.skip,
    required this.pip,
    required this.slider,
    required this.times,
  });

  final bool subtitles, audio, next, sound, skip, pip;
  // How wide the volume slider opens; 0 when there's no room for it.
  final double slider;
  // Whether the time sits in the row (it goes above the bar when the row is narrow).
  final bool times;

  // The least the row takes with these buttons, the slider open: Play, Player settings and
  // Fullscreen always show.
  double get width =>
      toolWidth * 3 +
      _gap +
      (times ? timesWidth : 0) +
      [subtitles, audio, next, sound, pip].where((b) => b).length * toolWidth +
      (skip ? toolWidth * 2 : 0) +
      slider;
}

// [width] is the row's own, inside its padding. [phone] is the phone layout, [narrow] a row
// with the time above it, [seek] a film that can be skipped through, [hasNext] a next episode,
// [phoneHeld] an Android phone, which goes into the system's small window by itself and so has
// no Mini player button.
BottomTools bottomTools({
  required double width,
  required bool phone,
  required bool touch,
  required bool narrow,
  required bool seek,
  required bool hasNext,
  required bool android,
  bool phoneHeld = false,
}) {
  var room = width - toolWidth * 3 - _gap - (narrow ? 0 : timesWidth);
  bool fits(bool wanted, double needs) {
    if (!wanted || room < needs) return false;
    room -= needs;
    return true;
  }

  // Most wanted first.
  final subtitles = fits(true, toolWidth);
  final audio = fits(true, toolWidth);
  final next = fits(hasNext, toolWidth);
  final sound = fits(true, toolWidth);
  final pip = fits((!phone || android) && !phoneHeld, toolWidth);
  final skip = fits(seek && !phone, toolWidth * 2);
  // The slider opens under touch, or on hover outside the phone layout; a little less room
  // than its own still makes a usable slider.
  var slider = 0.0;
  if (sound && (touch || !phone) && room >= 60) {
    slider = room < sliderWidth ? room : sliderWidth;
    room -= slider;
  }
  return BottomTools(
    subtitles: subtitles,
    audio: audio,
    next: next,
    sound: sound,
    skip: skip,
    pip: pip,
    slider: slider,
    times: !narrow,
  );
}
