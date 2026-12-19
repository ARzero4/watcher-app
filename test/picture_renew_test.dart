// A poster asked for after the session lapsed (lib/design/picture.dart): the session is renewed
// once and the poster asked for again, rather than the frame staying blank.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/app.dart';
import 'package:watcher/data/catalogue_file.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/design/picture.dart';

class _Vault implements DeviceVault {
  String? value = 'r1';

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String v) async => value = v;

  @override
  Future<void> clear() async => value = null;
}

// A 1×1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  test('a poster refused for a lapsed session is fetched again after one renewal', () async {
    final dir = Directory.systemTemp.createTempSync('watcher-picture-');
    final asked = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final r = request.response;
      final auth = request.headers.value('authorization') ?? '';
      asked.add(request.uri.path == '/v1/renew' ? 'renew' : '${request.uri.path} $auth');
      if (request.uri.path == '/v1/renew') {
        r.headers.contentType = ContentType.json;
        r.write(
          jsonEncode({
            'session': 'fresh',
            'renewal': 'r2',
            'username': 'sam',
            'sessionExpiresAt': DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
          }),
        );
      } else if (auth == 'Bearer fresh') {
        r.headers.contentType = ContentType('image', 'png');
        r.add(_png);
      } else {
        r.statusCode = 401;
      }
      await r.close();
    });
    final address = 'http://127.0.0.1:${server.port}';
    final api = Api(
      _Vault(),
      const ThisDevice(platform: 'windows', label: 'Test PC', hardware: 'x'),
      address: address,
    )..session = 'old';
    app = App.over(
      api,
      Store(File('${dir.path}/watcher.json')),
      Directory('${dir.path}/images')..createSync(),
      '${dir.path}/watcher.db',
      CatalogueFile(api, '${dir.path}/watcher.db'),
    );

    final done = Completer<Object?>();
    final picture = NetPicture('$address/poster.png').resolve(ImageConfiguration.empty);
    picture.addListener(
      ImageStreamListener(
        (image, _) => done.isCompleted ? null : done.complete(image),
        onError: (e, _) => done.isCompleted ? null : done.complete(e),
      ),
    );
    final result = await done.future.timeout(const Duration(seconds: 20));
    expect(result, isA<ImageInfo>());
    expect(asked, ['/poster.png Bearer old', 'renew', '/poster.png Bearer fresh']);
    await server.close(force: true);
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left to the system's temporary folder.
    }
  });
}
