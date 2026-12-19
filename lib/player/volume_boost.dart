// The player's volume comes first, the device's only at its ends. The player's own volume runs
// from silent to [boostTop] (200%), and each step of a key, the wheel, a swipe, the menu or a
// remote moves it by the same amount all the way, 100% to 200% included. Only once it's at
// 200% and more is asked does the device's own volume go up; only once it's down at 5% and
// less is asked does the device's go down. So the device's volume (the computer's, the phone's
// media volume) is left as it was unless the player's has nowhere further to go, and a step the
// other way undoes that first (DeviceMark).

import 'dart:math' show log, ln10, max, min, pow;

// The loudest the player goes: twice the film's own loudness (+6 dB), past 100% by a boost in
// the sound's filters ([boostDb]) with a limiter after it, so it doesn't clip.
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

// What mpv is told for a share of the film's loudness ([share], 0 to 1: the player's volume up
// to 100%, times the sleep timer's fade and the duck under another app's sound). mpv's own
// volume is cubic (its 50 is an eighth as loud), so the share's cube root, never past 100.
double mpvVolumeFor(double share) => 100 * pow(share.clamp(0.0, 1.0), 1 / 3).toDouble();

// The boost past 100% ([app] 1 to [boostTop]), in dB, put at the end of the sound's filters
// (engine.dart); 0 at 100% and below. 200% is +6 dB, twice as loud as the film.
double boostDb(double app) {
  if (app <= 1 + _slack) return 0;
  final db = 20 * log(min(app, boostTop)) / ln10;
  return (db * 10).round() / 10;
}

// The boost's filter: the gain, then a limiter so peaks lifted past full are pressed down rather
// than clipped. Null with no boost.
String? boostFilter(double app) {
  final db = boostDb(app);
  return db <= 0 ? null : boostFilterAt(db);
}

// The boost's filter at [db] (0 too: once in the chain it stays, and a step changes its gain in
// place, engine.dart's _setBoost). Its volume filter is the one the gain is sent to.
String boostFilterAt(double db) => '@boost:lavfi=[volume=${db}dB,alimiter=limit=0.97]';
