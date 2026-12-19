#include "flutter_window.h"

#include <dwmapi.h>
#include <dxgi1_6.h>
#include <endpointvolume.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <mmdeviceapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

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

// Whether Windows shows HDR on the monitor |window| is on now ("Use HDR" on in its display
// settings): that monitor's output is then in the colour space HDR uses, BT.2020 with the PQ
// curve. Each graphics adapter's outputs are looked through for the one showing that monitor.
// Asked as each film starts, so a window moved to another monitor is asked about that one.
bool HdrOn(HWND window) {
  HMONITOR monitor = ::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  ComPtr<IDXGIFactory1> factory;
  if (FAILED(::CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) {
    return false;
  }
  ComPtr<IDXGIAdapter1> adapter;
  for (UINT a = 0; factory->EnumAdapters1(a, &adapter) != DXGI_ERROR_NOT_FOUND; a++) {
    ComPtr<IDXGIOutput> output;
    for (UINT o = 0; adapter->EnumOutputs(o, &output) != DXGI_ERROR_NOT_FOUND; o++) {
      DXGI_OUTPUT_DESC desc;
      if (FAILED(output->GetDesc(&desc)) || desc.Monitor != monitor) {
        continue;
      }
      // Windows 10 1703 and later; before that, no HDR.
      ComPtr<IDXGIOutput6> six;
      DXGI_OUTPUT_DESC1 colour;
      if (FAILED(output.As(&six)) || FAILED(six->GetDesc1(&colour))) {
        return false;
      }
      return colour.ColorSpace == DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020;
    }
  }
  return false;
}

// Windows animates a window from one size to another. Leaving maximized and then filling the
// screen would animate twice, so these changes are made with the animation off.
class NoAnimation {
 public:
  explicit NoAnimation(HWND window) : window_(window) { Set(TRUE); }
  ~NoAnimation() { Set(FALSE); }
  NoAnimation(const NoAnimation&) = delete;
  NoAnimation& operator=(const NoAnimation&) = delete;

 private:
  void Set(BOOL off) {
    ::DwmSetWindowAttribute(window_, DWMWA_TRANSITIONS_FORCEDISABLED, &off, sizeof(off));
  }
  HWND window_;
};

// A window with no title bar keeps 8 pixels of its resize border inside its own edges on the
// left, right and bottom, and the window library adds one more at the top whenever it doesn't
// recognise Windows 11 (which it often doesn't); the picture doesn't reach into any of them.
constexpr LONG kBorder = 8;
constexpr LONG kTopBorder = 1;

// Sent to Dart a moment after the window last moved or changed size.
constexpr UINT_PTR kChangedTimer = 0x5741;

// Tells the taskbar the window is fullscreen (or no longer is), so it goes behind the window
// whenever the window is in front: after the Start menu or another app brought it up, it goes
// again once the film is back in front, rather than staying over the picture.
void MarkFullscreen(HWND window, bool fullscreen) {
  Microsoft::WRL::ComPtr<ITaskbarList2> taskbar;
  if (FAILED(::CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&taskbar))) ||
      FAILED(taskbar->HrInit())) {
    return;
  }
  taskbar->MarkFullscreenWindow(window, fullscreen ? TRUE : FALSE);
}

}  // namespace

void FlutterWindow::SetMode(Mode mode, int pip_width, int pip_height) {
  HWND window = GetHandle();
  NoAnimation still(window);
  MarkFullscreen(window, mode == Mode::kFullscreen);
  if (mode == Mode::kNormal) {
    if (mode_ == Mode::kNormal) {
      return;
    }
    mode_ = Mode::kNormal;
    // Back as it was, maximized or not. Windows moves a place that's on no monitor any more
    // (one unplugged since) onto one that is. Twice, as in Place: arriving on a monitor with
    // other scaling rescales the window first.
    ::SetWindowPlacement(window, &before_);
    ::SetWindowPlacement(window, &before_);
    return;
  }
  // The monitor the window is on now, before it leaves maximized, which can take it elsewhere.
  HMONITOR monitor = ::MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
  MONITORINFO info{sizeof(MONITORINFO)};
  if (!::GetMonitorInfo(monitor, &info)) {
    return;
  }
  if (mode_ == Mode::kNormal) {
    before_ = WINDOWPLACEMENT{sizeof(WINDOWPLACEMENT)};
    if (!::GetWindowPlacement(window, &before_)) {
      return;
    }
    before_.flags = 0;
    before_.showCmd = ::IsZoomed(window) ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
  }
  mode_ = mode;
  if (::IsZoomed(window) || ::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  }
  RECT to;
  if (mode == Mode::kFullscreen) {
    // Past the hidden border, so the picture covers the monitor exactly at any scaling.
    const RECT& m = info.rcMonitor;
    to = {m.left - kBorder, m.top - kTopBorder, m.right + kBorder, m.bottom + kBorder};
  } else {
    // The film's own size at this monitor's scaling, in the corner above the taskbar.
    const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
    const LONG width = static_cast<LONG>(pip_width * scale);
    const LONG height = static_cast<LONG>(pip_height * scale);
    const LONG gap = static_cast<LONG>(16 * scale);
    const RECT& work = info.rcWork;
    const LONG right = work.right - gap, bottom = work.bottom - gap;
    to = {right - width - kBorder, bottom - height - kTopBorder, right + kBorder,
          bottom + kBorder};
  }
  const UINT flags = SWP_NOZORDER | SWP_NOACTIVATE;
  for (int i = 0; i < 2; i++) {
    ::SetWindowPos(window, nullptr, to.left, to.top, to.right - to.left, to.bottom - to.top,
                   flags);
  }
}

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
  media_ = std::make_unique<MediaControls>(GetHandle(),
                                           flutter_controller_->engine()->messenger());
  // "frame" answers the window's edges in pixels, with its DPI, and "place" puts it back there,
  // so a window remembered on a monitor with other scaling comes back where and as big as it was.
  // "mode" takes the window to fullscreen or the small picture-in-picture window and back
  // (SetMode). "hdr" answers whether the monitor the window is on shows HDR now (HdrOn). The
  // runner tells Dart "changed" when the window has moved.
  screen_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "watcher/screen",
      &flutter::StandardMethodCodec::GetInstance());
  screen_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        const UINT dpi = ::GetDpiForWindow(GetHandle());
        if (call.method_name() == "hdr") {
          result->Success(flutter::EncodableValue(HdrOn(GetHandle())));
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
        if (call.method_name() == "mode" && args) {
          auto found = args->find(flutter::EncodableValue("mode"));
          const auto* name = found == args->end() ? nullptr
                                                  : std::get_if<std::string>(&found->second);
          if (name == nullptr) {
            result->Success();
            return;
          }
          const Mode mode = *name == "fullscreen" ? Mode::kFullscreen
                            : *name == "pip"      ? Mode::kPip
                                                  : Mode::kNormal;
          SetMode(mode, IntArgument(*args, "width"), IntArgument(*args, "height"));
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
  media_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

// The close button's own path (window_bar.dart's _SaveOnClose, through window_manager): a
// WM_CLOSE, then messages are handled here, Dart's included, until Dart has saved and asked to
// quit, the window has gone, or 4.5 s have passed (Windows offers to end an app that holds up
// the end of the session for 5). A quit asked for meanwhile is passed on to the main loop.
void FlutterWindow::SaveBeforeSessionEnds(HWND window) {
  // Told first, so the close skips the question about stopping downloads (nobody is there to
  // answer it) and goes straight to saving.
  if (screen_channel_) {
    screen_channel_->InvokeMethod("sessionEnding", nullptr);
  }
  if (!::PostMessageW(window, WM_CLOSE, 0, 0)) {
    return;
  }
  const ULONGLONG until = ::GetTickCount64() + 4500;
  for (;;) {
    const ULONGLONG now = ::GetTickCount64();
    if (now >= until) {
      return;
    }
    const DWORD waited = ::MsgWaitForMultipleObjectsEx(
        0, nullptr, static_cast<DWORD>(until - now), QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    if (waited == WAIT_TIMEOUT || waited == WAIT_FAILED) {
      return;
    }
    ::MSG msg;
    while (::PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) {
      if (msg.message == WM_QUIT) {
        ::PostQuitMessage(static_cast<int>(msg.wParam));
        return;
      }
      ::TranslateMessage(&msg);
      ::DispatchMessageW(&msg);
    }
    if (!::IsWindow(window)) {
      return;
    }
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (media_ && media_->HandleMessage(message, wparam, lparam)) {
    return 0;
  }
  if (message == WM_ENDSESSION && wparam == TRUE && !session_ending_) {
    session_ending_ = true;
    SaveBeforeSessionEnds(hwnd);
    return 0;
  }
  // Every move and change of size, a snap with Win and an arrow included, reaches Dart once the
  // window has been still a moment, to be remembered. Not fullscreen or the small window.
  if (message == WM_WINDOWPOSCHANGED && screen_channel_ && mode_ == Mode::kNormal) {
    const auto* pos = reinterpret_cast<const WINDOWPOS*>(lparam);
    if ((pos->flags & SWP_NOMOVE) == 0 || (pos->flags & SWP_NOSIZE) == 0) {
      ::SetTimer(hwnd, kChangedTimer, 300, nullptr);
    }
  } else if (message == WM_TIMER && wparam == kChangedTimer) {
    ::KillTimer(hwnd, kChangedTimer);
    if (screen_channel_) {
      screen_channel_->InvokeMethod("changed", nullptr);
    }
    return 0;
  }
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
