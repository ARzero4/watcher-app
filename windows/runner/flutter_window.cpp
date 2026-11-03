#include "flutter_window.h"

#include <endpointvolume.h>
#include <flutter/standard_method_codec.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

using Microsoft::WRL::ComPtr;

// The volume control of the speakers Windows plays to, or null when there are none.
ComPtr<IAudioEndpointVolume> SpeakerVolume() {
  ComPtr<IMMDeviceEnumerator> devices;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&devices)))) {
    return nullptr;
  }
  ComPtr<IMMDevice> speakers;
  if (FAILED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia, &speakers))) {
    return nullptr;
  }
  ComPtr<IAudioEndpointVolume> volume;
  if (FAILED(speakers->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                                reinterpret_cast<void**>(volume.GetAddressOf())))) {
    return nullptr;
  }
  return volume;
}

// "get" answers {level: 0 to 1, muted}; "set" takes either or both. With no speakers, "get"
// answers nothing and the player keeps its own volume.
void HandleVolume(const flutter::MethodCall<flutter::EncodableValue>& call,
                  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  ComPtr<IAudioEndpointVolume> volume = SpeakerVolume();
  if (!volume) {
    result->Success();
    return;
  }
  if (call.method_name() == "get") {
    float level = 0;
    BOOL muted = FALSE;
    volume->GetMasterVolumeLevelScalar(&level);
    volume->GetMute(&muted);
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("level"), flutter::EncodableValue(static_cast<double>(level))},
        {flutter::EncodableValue("muted"), flutter::EncodableValue(muted == TRUE)},
    }));
    return;
  }
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
  if (call.method_name() == "set" && args) {
    auto level = args->find(flutter::EncodableValue("level"));
    if (level != args->end()) {
      if (const auto* value = std::get_if<double>(&level->second)) {
        float scalar = static_cast<float>(*value < 0 ? 0 : (*value > 1 ? 1 : *value));
        volume->SetMasterVolumeLevelScalar(scalar, nullptr);
      }
    }
    auto muted = args->find(flutter::EncodableValue("muted"));
    if (muted != args->end()) {
      if (const auto* value = std::get_if<bool>(&muted->second)) {
        volume->SetMute(*value ? TRUE : FALSE, nullptr);
      }
    }
    result->Success();
    return;
  }
  result->NotImplemented();
}

flutter::EncodableValue Edges(const RECT& r, UINT dpi) {
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("left"), flutter::EncodableValue(static_cast<int>(r.left))},
      {flutter::EncodableValue("top"), flutter::EncodableValue(static_cast<int>(r.top))},
      {flutter::EncodableValue("right"), flutter::EncodableValue(static_cast<int>(r.right))},
      {flutter::EncodableValue("bottom"), flutter::EncodableValue(static_cast<int>(r.bottom))},
      {flutter::EncodableValue("dpi"), flutter::EncodableValue(static_cast<int>(dpi))},
  });
}

int IntArgument(const flutter::EncodableMap& args, const char* name) {
  auto found = args.find(flutter::EncodableValue(name));
  if (found == args.end()) {
    return 0;
  }
  if (const auto* value = std::get_if<int32_t>(&found->second)) {
    return *value;
  }
  if (const auto* value = std::get_if<int64_t>(&found->second)) {
    return static_cast<int>(*value);
  }
  return 0;
}

// Puts the window at |wanted|, in the screen's own pixels, as "frame" gave it. A place that's no
// longer on any monitor (one unplugged since), or whose top edge can't be reached to move it,
// goes to the middle of the main monitor instead; either way it's no bigger than the monitor.
void Place(HWND window, RECT wanted) {
  HMONITOR monitor = ::MonitorFromRect(&wanted, MONITOR_DEFAULTTONULL);
  const bool known = monitor != nullptr;
  if (!known) {
    const POINT origin{0, 0};
    monitor = ::MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
  }
  MONITORINFO info{sizeof(MONITORINFO)};
  if (!::GetMonitorInfo(monitor, &info)) {
    return;
  }
  const RECT& work = info.rcWork;
  const LONG width = (std::min)(wanted.right - wanted.left, work.right - work.left);
  const LONG height = (std::min)(wanted.bottom - wanted.top, work.bottom - work.top);
  LONG left = wanted.left, top = wanted.top;
  const bool reachable = top >= work.top - 8 && top <= work.bottom - 48 &&
                         left + width >= work.left + 120 && left <= work.right - 120;
  if (!known || !reachable) {
    left = work.left + (work.right - work.left - width) / 2;
    top = work.top + (work.bottom - work.top - height) / 2;
  }
  // Twice: arriving on a monitor with other scaling makes Windows rescale the window to suit
  // (WM_DPICHANGED), and the second puts back the exact size.
  const UINT flags = SWP_NOZORDER | SWP_NOACTIVATE;
  ::SetWindowPos(window, nullptr, left, top, width, height, flags);
  ::SetWindowPos(window, nullptr, left, top, width, height, flags);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  volume_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "watcher/volume",
      &flutter::StandardMethodCodec::GetInstance());
  volume_channel_->SetMethodCallHandler(HandleVolume);
  // "monitor" answers the edges of the monitor the window is on, in pixels, taskbar and all,
  // with its DPI; fullscreen covers exactly that, whatever the screen's size, scaling or place.
  // "frame" answers the window's own edges in the same pixels, and "place" puts it back there,
  // so a window remembered on a monitor with other scaling comes back where and as big as it was.
  screen_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "watcher/screen",
      &flutter::StandardMethodCodec::GetInstance());
  screen_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const UINT dpi = ::GetDpiForWindow(GetHandle());
        if (call.method_name() == "monitor") {
          HMONITOR monitor = ::MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTONEAREST);
          MONITORINFO info{sizeof(MONITORINFO)};
          if (!::GetMonitorInfo(monitor, &info)) {
            result->Success();
            return;
          }
          result->Success(Edges(info.rcMonitor, dpi));
          return;
        }
        if (call.method_name() == "frame") {
          RECT frame;
          if (!::GetWindowRect(GetHandle(), &frame)) {
            result->Success();
            return;
          }
          result->Success(Edges(frame, dpi));
          return;
        }
        const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
        if (call.method_name() == "place" && args) {
          RECT wanted{IntArgument(*args, "left"), IntArgument(*args, "top"),
                      IntArgument(*args, "right"), IntArgument(*args, "bottom")};
          if (wanted.right - wanted.left > 0 && wanted.bottom - wanted.top > 0) {
            Place(GetHandle(), wanted);
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  volume_channel_ = nullptr;
  screen_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
