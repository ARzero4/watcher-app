// What libmpv is told about sound. It decodes every format itself, then either fits the
// sound to the speakers, or passes it untouched to a receiver that decodes it.

enum Surround { automatic, stereo, surround51, surround71, receiver }

// Every format a receiver can take untouched, including Atmos and DTS:X, which travel
// inside E-AC-3, TrueHD and DTS-HD.
const passthroughFormats = 'ac3,eac3,dts,dts-hd,truehd';

Map<String, String> audioOptions(Surround mode) => {
  'audio-channels': switch (mode) {
    Surround.automatic || Surround.receiver => 'auto',
    Surround.stereo => 'stereo',
    Surround.surround51 => '5.1',
    Surround.surround71 => '7.1',
  },
  'audio-spdif': mode == Surround.receiver ? passthroughFormats : '',
  // A receiver needs the audio device to itself for TrueHD and DTS-HD.
  'audio-exclusive': mode == Surround.receiver ? 'yes' : 'no',
  // Keeps dialogue at a sensible level when surround is folded down to fewer speakers.
  'audio-normalize-downmix': 'yes',
};
