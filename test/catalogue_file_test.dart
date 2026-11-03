// The catalogue download against a local stand-in for the service: a catalogue in a shape this
// app can't read is left for a newer app, and one it can is fetched and unpacked.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/data/catalogue_file.dart';

class _Vault implements DeviceVault {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String value) async {}

  @override
  Future<void> clear() async {}
}

void main() {
  late HttpServer server;
  late Directory folder;
  late Api api;
  Object? format;
  final contents = utf8.encode('catalogue contents');
  final packed = gzip.encode(contents);
  var fetched = 0;

  setUp(() async {
    fetched = 0;
    format = null;
    folder = await Directory.systemTemp.createTemp('watcher-catfile-');
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final r = request.response;
      if (request.uri.path == '/v1/catalogue') {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode({'version': 'v2', 'bytes': packed.length, 'format': ?format}));
      } else if (request.uri.path == '/v1/catalogue/file') {
        fetched++;
        r.add(packed);
      } else {
        r.statusCode = 404;
      }
      await r.close();
    });
    api = Api(_Vault(), null, address: 'http://127.0.0.1:${server.port}');
  });

  tearDown(() async {
    await server.close(force: true);
    await folder.delete(recursive: true);
  });

  test('a catalogue in a newer shape waits for a newer app, and the old one stays', () async {
    final path = '${folder.path}/watcher.db';
    await File(path).writeAsString('old');
    await File('$path.version').writeAsString('v1');
    format = catalogueFormat + 1;
    final file = CatalogueFile(api, path);
    expect(await file.update(), 'A newer catalogue needs the latest Watcher.');
    expect(fetched, 0);
    expect(file.ready, isFalse);
    expect(await File(path).readAsString(), 'old');
    expect(await file.version, 'v1');
  });

  test('one in this shape, or from before shapes were numbered, is fetched', () async {
    for (final f in [null, catalogueFormat]) {
      format = f;
      final path = '${folder.path}/${f ?? 'none'}.db';
      final file = CatalogueFile(api, path);
      expect(await file.update(), isNull);
      expect(await File(path).readAsBytes(), contents);
      expect(await file.version, 'v2');
    }
    expect(fetched, 2);
  });
}
