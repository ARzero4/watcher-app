#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shlobj.h>
#include <wchar.h>
#include <windows.h>

#include <string>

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

// One Watcher at a time: two would write the same lists and downloads over each other.
// Opening it again brings the open one forward instead. The uninstaller's cleanup run and the
// self-picturing development runs (WATCHER_TOUR) don't count.
static bool AlreadyOpen(const wchar_t *command_line) {
  if (wcsstr(command_line, L"--uninstall") != nullptr ||
      ::GetEnvironmentVariableW(L"WATCHER_TOUR", nullptr, 0) > 0) {
    return false;
  }
  // Kept for the life of this process; Windows releases it when Watcher exits.
  ::CreateMutexW(nullptr, TRUE, L"Local\\dev.abhiman.watcher");
  if (::GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;
  }
  HWND open = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Watcher");
  if (open != nullptr) {
    if (::IsIconic(open)) {
      ::ShowWindow(open, SW_RESTORE);
    }
    ::SetForegroundWindow(open);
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

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
