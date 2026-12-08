// Built into the gamepads plugin (windows/CMakeLists.txt), which reads game controllers through
// GameInput.dll. That DLL comes with Windows 10 and 11, but a PC without it would refuse to
// start Watcher at all if the plugin linked it the usual way. So it's loaded only when first
// used, and if it can't be, GameInputCreate answers "not here": the plugin then reads no
// controllers, and everything else works as before.
#include <windows.h>

#include <delayimp.h>

namespace {

HRESULT WINAPI NoGameInput(void** game_input) {
  if (game_input != nullptr) {
    *game_input = nullptr;
  }
  return E_NOTIMPL;
}

bool IsGameInput(const char* dll) {
  return dll != nullptr && _stricmp(dll, "GameInput.dll") == 0;
}

FARPROC WINAPI GameInputMissing(unsigned notify, PDelayLoadInfo info) {
  if (info == nullptr || !IsGameInput(info->szDll)) {
    return nullptr;
  }
  if (notify == dliFailLoadLib) {
    // Any loaded module will do: the lookup in it fails, and that comes back here.
    return reinterpret_cast<FARPROC>(GetModuleHandleW(nullptr));
  }
  if (notify == dliFailGetProc) {
    return reinterpret_cast<FARPROC>(&NoGameInput);
  }
  return nullptr;
}

}  // namespace

extern "C" const PfnDliHook __pfnDliFailureHook2 = GameInputMissing;
