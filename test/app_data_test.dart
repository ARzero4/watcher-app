// What the app does with its data against a local stand-in for the service: newer catalogues
// fetched only where Watcher may fetch by itself, signing out only once the send under way is
// done, and the lists ranked again when the other device changes the country.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/app.dart';
import 'package:watcher/data/catalogue_file.dart';
import 'package:watcher/data/hidden.dart';
import 'package:watcher/data/source_checks.dart';
import 'package:watcher/data/store.dart';

class _Vault implements DeviceVault {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String value) async {}

  @override
  Future<void> clear() async {}
}

// A catalogue file that only counts the looks for a newer one.
class _CountingFile extends CatalogueFile {
  _CountingFile(super.api, super.path);

  int looks = 0;

  @override
  bool get ready => false;

  @override
  Future<String?> update({void Function(double)? onProgress}) async {
    looks++;
    return null;
  }
}

int _code(String c) => c.codeUnitAt(0) * 256 + c.codeUnitAt(1);

void main() {
  // The app listens for its window coming and going; its requests go to the real local server,
  // not the test binding's stand-in that answers every one with 400.
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  late Directory dir;
  late HttpServer server;
  late Api api;
  // What the service was asked, in order.
  final asked = <String>[];
  // The account's copy, as GET /v1/sync answers it.
  late Map<String, Object?> synced;
  // Holds a PUT's answer until completed.
  Completer<void>? holdPut;
  late Completer<void> putSeen;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('watcher-app-');
    asked.clear();
    synced = {'progress': {}, 'list': [], 'region': 'IN'};
    holdPut = null;
    putSeen = Completer<void>();
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      final r = request.response;
      final what = '${request.method} ${request.uri.path}';
      asked.add(what);
      if (what == 'GET /v1/sync') {
        r.headers
          ..contentType = ContentType.json
          ..set(HttpHeaders.etagHeader, '"1"');
        r.write(jsonEncode(synced));
      } else if (what == 'PUT /v1/sync') {
        if (!putSeen.isCompleted) putSeen.complete();
        await holdPut?.future;
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        synced = (body as Map).cast<String, Object?>();
        asked.add('PUT answered');
        r.headers.contentType = ContentType.json;
        r.write('{}');
      } else if (what == 'POST /v1/signout') {
        r.write('{}');
      } else {
        r.statusCode = 404;
      }
      await r.close();
    });
    api = Api(_Vault(), null, address: 'http://127.0.0.1:${server.port}')..session = 's';
  });

  tearDown(() async {
    HiddenTitles.shared.reset();
    SourceChecks.shared.reset();
    await server.close(force: true);
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // The catalogue still open on Windows: left to the system's temporary folder.
    }
  });

  App appWith(CatalogueFile file) => App.over(
    api,
    Store(File('${dir.path}/watcher.json')),
    Directory('${dir.path}/images'),
    file.path,
    file,
  );

  test('a newer catalogue is fetched only where Watcher may fetch by itself', () async {
    final path = '${dir.path}/watcher.db';
    File(path).writeAsStringSync('in use');
    final file = _CountingFile(api, path);
    final app = appWith(file)..fetchAloneForTests = () => false;
    // A phone on mobile data, or Data Saver on: not after signing in, coming back online, or at
    // any later look.
    await app.lookForCatalogue();
    expect(file.looks, 0);
    // On Wi-Fi.
    app.fetchAloneForTests = () => true;
    await app.lookForCatalogue();
    expect(file.looks, 1);
    // Offline, nothing is asked.
    app.offline.value = true;
    await app.lookForCatalogue();
    expect(file.looks, 1);
  });

  test(
    'signing out waits for the send under way, though a second send was asked meanwhile',
    () async {
      final file = CatalogueFile(api, '${dir.path}/none.db');
      final app = appWith(file)..fetchAloneForTests = () => false;
      await app.pullSync();
      app.store.toggleList('heat');
      holdPut = Completer<void>();
      final first = app.pushNow();
      await putSeen.future;
      // A wait ending mid-send asks again: that's the same send, still going.
      final second = app.pushNow();
      var signedOut = false;
      final out = app.signOut().then((_) => signedOut = true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(signedOut, isFalse, reason: 'the change is still on its way');
      expect(asked, isNot(contains('POST /v1/signout')));
      holdPut!.complete();
      await Future.wait([first, second, out]);
      expect(
        asked.indexOf('PUT answered'),
        lessThan(asked.indexOf('POST /v1/signout')),
        reason: 'sent before the sign-in went',
      );
      expect(synced['list'], ['heat']);
    },
  );

  test('signed out or refused, nothing more is read, sent or tried again', () async {
    final file = CatalogueFile(api, '${dir.path}/none.db');
    final app = appWith(file)..fetchAloneForTests = () => false;
    app.belongTo('sam');
    await app.pullSync();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(asked, contains('GET /v1/sync'));
    // The service refused this device: the session is gone, and main.dart stops the sync.
    api.session = null;
    app.stopSync();
    expect(app.store.signedOut, isTrue, reason: 'kept for the phone’s look with no screen');
    asked.clear();
    app.store.toggleList('heat');
    await app.pullSync();
    await app.flushSync();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(asked, isEmpty);
    // Signed in again: as before.
    api.session = 's';
    app.belongTo('sam');
    expect(app.store.signedOut, isFalse);
    await app.pullSync();
    expect(asked, contains('GET /v1/sync'));
    app.stopSync();
  });

  test('a country changed on the other device ranks the lists for it at once', () async {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    for (final (i, slug) in ['heat', 'war', 'dune'].indexed) {
      db.execute(
        "INSERT INTO titles VALUES (?, ?, ?, 2000, 0, '[0]', 100, NULL, '', '', '', 0, NULL)",
        [i, slug, slug],
      );
    }
    db
      ..execute("INSERT INTO ranks VALUES ('IN', '[1, 0, 2]')")
      ..execute("INSERT INTO ranks VALUES ('US', '[2, 1, 0]')")
      ..close();
    final app = appWith(CatalogueFile(api, path))..fetchAloneForTests = () => false;
    await app.library.load('IN');
    await app.pullSync();
    int rankOf(String slug) => app.library.bySlug[slug]!.rank;
    expect(rankOf('war'), 0);

    // The other device chose the US; this one sends a change of its own and takes that in.
    synced = {
      'progress': {
        '#region': {
          'time': _code('US'),
          'duration': 0,
          'updated': DateTime.now().millisecondsSinceEpoch + 60000,
        },
      },
      'list': [],
      'region': 'US',
    };
    app.store.toggleList('heat');
    await app.pushNow();
    expect(app.store.region, 'US');
    expect(rankOf('dune'), 0, reason: 'ranked for the US without waiting for a return to the app');
    app.catalogue.close();
  });
}
