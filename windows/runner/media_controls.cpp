#include "media_controls.h"

#include <flutter/standard_method_codec.h>
#include <mmdeviceapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <wrl/client.h>

#include <atomic>
#include <mutex>
#include <string>

namespace {

using winrt::Windows::Media::MediaPlaybackStatus;
using winrt::Windows::Media::MediaPlaybackType;
using winrt::Windows::Media::SystemMediaTransportControls;
using winrt::Windows::Media::SystemMediaTransportControlsButton;
using winrt::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs;
using winrt::Windows::Media::SystemMediaTransportControlsTimelineProperties;

std::wstring Wide(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                                         nullptr, 0);
  std::wstring out(size, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), out.data(), size);
  return out;
}

std::string StringArg(const flutter::EncodableMap& args, const char* name) {
  auto found = args.find(flutter::EncodableValue(name));
  if (found == args.end()) return std::string();
  if (const auto* value = std::get_if<std::string>(&found->second)) return *value;
  return std::string();
}

int64_t NumberArg(const flutter::EncodableMap& args, const char* name) {
  auto found = args.find(flutter::EncodableValue(name));
  if (found == args.end()) return 0;
  if (const auto* value = std::get_if<int32_t>(&found->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&found->second)) return *value;
  if (const auto* value = std::get_if<double>(&found->second)) return static_cast<int64_t>(*value);
  return 0;
}

// The playing speed (1 when the player didn't say), so Windows' own clock for the film keeps up
// with it between updates.
double RateArg(const flutter::EncodableMap& args) {
  auto found = args.find(flutter::EncodableValue("rate"));
  if (found == args.end()) return 1;
  if (const auto* value = std::get_if<double>(&found->second)) return *value > 0 ? *value : 1;
  if (const auto* value = std::get_if<int32_t>(&found->second)) return *value > 0 ? *value : 1;
  return 1;
}

bool BoolArg(const flutter::EncodableMap& args, const char* name) {
  auto found = args.find(flutter::EncodableValue(name));
  if (found == args.end()) return false;
  if (const auto* value = std::get_if<bool>(&found->second)) return *value;
  return false;
}

winrt::Windows::Foundation::TimeSpan Millis(int64_t ms) {
  return std::chrono::duration_cast<winrt::Windows::Foundation::TimeSpan>(
      std::chrono::milliseconds(ms));
}

// Hears Windows' speakers and headphones from its own thread, and posts to the window when the
// one Watcher was playing to goes: unplugged, switched off, a Bluetooth headset gone. Plugging
// headphones in (or a headset connecting) only moves the default to them, and isn't posted, so
// the film plays on through them.
class OutputWatch : public IMMNotificationClient {
 public:
  OutputWatch(HWND window, IMMDeviceEnumerator* devices) : window_(window) {
    Microsoft::WRL::ComPtr<IMMDevice> now;
    if (SUCCEEDED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia, &now))) {
      LPWSTR id = nullptr;
      if (SUCCEEDED(now->GetId(&id)) && id != nullptr) {
        current_ = id;
        ::CoTaskMemFree(id);
      }
    }
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override {
    const ULONG left = --refs_;
    if (left == 0) delete this;
    return left;
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
    if (id == __uuidof(IUnknown) || id == __uuidof(IMMNotificationClient)) {
      *out = static_cast<IMMNotificationClient*>(this);
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }

  // The default moving is remembered, not posted: the one before may still be there (headphones
  // plugged in beside the speakers), and its going is what counts.
  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(EDataFlow flow, ERole role,
                                                   LPCWSTR id) override {
    if (flow == eRender && role == eMultimedia) {
      std::lock_guard<std::mutex> hold(lock_);
      previous_ = current_;
      current_ = id != nullptr ? id : L"";
    }
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR) override { return S_OK; }
  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR id) override {
    Gone(id);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR id, DWORD state) override {
    if (state != DEVICE_STATE_ACTIVE) Gone(id);
    return S_OK;
  }
  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR, const PROPERTYKEY) override {
    return S_OK;
  }

 private:
  // A device that stopped: posted when it's the one playing now, or the one just before (Windows
  // may move the default first and say the old one went after).
  void Gone(LPCWSTR id) {
    if (id == nullptr) return;
    {
      std::lock_guard<std::mutex> hold(lock_);
      const std::wstring gone(id);
      if (gone.empty() || (gone != current_ && gone != previous_)) return;
      previous_.clear();
    }
    ::PostMessage(window_, MediaControls::kOutputMessage, 0, 0);
  }

  HWND window_;
  std::atomic<ULONG> refs_{1};
  std::mutex lock_;
  std::wstring current_, previous_;
};

}  // namespace

struct MediaControls::State {
  HWND window = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel;
  SystemMediaTransportControls controls{nullptr};
  winrt::event_token pressed{};
  winrt::event_token seek{};
  Microsoft::WRL::ComPtr<IMMDeviceEnumerator> devices;
  OutputWatch* output = nullptr;
  bool showing = false;

  void Send(const char* key, int64_t position = -1) {
    flutter::EncodableMap args{{flutter::EncodableValue("key"), flutter::EncodableValue(key)}};
    if (position >= 0) {
      args[flutter::EncodableValue("position")] = flutter::EncodableValue(position);
    }
    channel->InvokeMethod("command",
                          std::make_unique<flutter::EncodableValue>(std::move(args)));
  }

  void Show(const flutter::EncodableMap& args) {
    if (!controls) return;
    const bool playing = BoolArg(args, "playing");
    controls.IsEnabled(true);
    controls.IsPlayEnabled(true);
    controls.IsPauseEnabled(true);
    controls.IsStopEnabled(true);
    controls.IsFastForwardEnabled(true);
    controls.IsRewindEnabled(true);
    controls.IsNextEnabled(BoolArg(args, "hasNext"));
    controls.IsPreviousEnabled(BoolArg(args, "hasPrevious"));
    controls.PlaybackStatus(playing ? MediaPlaybackStatus::Playing : MediaPlaybackStatus::Paused);
    controls.PlaybackRate(RateArg(args));
    auto display = controls.DisplayUpdater();
    display.Type(MediaPlaybackType::Video);
    display.VideoProperties().Title(winrt::hstring(Wide(StringArg(args, "title"))));
    display.VideoProperties().Subtitle(winrt::hstring(Wide(StringArg(args, "subtitle"))));
    display.Update();
    SystemMediaTransportControlsTimelineProperties timeline;
    const int64_t duration = NumberArg(args, "duration");
    timeline.StartTime(Millis(0));
    timeline.MinSeekTime(Millis(0));
    timeline.EndTime(Millis(duration));
    timeline.MaxSeekTime(Millis(duration));
    timeline.Position(Millis(NumberArg(args, "position")));
    controls.UpdateTimelineProperties(timeline);
    showing = true;
  }

  void Clear() {
    if (!controls) return;
    controls.PlaybackStatus(MediaPlaybackStatus::Closed);
    controls.DisplayUpdater().ClearAll();
    controls.IsEnabled(false);
    showing = false;
  }
};

MediaControls::MediaControls(HWND window, flutter::BinaryMessenger* messenger)
    : state_(std::make_unique<State>()) {
  State* state = state_.get();
  state->window = window;
  state->channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "watcher/media", &flutter::StandardMethodCodec::GetInstance());
  state->channel->SetMethodCallHandler(
      [state](const flutter::MethodCall<flutter::EncodableValue>& call,
              std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        try {
          if (call.method_name() == "show") {
            if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
              state->Show(*args);
            }
            result->Success();
            return;
          }
          if (call.method_name() == "clear") {
            state->Clear();
            result->Success();
            return;
          }
        } catch (const winrt::hresult_error&) {
          // Windows without media controls (some Server editions): nothing to show them on.
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  try {
    auto interop = winrt::get_activation_factory<SystemMediaTransportControls,
                                                 ISystemMediaTransportControlsInterop>();
    SystemMediaTransportControls controls{nullptr};
    winrt::check_hresult(interop->GetForWindow(
        window, winrt::guid_of<SystemMediaTransportControls>(), winrt::put_abi(controls)));
    state->controls = controls;
    controls.IsEnabled(false);
    // Presses arrive on another thread; the window hands them to Dart on its own.
    state->pressed = controls.ButtonPressed(
        [window](const SystemMediaTransportControls&,
                 const SystemMediaTransportControlsButtonPressedEventArgs& e) {
          ::PostMessage(window, kButtonMessage, static_cast<WPARAM>(e.Button()), 0);
        });
    state->seek = controls.PlaybackPositionChangeRequested(
        [window](const SystemMediaTransportControls&,
                 const winrt::Windows::Media::PlaybackPositionChangeRequestedEventArgs& e) {
          const auto ms =
              std::chrono::duration_cast<std::chrono::milliseconds>(e.RequestedPlaybackPosition())
                  .count();
          ::PostMessage(window, kSeekMessage, 0, static_cast<LPARAM>(ms));
        });
  } catch (const winrt::hresult_error&) {
    state->controls = nullptr;
  }

  if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                 IID_PPV_ARGS(&state->devices)))) {
    state->output = new OutputWatch(window, state->devices.Get());
    if (FAILED(state->devices->RegisterEndpointNotificationCallback(state->output))) {
      state->output->Release();
      state->output = nullptr;
    }
  }
}

MediaControls::~MediaControls() {
  if (state_->controls) {
    try {
      state_->controls.ButtonPressed(state_->pressed);
      state_->controls.PlaybackPositionChangeRequested(state_->seek);
      state_->Clear();
    } catch (const winrt::hresult_error&) {
    }
  }
  if (state_->devices && state_->output) {
    state_->devices->UnregisterEndpointNotificationCallback(state_->output);
    state_->output->Release();
  }
}

bool MediaControls::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  State* state = state_.get();
  if (message == kButtonMessage) {
    switch (static_cast<SystemMediaTransportControlsButton>(wparam)) {
      case SystemMediaTransportControlsButton::Play:
        state->Send("play");
        break;
      case SystemMediaTransportControlsButton::Pause:
      case SystemMediaTransportControlsButton::Stop:
        state->Send("pause");
        break;
      case SystemMediaTransportControlsButton::Next:
        state->Send("next");
        break;
      case SystemMediaTransportControlsButton::Previous:
        state->Send("previous");
        break;
      case SystemMediaTransportControlsButton::FastForward:
        state->Send("forward");
        break;
      case SystemMediaTransportControlsButton::Rewind:
        state->Send("rewind");
        break;
      default:
        break;
    }
    return true;
  }
  if (message == kSeekMessage) {
    state->Send("seek", static_cast<int64_t>(lparam));
    return true;
  }
  if (message == kOutputMessage) {
    if (state->showing) {
      state->channel->InvokeMethod("headphonesOut", nullptr);
    }
    return true;
  }
  return false;
}
