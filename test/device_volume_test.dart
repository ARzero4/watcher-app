// The device's own volume as the player follows it (device_volume.dart).
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/device_volume.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a read that began before a write isn’t taken as the device’s own change', () async {
    const channel = MethodChannel('watcher/volume');
    var level = 0.4;
    // The read the player's look for changes starts, held until the test lets it answer.
    Completer<Map<String, Object?>>? held;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'get':
          final hold = held;
          if (hold != null) {
            held = null;
            return hold.future;
          }
          return {'level': level, 'muted': false};
        case 'set':
          level = (call.arguments as Map)['level'] as double;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final device = DeviceVolume();
    expect((await device.start())?.level, 0.4);
    // The look starts reading; the device still says 40%.
    final slow = held = Completer<Map<String, Object?>>();
    final looking = device.changed();
    // A step past 200% raises it to 45%, written and read back while that read waits.
    device.write(level: 0.45);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(device.level, 0.45);
    slow.complete({'level': 0.4, 'muted': false});
    expect(await looking, isNull, reason: 'from before the write');
    expect(device.level, 0.45, reason: 'the next step goes on from the level written');
  }, skip: !Platform.isWindows);
}
