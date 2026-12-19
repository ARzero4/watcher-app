#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "media_controls.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "watcher/volume": the PC's speaker volume, which the player's volume is.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> volume_channel_;

  // "watcher/screen": the monitor the window is on and the window's own place, in pixels, for
  // fullscreen, picture in picture and remembering the window.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> screen_channel_;

  // "watcher/media": Windows' media keys and controls for the film playing.
  std::unique_ptr<MediaControls> media_;

  // Fullscreen and the small picture-in-picture window, set in the screen's own pixels: which
  // one the window is in, and how it was before either, which kNormal puts back.
  enum class Mode { kNormal, kFullscreen, kPip };
  void SetMode(Mode mode, int pip_width, int pip_height);
  Mode mode_ = Mode::kNormal;
  WINDOWPLACEMENT before_{};

  // Windows signing out, shutting down or restarting (or an installer closing Watcher): the
  // window is closed as its close button would, so what the account hasn't got is saved, and
  // this waits for that a few seconds at most, as Windows ends the process once it returns.
  void SaveBeforeSessionEnds(HWND window);
  bool session_ending_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
