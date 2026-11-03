// Volume past 100%. Turning the volume up when it's already full turns on a boost of the
// player's own, a quarter at a time (125%, 150%, …) up to [boostTop]; turning it down takes
// the boost back to 100% first, and only then lowers the volume. This boost lasts for one film.
//
// The boost set by hand in the player's settings stays as it was: the louder of the two plays.
// So a hand-set 150% is where turning up past full starts from (the next step is 175%), and
// turning down past it hands back to the hand-set boost rather than going below it.

// The loudest the player goes: mpv's volume-max (engine.dart), which the hand-set boost's top
// matches too. Anything louder would only clip.
const boostTop = 2.0;
const boostStep = 0.25;

// Volume at or above this counts as full; a phone's few volume steps can land just under 1.
const _full = 0.999;
const _slack = 1e-6;

typedef Loudness = ({double volume, double boost});

// One press of a volume key, or one turn of the wheel: [by] is the change asked for, as a
// share of full volume. [boost] is the boost turned on this way (1 when off), [hand] the one
// set in the settings.
Loudness stepVolume({
  required double volume,
  required double boost,
  required double by,
  double hand = 1,
}) {
  if (by > 0) {
    if (volume < _full) return (volume: (volume + by).clamp(0.0, 1.0), boost: boost);
    final from = boost > hand ? boost : hand;
    final next = ((from / boostStep + _slack).floor() + 1) * boostStep;
    // At the top it stays there; a hand-set boost already at the top needs nothing more.
    return (volume: 1.0, boost: next <= boostTop ? next : (boost > 1 ? boostTop : boost));
  }
  if (by < 0 && boost > 1 && boost > hand) {
    final next = ((boost / boostStep - _slack).ceil() - 1) * boostStep;
    return (volume: volume, boost: next <= hand || next <= 1 ? 1.0 : next);
  }
  // Below full there's no boost of this kind.
  return (volume: (volume + by).clamp(0.0, 1.0), boost: by < 0 ? 1.0 : boost);
}

// Volume and boost as one scale, for a finger dragged up and down the picture: 0 is silent,
// 1 is full, and above that is the boost, so 1.5 is 150%.
double loudnessLevel(double volume, double boost) => boost > 1 ? boost : volume;

// A point on that scale. Past full, the boost moves a step at a time like the keys.
Loudness loudnessAt(double level) {
  if (level <= 1) return (volume: level.clamp(0.0, 1.0), boost: 1.0);
  final steps = ((level - 1) / boostStep + _slack).floor();
  return (volume: 1.0, boost: (1 + steps * boostStep).clamp(1.0, boostTop));
}

// The boost that plays: the louder of the hand-set one and the one turned on by the volume.
double playingBoost(double hand, double auto) => (hand > auto ? hand : auto).clamp(1.0, boostTop);

// "Volume 80%", or with the boost on "Volume 150%".
String volumeText(double volume, {double boost = 1, double hand = 1}) => boost > 1
    ? 'Volume ${(playingBoost(hand, boost) * 100).round()}%'
    : 'Volume ${(volume * 100).round()}%';
