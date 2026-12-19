#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wchar.h>
#include <windows.h>

#include <string>
#include <thread>
#include <vector>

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

// Watcher's own arguments, each whole, as CommandLineToArgvW splits them.
static std::vector<std::wstring> Args() {
  std::vector<std::wstring> all;
  int count = 0;
  LPWSTR* args = ::CommandLineToArgvW(::GetCommandLineW(), &count);
  if (args == nullptr) {
    return all;
  }
  for (int i = 1; i < count; i++) {
    all.emplace_back(args[i]);
  }
  ::LocalFree(args);
  return all;
}

static bool HasArg(const std::vector<std::wstring>& args, const wchar_t* flag) {
  for (const auto& arg : args) {
    if (arg == flag) {
      return true;
    }
  }
  return false;
}

// Watcher used to register watcher:// for rooms' and invites' links under
// HKCU\Software\Classes\watcher. Those links are gone: the key, which only Watcher ever wrote,
// is taken away if it's still there.
static void ForgetLinks() {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Classes\\watcher", 0, KEY_READ, &key) !=
      ERROR_SUCCESS) {
    return;
  }
  ::RegCloseKey(key);
  ::RegDeleteTreeW(HKEY_CURRENT_USER, L"Software\\Classes\\watcher");
}

// Every Watcher that runs on this PC keeps its data in the same support folder, under
// %APPDATA%: the installed one, a portable one, a development build. Each notes its path under
// this key as it starts, so uninstalling one leaves the data, and the films, while another still
// uses them (installer\watcher.iss looks too). Copies deleted since are dropped from the list.
constexpr wchar_t kCopies[] = L"Software\\dev.abhiman\\watcher\\Copies";

// Watcher's own path, however long (installed under a long path, \\?\ prefixed): the buffer
// grows until the whole path fits, up to Windows' own limit.
static std::wstring OwnPath() {
  std::vector<wchar_t> exe(MAX_PATH);
  while (exe.size() <= 32768) {
    const DWORD size = static_cast<DWORD>(exe.size());
    const DWORD length = ::GetModuleFileNameW(nullptr, exe.data(), size);
    if (length == 0) {
      return std::wstring();
    }
    if (length < size) {
      return std::wstring(exe.data(), length);
    }
    exe.resize(exe.size() * 2);
  }
  return std::wstring();
}

// The copies noted other than [own] that are still there; with [tidy], the rest are forgotten.
static std::vector<std::wstring> OtherCopies(const std::wstring& own, bool tidy) {
  std::vector<std::wstring> found;
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kCopies, 0, KEY_READ | (tidy ? KEY_SET_VALUE : 0),
                      &key) != ERROR_SUCCESS) {
    return found;
  }
  std::vector<std::wstring> gone;
  // A value's name (a copy's path) can be as long as the registry allows, 16,383 characters.
  std::vector<wchar_t> buffer(16384);
  for (DWORD i = 0;; i++) {
    wchar_t* name = buffer.data();
    DWORD size = static_cast<DWORD>(buffer.size());
    const LSTATUS status =
        ::RegEnumValueW(key, i, name, &size, nullptr, nullptr, nullptr, nullptr);
    if (status == ERROR_NO_MORE_ITEMS) {
      break;
    }
    if (status != ERROR_SUCCESS || _wcsicmp(name, own.c_str()) == 0) {
      continue;
    }
    if (::GetFileAttributesW(name) == INVALID_FILE_ATTRIBUTES) {
      gone.emplace_back(name);
    } else {
      found.emplace_back(name);
    }
  }
  if (tidy) {
    for (const auto& name : gone) {
      ::RegDeleteValueW(key, name.c_str());
    }
  }
  ::RegCloseKey(key);
  return found;
}

static void NoteCopy() {
  const std::wstring own = OwnPath();
  if (own.empty()) {
    return;
  }
  OtherCopies(own, true);
  ::RegSetKeyValueW(HKEY_CURRENT_USER, kCopies, own.c_str(), REG_SZ, L"", sizeof(wchar_t));
}

// One Watcher at a time: two would write the same lists and downloads over each other.
// Opening it again brings the open one forward instead. The uninstaller's cleanup run and the
// self-picturing development runs (WATCHER_TOUR) don't count. A Watcher run as administrator
// holds a mutex this one may not open (access denied): that's open too.
static bool AlreadyOpen(const std::vector<std::wstring>& args) {
  if (HasArg(args, L"--uninstall") || ::GetEnvironmentVariableW(L"WATCHER_TOUR", nullptr, 0) > 0) {
    return false;
  }
  // Kept for the life of this process; Windows releases it when Watcher exits.
  HANDLE one = ::CreateMutexW(nullptr, TRUE, L"Local\\dev.abhiman.watcher");
  const DWORD made = ::GetLastError();
  if (made != ERROR_ALREADY_EXISTS && !(one == nullptr && made == ERROR_ACCESS_DENIED)) {
    return false;
  }
  // The open one is brought forward. If its window is out of sight, it's closing (saving what
  // the account hasn't got, then letting go of the player and the torrent helper, which can take
  // several seconds) or still starting: this one waits, and opens in its place once the other
  // has gone, or brings it forward once its window shows. Twenty seconds at most, so reopening
  // Watcher just after closing it always opens it.
  const auto forward = []() {
    HWND open = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Watcher");
    if (open == nullptr || !::IsWindowVisible(open)) {
      return false;
    }
    if (::IsIconic(open)) {
      ::ShowWindow(open, SW_RESTORE);
    }
    ::SetForegroundWindow(open);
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
static void WaitForUpdater(const std::vector<std::wstring>& args) {
  DWORD id = 0;
  for (size_t i = 0; i + 1 < args.size(); i++) {
    if (args[i] == L"--after-update") {
      id = static_cast<DWORD>(wcstoul(args[i + 1].c_str(), nullptr, 10));
      break;
    }
  }
  if (id == 0) {
    return;
  }
  HANDLE old = ::OpenProcess(SYNCHRONIZE, FALSE, id);
  if (old != nullptr) {
    ::WaitForSingleObject(old, 30000);
    ::CloseHandle(old);
  }
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const std::vector<std::wstring> args = Args();
  const bool uninstalling = HasArg(args, L"--uninstall");
  // The uninstaller's own run says --remove-data (installer\watcher.iss). An uninstall log from
  // an older Watcher also runs a plain --uninstall, which removed the films unasked: that does
  // nothing now. Nor does anything go while another copy of Watcher uses the same data.
  if (uninstalling &&
      (!HasArg(args, L"--remove-data") || !OtherCopies(OwnPath(), false).empty())) {
    return EXIT_SUCCESS;
  }
  WaitForUpdater(args);
  if (AlreadyOpen(args)) {
    return EXIT_SUCCESS;
  }
  if (!uninstalling && ::GetEnvironmentVariableW(L"WATCHER_TOUR", nullptr, 0) == 0) {
    NoteCopy();
    ForgetLinks();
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
