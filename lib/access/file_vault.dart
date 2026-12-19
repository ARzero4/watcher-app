// Where the renewal token goes when the system can't keep it. On Linux the keyring is
// libsecret's Secret Service, which many machines don't run, so the token is kept in a file in
// the app's own folder instead: encrypted with AES-GCM under a key made from this machine's own
// ID, and readable only by this user. Copied to another machine, it opens to nothing. Android
// uses it too when its keystore fails to save the token: keyed to the phone's own ID for Watcher
// (android_device.dart), in the app's private folder.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart';

import 'access_client.dart';
import 'android_device.dart';

class FileVault implements DeviceVault {
  FileVault(this._file, this._machineId);

  // The token file in the app support folder, keyed to /etc/machine-id (on Android, the
  // phone's ID for Watcher).
  factory FileVault.standard() => FileVault(
    () async => File('${(await getApplicationSupportDirectory()).path}/renewal.vault'),
    Platform.isAndroid ? AndroidDevice.id : linuxMachineId,
  );

  final Future<File> Function() _file;
  final Future<String> Function() _machineId;

  static const _magic = [0x57, 0x56, 0x31]; // "WV1"
  static const _saltLength = 16, _nonceLength = 12, _tagBits = 128;
  static final _label = utf8.encode('watcher-renewal');

  static Future<String> linuxMachineId() async {
    for (final path in ['/etc/machine-id', '/var/lib/dbus/machine-id']) {
      try {
        final id = (await File(path).readAsString()).trim();
        if (id.isNotEmpty) return id;
      } on FileSystemException {
        // Try the next place.
      }
    }
    return '';
  }

  // A fresh key for each save, from the machine's ID and that save's own salt.
  static Uint8List _keyFor(String machineId, List<int> salt) => Uint8List.fromList(
    Hmac(
      sha256,
      utf8.encode(machineId),
    ).convert([...utf8.encode('watcher-vault-v1'), ...salt]).bytes,
  );

  static GCMBlockCipher _cipher(bool encrypt, Uint8List key, Uint8List nonce) =>
      GCMBlockCipher(AESEngine())
        ..init(encrypt, AEADParameters(KeyParameter(key), _tagBits, nonce, _label));

  static Uint8List _random(int length) {
    final random = Random.secure();
    return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
  }

  @override
  Future<String?> read() async {
    try {
      final machineId = (await _machineId()).trim();
      if (machineId.isEmpty) return null;
      final bytes = await (await _file()).readAsBytes();
      const head = 3 + _saltLength + _nonceLength;
      if (bytes.length < head + _tagBits ~/ 8) return null;
      for (var i = 0; i < _magic.length; i++) {
        if (bytes[i] != _magic[i]) return null;
      }
      final salt = bytes.sublist(3, 3 + _saltLength);
      final nonce = bytes.sublist(3 + _saltLength, head);
      final plain = _cipher(false, _keyFor(machineId, salt), nonce).process(bytes.sublist(head));
      return utf8.decode(plain);
    } on FileSystemException {
      return null;
    } on InvalidCipherTextException {
      // Another machine's file, or a damaged one: as good as none.
      return null;
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(String value) async {
    final machineId = (await _machineId()).trim();
    if (machineId.isEmpty) throw StateError('This machine has no ID to key the vault to.');
    final salt = _random(_saltLength);
    final nonce = _random(_nonceLength);
    final sealed = _cipher(true, _keyFor(machineId, salt), nonce).process(utf8.encode(value));
    final file = await _file();
    await file.parent.create(recursive: true);
    // The folder is closed to other users too, before anything goes in it.
    // (An Android app's own folder is closed to other apps already.)
    final chmod = !Platform.isWindows && !Platform.isAndroid;
    if (chmod) await Process.run('chmod', ['700', file.parent.path]);
    // Written beside it, closed to other users, then moved into place, so a crash mid-write
    // never leaves half a token.
    final temp = File('${file.path}.new');
    await temp.writeAsBytes(const [], flush: true);
    if (chmod) await Process.run('chmod', ['600', temp.path]);
    await temp.writeAsBytes([..._magic, ...salt, ...nonce, ...sealed], flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> clear() async {
    try {
      await (await _file()).delete();
    } on FileSystemException {
      // Nothing saved.
    }
  }
}
