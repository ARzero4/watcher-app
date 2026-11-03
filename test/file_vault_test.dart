// The file that keeps the sign-in on Linux machines without a keyring.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/access/file_vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late File file;
  const token = 'renewal-token-0123456789abcdef';

  FileVault vaultOn(String machine) => FileVault(() async => file, () async => machine);

  setUp(() {
    folder = Directory.systemTemp.createTempSync('watcher-vault-');
    file = File('${folder.path}/nested/renewal.vault');
  });

  tearDown(() => folder.deleteSync(recursive: true));

  test('keeps a token across instances, encrypted on disk', () async {
    await vaultOn('machine-a').write(token);
    expect(await vaultOn('machine-a').read(), token);
    final raw = await file.readAsBytes();
    expect(latin1.decode(raw).contains(token), isFalse);
    expect(utf8.decode(raw.sublist(0, 3)), 'WV1');
    expect(File('${file.path}.new').existsSync(), isFalse);
  });

  test('two saves of the same token look different', () async {
    await vaultOn('machine-a').write(token);
    final first = await file.readAsBytes();
    await vaultOn('machine-a').write(token);
    expect(await file.readAsBytes(), isNot(first));
    expect(await vaultOn('machine-a').read(), token);
  });

  test('another machine reads nothing', () async {
    await vaultOn('machine-a').write(token);
    expect(await vaultOn('machine-b').read(), isNull);
  });

  test('a damaged or foreign file reads as nothing', () async {
    await vaultOn('machine-a').write(token);
    final bytes = await file.readAsBytes();
    bytes[bytes.length - 1] ^= 1;
    await file.writeAsBytes(bytes);
    expect(await vaultOn('machine-a').read(), isNull);
    await file.writeAsString('not a vault');
    expect(await vaultOn('machine-a').read(), isNull);
  });

  test('clear removes it, and an empty vault reads null', () async {
    final vault = vaultOn('machine-a');
    expect(await vault.read(), isNull);
    await vault.clear();
    await vault.write(token);
    await vault.write('newer');
    expect(await vault.read(), 'newer');
    await vault.clear();
    expect(file.existsSync(), isFalse);
    expect(await vault.read(), isNull);
  });

  test('no machine ID: nothing saved, nothing read', () async {
    expect(() => vaultOn('  ').write(token), throwsStateError);
    expect(await vaultOn('').read(), isNull);
  });

  if (!Platform.isWindows) {
    test('only this user can read the file', () async {
      await vaultOn('machine-a').write(token);
      final mode = (await file.stat()).mode & 0x1ff;
      expect(mode.toRadixString(8), '600');
    });
  }

  test('the file is read before the keyring, as only a newer token is ever left in it', () async {
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // A keyring that still holds an older token.
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'read' ? 'older' : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await vaultOn('machine-a').write(token);
    expect(await SecureVault(fallback: vaultOn('machine-a')).read(), token);
    await vaultOn('machine-a').clear();
    expect(await SecureVault(fallback: vaultOn('machine-a')).read(), 'older');
  });

  // In tests the keyring plugin is absent, as on a Linux machine without one.
  test('SecureVault falls back to the file when the keyring fails', () async {
    final vault = SecureVault(fallback: vaultOn('machine-a'));
    expect(await vault.read(), isNull);
    await vault.write(token);
    expect(await vault.read(), token);
    expect(await SecureVault(fallback: vaultOn('machine-a')).read(), token);
    await vault.clear();
    expect(await vault.read(), isNull);
    expect(file.existsSync(), isFalse);
  });
}
