// Windows' own ID for this PC (HKLM\SOFTWARE\Microsoft\Cryptography, MachineGuid), read from the
// registry directly rather than by starting reg.exe, which took a noticeable part of the start.
import 'dart:ffi';

import 'package:ffi/ffi.dart';

typedef _GetValueC = Int32 Function(
  IntPtr key,
  Pointer<Utf16> subKey,
  Pointer<Utf16> value,
  Uint32 flags,
  Pointer<Uint32> type,
  Pointer<Void> data,
  Pointer<Uint32> size,
);
typedef _GetValueDart = int Function(
  int key,
  Pointer<Utf16> subKey,
  Pointer<Utf16> value,
  int flags,
  Pointer<Uint32> type,
  Pointer<Void> data,
  Pointer<Uint32> size,
);

// HKEY_LOCAL_MACHINE, as the 32-bit value Windows sign-extends into a handle.
const _localMachine = -0x7FFFFFFE;
// Text values only (RRF_RT_REG_SZ), always from the 64-bit registry (RRF_SUBKEY_WOW6464KEY), as
// reg.exe read it.
const _flags = 0x00000002 | 0x00010000;

// The ID as reg.exe printed it, or null when it can't be read this way (then reg.exe is asked).
String? windowsMachineGuid() {
  try {
    final getValue = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<_GetValueC, _GetValueDart>('RegGetValueW');
    return using((arena) {
      const room = 512;
      final data = arena<Uint8>(room);
      final size = arena<Uint32>()..value = room;
      final status = getValue(
        _localMachine,
        r'SOFTWARE\Microsoft\Cryptography'.toNativeUtf16(allocator: arena),
        'MachineGuid'.toNativeUtf16(allocator: arena),
        _flags,
        nullptr,
        data.cast(),
        size,
      );
      if (status != 0) return null;
      final text = data.cast<Utf16>().toDartString(length: size.value ~/ 2);
      // reg.exe's value, as its output was read: the first word, without the closing null.
      return RegExp(r'[^\s\x00]+').firstMatch(text)?[0];
    });
  } on Object {
    return null;
  }
}
