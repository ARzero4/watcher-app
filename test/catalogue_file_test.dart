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

  // An app closed while a patch went in leaves SQLite's journal beside the waiting copy. Read-only,
  // SQLite refuses a file with one (it would have to roll it back), so every later download was
  // refused as "held" and unpacked again at every try.
  test('a journal left by a patch cut short is cleared, and the next download goes in', () async {
    final path = '${folder.path}/watcher.db';
    for (final end in ['-journal', '-wal', '-shm']) {
      await File('$path.next$end').writeAsBytes(List.filled(2048, 7));
    }
    final file = CatalogueFile(api, path);
    expect(await file.update(), isNull);
    expect(await File(path).readAsBytes(), contents);
    for (final end in ['-journal', '-wal', '-shm']) {
      expect(await File('$path.next$end').exists(), isFalse);
    }
  });

  test('a new file SQLite reads but that isn’t a catalogue is damage, not held', () async {
    // A database, but with none of the catalogue's tables: "no such table" is no busy file.
    final made = '${folder.path}/empty.db';
    sqlite3.open(made)
      ..execute('CREATE TABLE other (x)')
      ..close();
    packed = gzip.encode(await File(made).readAsBytes());
    final path = '${folder.path}/watcher.db';
    final file = CatalogueFile(api, path);
    expect(await file.update(), 'The download was damaged. Try again.');
    expect(await File('$path.gz.part').exists(), isFalse, reason: 'fetched afresh next time');
    expect(() => checkCatalogue(made, version: 'v2'), throwsFormatException);
    // The file in use, though, is only dropped for real damage.
    expect(() => checkCatalogue(made, whole: false), throwsA(isA<SqliteException>()));
  });

  group('a catalogue published mid-download', () {
    late HttpServer service;
    late Api own;
    // What the note says, the version the files are of, and the one both move to once the note
    // has been read (a publish landing in between).
    late String noted, serving;
    String? moveTo;
    final files = <String, List<int>>{};
    final patches = <String, List<int>>{};
    final asked = <String>[];

    setUp(() async {
      asked.clear();
      moveTo = null;
      files
        ..clear()
        ..['v2'] = gzip.encode(smallCatalogue(folder.path, version: 'v2'))
        ..['v3'] = gzip.encode(smallCatalogue(folder.path, version: 'v3'));
      patches.clear();
      service = await HttpServer.bind('127.0.0.1', 0);
      service.listen((request) async {
        final r = request.response;
        final path = request.uri.path, v = request.uri.queryParameters['v'];
        asked.add('$path ${v ?? '-'} ${request.headers.value('range') ?? ''}'.trim());
        if (path == '/v1/catalogue') {
          r.headers.contentType = ContentType.json;
          r.write(
            jsonEncode({
              'version': noted,
              'bytes': files[noted]!.length,
              if (patches[noted] case final p?) 'patch': {'from': 'v1', 'bytes': p.length},
            }),
          );
          if (moveTo case final next?) {
            serving = noted = next;
            moveTo = null;
          }
        } else if (v != null && v != serving) {
          r.statusCode = 409;
        } else if (path == '/v1/catalogue/file') {
          final bytes = files[serving]!;
          final range = request.headers.value('range');
          final from = range == null ? 0 : int.parse(range.substring(6, range.length - 1));
          if (from > 0) r.statusCode = 206;
          r.add(bytes.sublist(from));
        } else if (path == '/v1/catalogue/patch') {
          final bytes = patches[serving]!;
          final range = request.headers.value('range');
          final from = range == null ? 0 : int.parse(range.substring(6, range.length - 1));
          if (from > 0) r.statusCode = 206;
          r.add(bytes.sublist(from));
        } else {
          r.statusCode = 404;
        }
        await r.close();
      });
      own = Api(_Vault(), null, address: 'http://127.0.0.1:${service.port}');
    });

    tearDown(() => service.close(force: true));

    test('names its version; a 409 reads the note again and starts over for the new one', () async {
      final path = '${folder.path}/watcher.db';
      // Half of v2 from before, which must not be carried on into v3.
      await File('$path.gz.part').writeAsBytes(files['v2']!.sublist(0, 40));
      await File('$path.gz.part.version').writeAsString('v2');
      noted = 'v2';
      serving = 'v2';
      moveTo = 'v3';
      final file = CatalogueFile(own, path);
      expect(await file.update(), isNull);
      expect(await file.version, 'v3');
      expect(asked, [
        '/v1/catalogue -',
        '/v1/catalogue/file v2 bytes=40-',
        '/v1/catalogue -',
        '/v1/catalogue/file v3',
      ]);
      expect(await File('$path.gz.part').exists(), isFalse);
      expect(await File('$path.gz.part.version').exists(), isFalse);
    });

    test('a patch answered 409 starts over too, and nothing of it is left', () async {
      final path = '${folder.path}/watcher.db';
      await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
      noted = 'v2';
      serving = 'v2';
      moveTo = 'v3';
      patches['v2'] = [1, 2, 3];
      final file = CatalogueFile(own, path);
      expect(await file.update(), isNull);
      expect(asked.take(3), ['/v1/catalogue -', '/v1/catalogue/patch v2', '/v1/catalogue -']);
      // v3 has no patch from v1: the whole file.
      expect(asked.last, '/v1/catalogue/file v3');
      expect(await File('$path.patch.gz').exists(), isFalse);
      expect(file.ready, isTrue);
      expect(file.adoptUpdateSync(), isTrue);
      expect(await file.version, 'v3');
    });

    // A patch from v1 to v2 that goes in: the meta names v2.
    List<int> goodPatch() => gzip.encode(
      utf8.encode(
        [
          {'from': 'v1', 'to': 'v2', 'format': 1},
          {'t': 'meta', 'clear': true},
          {
            't': 'meta',
            'columns': ['key', 'value'],
            'rows': [
              ['version', 'v2'],
            ],
          },
          {'end': true, 'lines': 4},
        ].map(jsonEncode).join('\n'),
      ),
    );

    test(
      'with too little room the patch isn\'t fetched, nor the whole file, and looks wait',
      () async {
        final path = '${folder.path}/watcher.db';
        await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
        noted = serving = 'v2';
        patches['v2'] = goodPatch();
        CatalogueFile.freeSpace = (_) async => 1000;
        addTearDown(() => CatalogueFile.freeSpace = (_) async => null);
        final file = CatalogueFile(own, path);
        expect(
          await file.update(),
          'This device is out of space. Free up some room and try again.',
        );
        expect(asked, ['/v1/catalogue -']);
        expect(file.waitingForRoom(), isTrue);
        expect(file.waitingForRoom(DateTime.now().add(const Duration(hours: 1))), isFalse);
        // Room again: the patch comes and goes in.
        CatalogueFile.freeSpace = (_) async => 1 << 40;
        expect(await file.update(), isNull);
        expect(asked.last, '/v1/catalogue/patch v2');
        expect(file.ready, isTrue);
        expect(file.waitingForRoom(), isFalse);
      },
    );

    test('a patch cut short carries on from where it stopped', () async {
      final path = '${folder.path}/watcher.db';
      await File(path).writeAsBytes(smallCatalogue(folder.path, version: 'v1'));
      noted = serving = 'v2';
      final whole = patches['v2'] = goodPatch();
      await File('$path.patch.gz').writeAsBytes(whole.sublist(0, 20));
      await File('$path.patch.gz.version').writeAsString('v2');
      final file = CatalogueFile(own, path);
      expect(await file.update(), isNull);
      expect(asked, ['/v1/catalogue -', '/v1/catalogue/patch v2 bytes=20-']);
      expect(file.ready, isTrue);
      expect(await File('$path.patch.gz').exists(), isFalse);
      expect(await File('$path.patch.gz.version').exists(), isFalse);
      expect(file.adoptUpdateSync(), isTrue);
      expect(await file.version, 'v2');
    });

    test('a service that keeps moving gives up after a few tries with a message', () async {
      final path = '${folder.path}/moving.db';
      noted = 'v2';
      serving = 'v9';
      files['v9'] = files['v2']!;
      final file = CatalogueFile(own, path);
      // Every note says v2 and every file is v9.
      expect(await file.update(), 'The catalogue is being updated. Try again in a minute.');
      expect(asked.where((a) => a.startsWith('/v1/catalogue -')), hasLength(3));
      expect(file.present, isFalse);
    });
  });
}
