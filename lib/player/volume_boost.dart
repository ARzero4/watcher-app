// The player's volume comes first, the device's only at its ends. The player's own volume runs
// from silent to [boostTop] (200%), and each step of a key, the wheel, a swipe, the menu or a
// remote moves it by the same amount all the way, 100% to 200% included. Only once it's at
// 200% and more is asked does the device's own volume go up; only once it's down at 5% and
// less is asked does the device's go down. So the device's volume (the computer's, the phone's
// media volume) is left as it was unless the player's has nowhere further to go, and a step the
// other way undoes that first (DeviceMark).

import 'dart:math' show max, min;

// The loudest the player goes: mpv's volume-max (engine.dart). Anything louder would only clip.
const boostTop = 2.0;
// The quietest a step takes the player's own volume before the device's is lowered instead.
const volumeLeast = 0.05;
// One press of a volume key, one turn of the wheel.
const volumeStep = 0.05;

const _slack = 1e-6;

// What a step at one of the player's ends did to the device's volume: raised it, at 200%, or
// lowered it, at 5%, from [from]. The way back retraces it: after the device was raised, a step
// down lowers the device back to [from] before the player's own volume comes down; after it was
// lowered, a step up brings the device back first. Let go once the device is back at [from], the
// player's volume has left that end, or the device was moved past [from] by something else.
typedef DeviceMark = ({double from, bool raised});

// The player's volume ([app], 0 to [boostTop]) and the device's ([device], 0 to 1; null where it
// can't be followed or set), after one step of [by] (up when above 0), with the [mark] the step
// before left.
({double app, double? device, DeviceMark? mark}) stepLoudness({
  required double app,
  required double? device,
  required double by,
  DeviceMark? mark,
}) {
  double round(double v) => (v * 100).round() / 100;
  if (mark != null) {
    final atEnd = mark.raised ? app >= boostTop - _slack : app <= volumeLeast + _slack;
    final away =
        device != null && (mark.raised ? device > mark.from + _slack : device < mark.from - _slack);
    if (!atEnd || !away) mark = null;
  }
  if (by > 0) {
    // The device lowered at the player's quietest: back up to where it was, first.
    if (mark != null && !mark.raised) {
      final to = round(min(mark.from, device! + by));
      return (app: app, device: to, mark: to >= mark.from - _slack ? null : mark);
    }
    if (app < boostTop - _slack) {
      return (app: round((app + by).clamp(0.0, boostTop)), device: device, mark: null);
    }
    // The player at its loudest: the device's volume, if there is one to raise.
    if (device == null) return (app: boostTop, device: null, mark: null);
    final to = round((device + by).clamp(0.0, 1.0));
    return (
      app: boostTop,
      device: to,
      mark: to > device + _slack ? (mark ?? (from: device, raised: true)) : mark,
    );
  }
  if (by < 0) {
    // The device raised at the player's loudest: back down to where it was, first.
    if (mark != null && mark.raised) {
      final to = round(max(mark.from, device! + by));
      return (app: app, device: to, mark: to <= mark.from + _slack ? null : mark);
    }
    if (app > volumeLeast + _slack) {
      return (app: round((app + by).clamp(volumeLeast, boostTop)), device: device, mark: null);
    }
    // The player at its quietest step: the device's volume.
    if (device == null) return (app: app, device: null, mark: null);
    final to = round((device + by).clamp(0.0, 1.0));
    return (
      app: app,
      device: to,
      mark: to < device - _slack ? (mark ?? (from: device, raised: false)) : mark,
    );
  }
  return (app: app, device: device, mark: mark);
}

// "Volume 150%", the player's own.
String volumeText(double app) => 'Volume ${(app * 100).round()}%';

// "Device volume 60%", when a step moved the device's instead.
String deviceVolumeText(double device) => 'Device volume ${(device * 100).round()}%';
