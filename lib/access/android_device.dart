// A phone's own ID, for linking the account to it. Android gives each app its own ID per phone
// (Settings.Secure.ANDROID_ID), which lasts until the phone is reset, so only a hash of it ever
// leaves the device (see ThisDevice).
import 'package:flutter/services.dart';

const _channel = MethodChannel('watcher/android');

abstract final class AndroidDevice {
  static Future<String> _ask(String method) async {
    try {
      return await _channel.invokeMethod<String>(method) ?? '';
    } on PlatformException {
      return '';
    } on MissingPluginException {
      return '';
    }
  }

  static Future<String> id() => _ask('deviceId');

  // The phone's name as the account page shows it, such as "Google Pixel 8".
  static Future<String> model() async {
    final name = await _ask('model');
    return name.isEmpty ? 'Android phone' : name;
  }
}
