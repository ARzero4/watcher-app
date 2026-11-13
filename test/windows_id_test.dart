// This PC's ID read straight from the registry is the one reg.exe gave, so a PC linked to an
// account before stays the same device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/windows_id.dart';

void main() {
  test('the registry read gives what reg.exe did', () async {
    final found = await Process.run('reg', [
      'query',
      r'HKLM\SOFTWARE\Microsoft\Cryptography',
      '/v',
      'MachineGuid',
    ]);
    final viaReg = RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)').firstMatch('${found.stdout}')?[1];
    expect(viaReg, isNotNull);
    expect(windowsMachineGuid(), viaReg);
  }, skip: Platform.isWindows ? false : 'Windows only');
}
