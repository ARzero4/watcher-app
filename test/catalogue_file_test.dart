// The catalogue download against a local stand-in for the service: a catalogue in a shape this
// app can't read is left for a newer app, and one it can is fetched, checked and unpacked.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show ZstdEncoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/data/catalogue_file.dart';

// A catalogue with just enough in it to pass the check: genres, a title and its version.
List<int> smallCatalogue(String folder, {String version = 'v2', bool titles = true}) {
  final path = '$folder/made-${DateTime.now().microsecondsSinceEpoch}.db';
  final db = sqlite3.open(path)
    ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
    ..execute('CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT)')
    ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
    ..execute("INSERT INTO pages VALUES ('genres', '[\"Drama\"]')")
    ..execute('INSERT INTO meta VALUES (?, ?)', ['version', version]);
  if (titles) db.execute("INSERT INTO titles VALUES (0, 'a-film')");
  db.close();
  final bytes = File(path).readAsBytesSync();
  File(path).deleteSync();
  return bytes;
}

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
  late List<int> contents;
  late List<int> packed;
  var fetched = 0;
  // The format each request asked for (?format=).
  final asked = <String?>[];

  setUp(() async {
    fetched = 0;
    format = null;
    asked.clear();
    folder = await Directory.systemTemp.createTemp('watcher-catfile-');
    contents = smallCatalogue(folder.path);
    packed = gzip.encode(contents);
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final r = request.response;
      asked.add(request.uri.queryParameters['format']);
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

  test(
    'one already downloaded and waiting to take over isn’t fetched into its place again',
    () async {
      final path = '${folder.path}/watcher.db';
      await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
      await File('$path.version').writeAsString('v1');
      await File('$path.next').writeAsBytes(contents);
      await File('$path.next.version').writeAsString('v2');
      final file = CatalogueFile(api, path);
      expect(file.ready, isTrue);
      expect(await file.update(), isNull);
      expect(fetched, 0);
      expect(file.ready, isTrue);
      expect(file.adoptUpdateSync(), isTrue);
      expect(await file.version, 'v2');
    },
  );

  test('an answer not shaped as expected still ends with a message to try again', () async {
    final odd = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => odd.close(force: true));
    odd.listen((request) async {
      request.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'version': 7}));
      await request.response.close();
    });
    final file = CatalogueFile(
      Api(_Vault(), null, address: 'http://127.0.0.1:${odd.port}'),
      '${folder.path}/odd.db',
    );
    expect(await file.update(), 'Watcher couldn’t get the catalogue ready. Try again.');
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

  test('format 3 is asked for by name and comes zstd-compressed, or gzipped from before', () async {
    format = 3;
    packed = ZstdEncoder().encodeBytes(contents);
    final path = '${folder.path}/z.db';
    expect(await CatalogueFile(api, path).update(), isNull);
    expect(await File(path).readAsBytes(), contents);
    expect(asked, ['3', '3']);
    // A damaged one is refused by its checksum.
    final bad = [...packed]..[packed.length ~/ 2] ^= 0xff;
    packed = bad;
    final other = CatalogueFile(api, '${folder.path}/bad.db');
    expect(await other.update(), 'The download was damaged. Try again.');
    expect(other.present, isFalse);
  });

  test('a download that isn’t a whole catalogue is refused, and the one in use stays', () async {
    final path = '${folder.path}/watcher.db';
    await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
    await File('$path.version').writeAsString('v1');
    for (final bad in [
      utf8.encode('not a catalogue'),
      smallCatalogue(folder.path, titles: false),
      smallCatalogue(folder.path, version: 'v3'),
    ]) {
      packed = gzip.encode(bad);
      final file = CatalogueFile(api, path);
      expect(await file.update(), 'The download was damaged. Try again.');
      expect(file.ready, isFalse);
      expect(await file.version, 'v1');
      expect(await File('$path.gz.part').exists(), isFalse, reason: 'fetched afresh next time');
    }
  });

  test('a catalogue in use that won’t open is dropped at start, to be fetched again', () async {
    final path = '${folder.path}/watcher.db';
    await File(path).writeAsString('damaged');
    await File('$path.version').writeAsString('v1');
    final file = CatalogueFile(api, path);
    expect(await file.dropIfBroken(), isTrue);
    expect(file.present, isFalse);
    expect(await file.version, isNull);

    await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
    expect(await file.dropIfBroken(), isFalse);
    expect(file.present, isTrue);
  });
}
