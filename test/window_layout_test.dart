// The layouts a window can be dragged to: the player's bottom row at 344, 721 and 850 px at each
// display size, the header's layouts and the country picker, a 720p TV, and a tablet's
// orientation told by its whole screen.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/android/host.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/player/bottom_tools.dart';
import 'package:watcher/shell/header.dart';

void main() {
  tearDown(() {
    handheld = false;
    onTv = false;
  });

  // The bottom row's padding (Space.s3 each side).
  const padding = 24.0;

  group('the player\'s bottom row', () {
    // A computer's display sizes, and a phone's (its recommended size is 0.85 or 0.9).
    const computer = [0.9, 1.0, 1.1, 1.2];
    const phone = [0.75, 0.85, 0.95, 1.05];

    void fitsEverywhere({required List<double> factors, required bool isPhone}) {
      handheld = isPhone;
      for (final window in const [344.0, 721.0, 850.0]) {
        for (final k in factors) {
          final size = Size(window / k, 700 / k);
          final layout = phoneLayout(size);
          for (final touch in [false, true]) {
            for (final hasNext in [false, true]) {
              for (final seek in [false, true]) {
                final row = size.width - padding;
                final fit = bottomTools(
                  width: row,
                  phone: layout,
                  touch: touch,
                  narrow: size.width < 600,
                  seek: seek,
                  hasNext: hasNext,
                  android: isPhone,
                );
                expect(
                  fit.width,
                  lessThanOrEqualTo(row),
                  reason: '$window px, display size x$k, touch $touch',
                );
              }
            }
          }
        }
      }
    }

    test('fits a computer window at every display size, the volume open', () {
      fitsEverywhere(factors: computer, isPhone: false);
    });

    test('fits a phone at every display size, the volume open', () {
      fitsEverywhere(factors: phone, isPhone: true);
    });

    test('a roomy window keeps every button; a small one drops the menu\'s first', () {
      final wide = bottomTools(
        width: 850 - padding,
        phone: false,
        touch: false,
        narrow: false,
        seek: true,
        hasNext: true,
        android: false,
      );
      expect([wide.skip, wide.pip, wide.audio, wide.aspect, wide.next], everyElement(isTrue));
      expect(wide.slider, sliderWidth);
      final small = bottomTools(
        width: 344 - padding,
        phone: true,
        touch: false,
        narrow: true,
        seek: true,
        hasNext: true,
        android: false,
      );
      // Play, next, volume, subtitles, settings and fullscreen stay; aspect ratio, which the
      // menu has too, goes.
      expect([small.subtitles, small.next, small.sound], everyElement(isTrue));
      expect(small.aspect, isFalse);
      expect(small.width, lessThanOrEqualTo(344 - padding));
    });
  });

  group('the header', () {
    test('each layout keeps its own height, and a TV is asked first', () {
      expect(Header.layoutFor(const Size(344, 700)), 'phone');
      expect(Header.layoutFor(const Size(721, 700)), 'two rows');
      expect(Header.layoutFor(const Size(850, 700)), 'two rows');
      expect(Header.layoutFor(const Size(1500, 900)), 'one row');
      onTv = true;
      expect(Header.layoutFor(const Size(640, 360)), 'tv');
      expect(Header.heightFor(const Size(640, 360)), tvHeaderHeight);
    });

    test('the country is left to Settings until there is room for it', () {
      // Between 721 and 850 the two-row header's tools would run into the window's buttons.
      expect(countryInHeaderFrom, greaterThan(850));
      expect(countryInHeaderFrom, lessThan(headerWraps));
    });
  });

  test('a TV reporting 640 x 360 (720p) never gets the phone layout', () {
    onTv = true;
    expect(phoneLayout(const Size(640, 360)), isFalse);
    expect(phoneLayout(const Size(360, 640)), isFalse);
    onTv = false;
    expect(phoneLayout(const Size(640, 360)), isTrue);
  });

  test('a tablet\'s player left from split screen isn\'t held upright', () {
    // Told by the whole screen's short side, not the small window's.
    expect(AndroidHost.orientationsFor(shortest: 800), isEmpty);
    expect(AndroidHost.orientationsFor(shortest: 400), [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    onTv = true;
    expect(AndroidHost.orientationsFor(shortest: 400), isEmpty);
  });
}
