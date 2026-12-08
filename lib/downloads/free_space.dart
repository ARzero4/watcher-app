// The room left on the drive a download is saved to, so one that can't fit isn't started: Android
// says through MainActivity (StatFs), Windows through its own call, Linux and macOS through df.
// Null when it can't be told, and then the download starts as before.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

Future<int?> freeSpace(String folder) async {
  try {
    if (Platform.isAndroid) {
      return await const MethodChannel('watcher/android')
          .invokeMethod<int>('freeSpace', {'path': folder});
    }
    if (Platform.isWindows) return _windows(folder);
    final said = await Process.run('df', ['-Pk', folder]);
    if (said.exitCode != 0) return null;
    final last = (said.stdout as String).trim().split('\n').last.trim().split(RegExp(r'\s+'));
    // Filesystem, 1024-blocks, Used, Available, ...
    final kb = last.length > 3 ? int.tryParse(last[3]) : null;
    return kb == null ? null : kb * 1024;
  } on Object {
    return null;
  }
}

typedef _FreeC = Int32 Function(
  Pointer<Utf16> path,
  Pointer<Uint64> free,
  Pointer<Uint64> total,
  Pointer<Uint64> all,
);
typedef _FreeDart = int Function(
  Pointer<Utf16> path,
  Pointer<Uint64> free,
  Pointer<Uint64> total,
  Pointer<Uint64> all,
);

int? _windows(String folder) {
  final call = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<_FreeC, _FreeDart>('GetDiskFreeSpaceExW');
  final path = folder.toNativeUtf16();
  final free = calloc<Uint64>();
  try {
    return call(path, free, nullptr, nullptr) != 0 ? free.value : null;
  } finally {
    calloc
      ..free(path)
      ..free(free);
  }
}
