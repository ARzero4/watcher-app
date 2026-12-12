#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wchar.h>
#include <windows.h>

#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "version.lib")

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

// Watcher's own arguments, each whole, as CommandLineToArgvW splits them. A link it was opened
// with is one argument, so a link holding "--uninstall" is never taken for the flag.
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
// needed) under HKCU\Software\Classes\watcher. The installer writes the same and takes it away
// on uninstall. A development build leaves it to the installed Watcher. Any other copy (a build
// folder's, an old portable one) takes the link only when nothing usable has it: none is
// registered, the registered copy is gone, or it's an older Watcher that isn't the installed one.
// The installed Watcher always takes it back.
#ifdef NDEBUG
constexpr bool kRegisterLinks = true;
#else
constexpr bool kRegisterLinks = false;
#endif

// Where the installer put Watcher (its uninstall entry's InstallLocation), or empty.
static std::wstring InstalledFolder() {
  const wchar_t* entry =
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"
      L"{6E0F3B4A-7C51-4E1B-9A57-2D8C4F1E9B30}_is1";
  for (HKEY root : {HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE}) {
    wchar_t folder[MAX_PATH];
    DWORD size = sizeof(folder);
    if (::RegGetValueW(root, entry, L"InstallLocation", RRF_RT_REG_SZ, nullptr, folder, &size) ==
            ERROR_SUCCESS &&
        folder[0] != 0) {
      return folder;
    }
  }
  return std::wstring();
}

static bool SameFolder(const std::wstring& exe, std::wstring folder) {
  if (folder.empty()) {
    return false;
  }
  while (!folder.empty() && (folder.back() == L'\\' || folder.back() == L'/')) {
    folder.pop_back();
  }
  const size_t slash = exe.find_last_of(L"\\/");
  return slash != std::wstring::npos && _wcsicmp(exe.substr(0, slash).c_str(), folder.c_str()) == 0;
}

// The file version of an exe as one number (major, minor, patch, build), 0 if unreadable.
static unsigned long long FileVersion(const std::wstring& exe) {
  DWORD ignored = 0;
  const DWORD size = ::GetFileVersionInfoSizeW(exe.c_str(), &ignored);
  if (size == 0) {
    return 0;
  }
  std::vector<unsigned char> info(size);
  if (!::GetFileVersionInfoW(exe.c_str(), 0, size, info.data())) {
    return 0;
  }
  VS_FIXEDFILEINFO* fixed = nullptr;
  UINT length = 0;
  if (!::VerQueryValueW(info.data(), L"\\", reinterpret_cast<void**>(&fixed), &length) ||
      fixed == nullptr) {
    return 0;
  }
  return (static_cast<unsigned long long>(fixed->dwFileVersionMS) << 32) | fixed->dwFileVersionLS;
}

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
      ERROR_SUCCESS) {
    if (_wcsicmp(now, command.c_str()) == 0) {
      return;
    }
    // The copy registered now: "<exe>" "%1".
    std::wstring registered(now);
    if (!registered.empty() && registered[0] == L'"') {
      const size_t end = registered.find(L'"', 1);
      registered = end == std::wstring::npos ? std::wstring() : registered.substr(1, end - 1);
    }
    const std::wstring installed = InstalledFolder();
    const bool gone =
        registered.empty() || ::GetFileAttributesW(registered.c_str()) == INVALID_FILE_ATTRIBUTES;
    if (!gone && !SameFolder(exe, installed)) {
      if (SameFolder(registered, installed) || FileVersion(exe) <= FileVersion(registered)) {
        return;
      }
    }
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

// Every Watcher that runs on this PC keeps its data in the same support folder, under
// %APPDATA%: the installed one, a portable one, a development build. Each notes its path under
// this key as it starts, so uninstalling one leaves the data, and the films, while another still
// uses them (installer\watcher.iss looks too). Copies deleted since are dropped from the list.
constexpr wchar_t kCopies[] = L"Software\\dev.abhiman\\watcher\\Copies";

static std::wstring OwnPath() {
  wchar_t exe[MAX_PATH];
  const DWORD length = ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  return length == 0 || length >= MAX_PATH ? std::wstring() : std::wstring(exe);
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
  for (DWORD i = 0;; i++) {
    wchar_t name[MAX_PATH + 1];
    DWORD size = MAX_PATH + 1;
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
// Opening it again brings the open one forward instead, handing it a room's link it was opened
// with. The uninstaller's cleanup run and the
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
    if constexpr (kRegisterLinks) {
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
