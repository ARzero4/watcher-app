#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wchar.h>
#include <windows.h>

#include <string>
#include <thread>

#include "flutter_window.h"
#include "utils.h"

// Flutter draws with Impeller by default, and media_kit's video textures still have open
// issues with it. WATCHER_RENDERER=skia, or an empty file named renderer-skia in Watcher's
// support folder (%APPDATA%\dev.abhiman\watcher), starts with Skia instead: the fallback for
// black video or crashes while playing.
static bool UseSkia() {
  wchar_t value[16];
  DWORD length = ::GetEnvironmentVariableW(L"WATCHER_RENDERER", value, 16);
  if (length > 0 && length < 16 && _wcsicmp(value, L"skia") == 0) {
    return true;
  }
  PWSTR roaming = nullptr;
  if (FAILED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                    &roaming))) {
    return false;
  }
  std::wstring flag(roaming);
  ::CoTaskMemFree(roaming);
  flag += L"\\dev.abhiman\\watcher\\renderer-skia";
  return ::GetFileAttributesW(flag.c_str()) != INVALID_FILE_ATTRIBUTES;
}

// A room's link Watcher was opened with (watcher://join/<CODE>, from the website's join page,
// as the registration below starts it), or empty. Only its shape is looked at here; Dart checks
// the code (room_link.dart).
static std::wstring LinkIn() {
  int count = 0;
  LPWSTR* args = ::CommandLineToArgvW(::GetCommandLineW(), &count);
  if (args == nullptr) {
    return std::wstring();
  }
  std::wstring link;
  for (int i = 1; i < count; i++) {
    if (_wcsnicmp(args[i], L"watcher:", 8) == 0 && wcslen(args[i]) <= 200) {
      link = args[i];
      break;
    }
  }
  ::LocalFree(args);
  return link;
}

// Rooms' links open this Watcher: watcher:// is registered for this user (no admin rights
// needed) under HKCU\Software\Classes\watcher, when it's missing or starts another copy of
// Watcher. The installer writes the same and takes it away on uninstall. A development build
// leaves it to the installed Watcher.
#ifdef NDEBUG
constexpr bool kRegisterLinks = true;
#else
constexpr bool kRegisterLinks = false;
#endif

static void RegisterLinks() {
  wchar_t exe[MAX_PATH];
  const DWORD length = ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return;
  }
  const std::wstring quoted = L"\"" + std::wstring(exe) + L"\"";
  const std::wstring command = quoted + L" \"%1\"";
  const wchar_t* key = L"Software\\Classes\\watcher";
  const wchar_t* open = L"Software\\Classes\\watcher\\shell\\open\\command";
  wchar_t now[MAX_PATH + 16];
  DWORD size = sizeof(now);
  if (::RegGetValueW(HKEY_CURRENT_USER, open, nullptr, RRF_RT_REG_SZ, nullptr, now, &size) ==
          ERROR_SUCCESS &&
      _wcsicmp(now, command.c_str()) == 0) {
    return;
  }
  const auto set = [](const wchar_t* at, const wchar_t* name, const std::wstring& value) {
    ::RegSetKeyValueW(HKEY_CURRENT_USER, at, name, REG_SZ, value.c_str(),
                      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  };
  set(key, nullptr, L"URL:Watcher room link");
  set(key, L"URL Protocol", L"");
  set(L"Software\\Classes\\watcher\\DefaultIcon", nullptr, quoted + L",0");
  set(open, nullptr, command);
}

// One Watcher at a time: two would write the same lists and downloads over each other.
// Opening it again brings the open one forward instead, handing it a room's link it was opened
// with. The uninstaller's cleanup run and the
// self-picturing development runs (WATCHER_TOUR) don't count.
static bool AlreadyOpen(const wchar_t *command_line) {
  if (wcsstr(command_line, L"--uninstall") != nullptr ||
      ::GetEnvironmentVariableW(L"WATCHER_TOUR", nullptr, 0) > 0) {
    return false;
  }
  // Kept for the life of this process; Windows releases it when Watcher exits.
  HANDLE one = ::CreateMutexW(nullptr, TRUE, L"Local\\dev.abhiman.watcher");
  if (::GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;
  }
  // The open one is brought forward. If its window is out of sight, it's closing (saving what
  // the account hasn't got, then letting go of the player and the torrent helper, which can take
  // several seconds) or still starting: this one waits, and opens in its place once the other
  // has gone, or brings it forward once its window shows. Twenty seconds at most, so reopening
  // Watcher just after closing it always opens it.
  const std::wstring link = LinkIn();
  const auto forward = [&link]() {
    HWND open = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Watcher");
    if (open == nullptr || !::IsWindowVisible(open)) {
      return false;
    }
    if (::IsIconic(open)) {
      ::ShowWindow(open, SW_RESTORE);
    }
    ::SetForegroundWindow(open);
    if (!link.empty()) {
      COPYDATASTRUCT data{kOpenLink, static_cast<DWORD>(link.size() * sizeof(wchar_t)),
                          const_cast<wchar_t*>(link.c_str())};
      ::SendMessageTimeoutW(open, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                            SMTO_ABORTIFHUNG, 5000, nullptr);
    }
    return true;
  };
  for (int i = 0; i < 80; i++) {
    if (forward()) {
      return true;
    }
    if (one == nullptr) {
      return true;
    }
    const DWORD waited = ::WaitForSingleObject(one, 250);
    if (waited == WAIT_OBJECT_0 || waited == WAIT_ABANDONED) {
      return false;
    }
  }
  return true;
}

// After Watcher updated its own files, the new copy is started by the old one with
// "--after-update <pid>": it waits for that one to close first, or it would find it still open
// and step aside for it.
static void WaitForUpdater(const wchar_t *command_line) {
  const wchar_t *flag = wcsstr(command_line, L"--after-update ");
  if (flag == nullptr) {
    return;
  }
  const DWORD id = static_cast<DWORD>(wcstoul(flag + wcslen(L"--after-update "), nullptr, 10));
  HANDLE old = ::OpenProcess(SYNCHRONIZE, FALSE, id);
  if (old != nullptr) {
    ::WaitForSingleObject(old, 30000);
    ::CloseHandle(old);
  }
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  WaitForUpdater(command_line);
  if (AlreadyOpen(command_line)) {
    return EXIT_SUCCESS;
  }
  if constexpr (kRegisterLinks) {
    if (wcsstr(command_line, L"--uninstall") == nullptr &&
        ::GetEnvironmentVariableW(L"WATCHER_TOUR", nullptr, 0) == 0) {
      RegisterLinks();
    }
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  if (UseSkia()) {
    project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Watcher", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  // Watcher keeps what it needs before it asks to quit (window_bar.dart). Shutting the players
  // and the engine down after that can take seconds: the window goes now, and past 3 s the rest
  // is cut short, so opening Watcher again isn't held up by one still closing.
  if (HWND shown = window.GetHandle()) {
    ::ShowWindow(shown, SW_HIDE);
  }
  std::thread([] {
    ::Sleep(3000);
    ::TerminateProcess(::GetCurrentProcess(), 0);
  }).detach();

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
