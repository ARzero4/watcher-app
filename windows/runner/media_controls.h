#ifndef RUNNER_MEDIA_CONTROLS_H_
#define RUNNER_MEDIA_CONTROLS_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// Windows' own media controls for the film playing, over "watcher/media": the keyboard's and a
// headset's media keys, and the controls in the volume overlay, also when Watcher isn't in
// front. The player says what's playing ("show") and when it stops ("clear"); presses come back
// to Dart as "command". The speakers or headphones Windows plays to going (headphones
// unplugged, a Bluetooth headset gone) comes back as "headphonesOut", for the player to pause;
// headphones plugged in don't pause it.
class MediaControls {
 public:
  // Messages posted to the window from Windows' own threads, handled on the window's.
  static constexpr UINT kButtonMessage = WM_APP + 41;
  static constexpr UINT kSeekMessage = WM_APP + 42;
  static constexpr UINT kOutputMessage = WM_APP + 43;

  MediaControls(HWND window, flutter::BinaryMessenger* messenger);
  ~MediaControls();

  // Handles the messages above; false for any other.
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  struct State;
  std::unique_ptr<State> state_;
};

#endif  // RUNNER_MEDIA_CONTROLS_H_
