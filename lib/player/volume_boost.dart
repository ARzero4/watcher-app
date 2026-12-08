// The player's volume comes first, the device's only at its ends. The player's own volume runs
// from silent to [boostTop] (200%), and each step of a key, the wheel, a swipe, the menu or a
// remote moves it by the same amount all the way, 100% to 200% included. Only once it's at
// 200% and more is asked does the device's own volume go up; only once it's down at 5% and
// less is asked does the device's go down. So the device's volume (the computer's, the phone's
// media volume) is left as it was unless the player's has nowhere further to go.

// The loudest the player goes: mpv's volume-max (engine.dart). Anything louder would only clip.
const boostTop = 2.0;
// The quietest a step takes the player's own volume before the device's is lowered instead.
const volumeLeast = 0.05;
// One press of a volume key, one turn of the wheel.
const volumeStep = 0.05;

const _slack = 1e-6;

// The player's volume ([app], 0 to [boostTop]) and the device's ([device], 0 to 1; null where it
// can't be followed or set), after one step of [by] (up when above 0).
({double app, double? device}) stepLoudness({
  required double app,
  required double? device,
  required double by,
}) {
  double round(double v) => (v * 100).round() / 100;
  if (by > 0) {
    if (app < boostTop - _slack) {
      return (app: round((app + by).clamp(0.0, boostTop)), device: device);
    }
    // The player at its loudest: the device's volume, if there is one to raise.
    if (device == null) return (app: boostTop, device: null);
    return (app: boostTop, device: round((device + by).clamp(0.0, 1.0)));
  }
  if (by < 0) {
    if (app > volumeLeast + _slack) {
      return (app: round((app + by).clamp(volumeLeast, boostTop)), device: device);
    }
    // The player at its quietest step: the device's volume.
    if (device == null) return (app: app, device: null);
    return (app: app, device: round((device + by).clamp(0.0, 1.0)));
  }
  return (app: app, device: device);
}

// "Volume 150%", the player's own.
String volumeText(double app) => 'Volume ${(app * 100).round()}%';

// "Device volume 60%", when a step moved the device's instead.
String deviceVolumeText(double device) => 'Device volume ${(device * 100).round()}%';
