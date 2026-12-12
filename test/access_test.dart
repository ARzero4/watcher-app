// Runs against the real service code, started on this PC by tool/test-with-server.mjs. It
// never touches the live server.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/data/catalogue_file.dart';

class MemoryVault implements DeviceVault {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String v) async => value = v;

  @override
  Future<void> clear() async => value = null;
}

// A keyring that's missing and a file that can't be written.
class _BrokenVault extends MemoryVault {
  @override
  Future<void> write(String v) async =>
      throw StateError('This machine has no ID to key the vault to.');
}

ThisDevice pc(String id) =>
    ThisDevice(platform: 'windows', label: 'Test PC', hardware: ThisDevice.hashOf(id));

final env = Platform.environment;
final address = env['WATCHER_TEST_API'] ?? '';
final admin = env['WATCHER_TEST_ADMIN'] ?? '';
final token = env['WATCHER_TEST_TOKEN'] ?? '';

var adminWrites = 0;

Future<Map<String, dynamic>> adminCall(String method, String path, [Object? body]) async {
  final http = HttpClient();
  final request = await http.openUrl(method, Uri.parse('$admin/admin/v1$path'));
  request.headers.set('x-watcher-dashboard-token', token);
  if (method != 'GET') {
    final key = 'test-${DateTime.now().microsecondsSinceEpoch}-${adminWrites++}';
    request.headers.set('idempotency-key', key);
  }
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
  }
  final response = await request.close();
  return jsonDecode(await response.transform(utf8.decoder).join()) as Map<String, dynamic>;
}

Future<String> makeInvite() async => (await adminCall('POST', '/invites', {}))['code'] as String;

void main() {
  test('a hardware id is hashed, the same way each time', () {
    expect(ThisDevice.hashOf('ABC-1 '), ThisDevice.hashOf('abc-1'));
    expect(ThisDevice.hashOf('abc-1'), matches(RegExp(r'^[a-f0-9]{64}$')));
    expect(ThisDevice.hashOf('abc-1'), isNot(ThisDevice.hashOf('abc-2')));
  });

  test('no connection counts as a passing fault', () async {
    final answer = await Api(MemoryVault(), pc('x'), address: 'http://127.0.0.1:1').renew();
    expect(answer.http, 401); // nothing saved, so nothing to renew
    final vault = MemoryVault()..value = 'token';
    final offline = await Api(vault, pc('x'), address: 'http://127.0.0.1:1').renew();
    expect(offline.http, 0);
    expect(offline.passing, isTrue);
    expect(vault.value, 'token');
  });

  test('a sign-in this device can’t save says so instead of hanging', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      request.response
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({'session': 's', 'renewal': 'r', 'username': 'ravi', 'sessionExpiresAt': 0}),
        );
      await request.response.close();
    });
    final api = Api(_BrokenVault(), pc('x'), address: 'http://127.0.0.1:${server.port}');
    final answer = await api.signIn('ravi', 'pw');
    expect(answer.ok, isFalse);
    expect(answer.message, contains('couldn’t save your sign-in'));
    expect(api.signedIn, isFalse);
    await server.close(force: true);
  });

  test('only the service’s own refusal of a renewal ends the sign-in', () async {
    var status = 403;
    Object? body = '<html>Forbidden by the proxy</html>';
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      request.response.statusCode = status;
      if (body is Map) request.response.headers.contentType = ContentType.json;
      request.response.write(body is Map ? jsonEncode(body) : body);
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    final vault = MemoryVault()..value = 'token';
    final api = Api(vault, pc('x'), address: 'http://127.0.0.1:${server.port}')..session = 'old';
    Answer? told;
    api.refusal.addListener(() => told = api.refusal.value);

    for (final (code, said) in [(403, '<html>Forbidden</html>'), (404, 'Not found'), (400, '')]) {
      status = code;
      body = said;
      final answer = await api.renew();
      expect(answer.passing, isTrue, reason: '$code from something other than the service');
      expect(vault.value, 'token');
      expect(api.signedIn, isTrue);
    }
    expect(told, isNull);

    status = 401;
    body = {
      'error': {'code': 'SIGNED_OUT', 'message': 'Please sign in again.'},
    };
    final refused = await api.renew();
    expect(refused.http, 401);
    expect(vault.value, isNull);
    expect(api.signedIn, isFalse);
    expect(told?.http, 401, reason: 'the sign-in page is shown at once');
  });

  test('an error that isn’t the service’s own shape is a plain failure, not a crash', () async {
    for (final error in [
      'Bad gateway',
      42,
      ['x'],
      <String, Object>{'code': 7, 'message': 8},
    ]) {
      final answer = Answer(http: 403, data: {'error': error});
      expect(answer.refused, isFalse);
      expect(answer.code, isNull);
      expect(answer.device, isNull);
      expect(answer.message, 'Something went wrong. Try again.');
    }
    // A renewal answered so passes, and keeps the sign-in.
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      request.response
        ..statusCode = 401
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'Unauthorized'}));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    final vault = MemoryVault()..value = 'token';
    final api = Api(vault, pc('x'), address: 'http://127.0.0.1:${server.port}')..session = 'old';
    final answer = await api.renew();
    expect(answer.passing, isTrue);
    expect(vault.value, 'token');
  });

  group('with the service', skip: address.isEmpty ? 'needs tool/test-with-server.mjs' : false, () {
    test('join, restart, a second PC, unlink, wrong password', () async {
      final vault = MemoryVault();
      final first = Api(vault, pc('desk'), address: address);
      final joined = await first.signUp(await makeInvite(), 'Ravi', 'correct horse');
      expect(joined.ok, isTrue, reason: joined.message);
      expect(first.username, 'ravi');
      expect((await first.send('GET', '/v1/sync')).ok, isTrue);

      final used = vault.value;
      final restarted = Api(vault, pc('desk'), address: address);
      expect((await restarted.renew()).ok, isTrue);
      expect((await restarted.send('GET', '/v1/sync')).ok, isTrue);
      final stale = Api(MemoryVault()..value = used, pc('desk'), address: address);
      expect((await stale.renew()).ok, isFalse, reason: 'the old token was replaced');

      final other = Api(MemoryVault(), pc('laptop'), address: address);
      final refused = await other.signIn('ravi', 'correct horse');
      expect(refused.code, 'DEVICE_LIMIT');
      expect(refused.message, contains('another PC'));

      final wrong = await other.signIn('ravi', 'wrong password');
      expect(wrong.code, 'BAD_CREDENTIALS');

      final people = (await adminCall('GET', '/people?q=ravi'))['items'] as List;
      final person = people.first as Map<String, dynamic>;
      final device = (person['devices'] as List).first as Map<String, dynamic>;
      await adminCall('DELETE', '/people/${person['id']}/devices/${device['id']}');
      expect((await restarted.send('GET', '/v1/sync')).http, 401);
      expect((await other.signIn('ravi', 'correct horse')).ok, isTrue);
    });

    test('the catalogue downloads, resumes after a break, and unpacks', () async {
      final folder = await Directory.systemTemp.createTemp('watcher-cat-');
      addTearDown(() => folder.delete(recursive: true));
      final api = Api(MemoryVault(), pc('catalogue'), address: address);
      expect((await api.signUp(await makeInvite(), 'cat', 'correct horse')).ok, isTrue);
      final path = '${folder.path}/watcher.db';
      final file = CatalogueFile(api, path);
      expect(file.present, isFalse);

      final whole = await File(env['WATCHER_TEST_GZ']!).readAsBytes();
      await File('$path.gz.part').writeAsBytes(whole.sublist(0, 10));
      var progress = 0.0;
      expect(await file.update(onProgress: (d) => progress = d), isNull);
      expect(progress, 1);
      expect(file.present, isTrue);
      checkCatalogue(path, version: 'test');
      expect(await File('$path.gz.part').exists(), isFalse);
      expect(await file.update(), isNull, reason: 'already current');
    });
  });
}
