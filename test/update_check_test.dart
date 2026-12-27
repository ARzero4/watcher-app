import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/update_check.dart';

/// Stands in for the service: what it says is newest, and the package's bytes.
class FakeService implements UpdateSource {
  String version = '1.0.2';
  List<int> bytes = List.generate(5000, (i) => i % 251);
  // Bytes the next fetch stops after, as a dropped connection would.
  int? dropAfter;
  bool damaged = false;
  bool unavailable = false;
  int fetches = 0;

  String get name => 'Watcher-$version-android.apk';

  @override
  Future<Map<String, dynamic>?> latest() async => unavailable
      ? null
      : {
          'version': version,
          'notes': 'Faster.',
          'files': {
            'android': {
              'name': name,
              'sha256': sha256.convert(bytes).toString(),
              'size': bytes.length,
            },
          },
        };

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) async {
    fetches++;
    final have = to.existsSync() ? to.lengthSync() : 0;
    var rest = bytes.sublist(have);
    if (damaged) rest = rest.map((b) => (b + 1) % 256).toList();
    final drop = dropAfter;
    if (drop != null) {
      dropAfter = null;
      to.writeAsBytesSync(rest.sublist(0, drop), mode: FileMode.append);
      throw const HttpException('dropped');
    }
    to.writeAsBytesSync(rest, mode: FileMode.append);
    progress(bytes.length);
  }
}

/// Offers a package under a given name.
class _Named extends FakeService {
  _Named(this.file);

  final String file;

  @override
  String get name => file;
}

/// A release with an APK for arm64 phones beside the one for every phone.
class _Abis extends FakeService {
  _Abis(this.arm);

  final List<int> arm;

  @override
  Future<Map<String, dynamic>?> latest() async {
    final all = (await super.latest())!;
    return {
      ...all,
      'files': {
        ...all['files'] as Map,
        'android-arm64': {
          'name': 'Watcher-$version-android-arm64.apk',
          'sha256': sha256.convert(arm).toString(),
          'size': arm.length,
        },
      },
    };
  }
}

/// The service, answering only when told to.
class _Slow implements UpdateSource {
  _Slow(this.inner);

  final FakeService inner;
  Completer<void>? gate;

  @override
  Future<Map<String, dynamic>?> latest() async {
    await gate?.future;
    return inner.latest();
  }

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) =>
      inner.fetch(name, to, progress);
}

/// The service, telling each byte of the package as it arrives.
class _Pieces implements UpdateSource {
  _Pieces(this.inner);

  final FakeService inner;
  int told = 0;

  @override
  Future<Map<String, dynamic>?> latest() => inner.latest();

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) async {
    to.writeAsBytesSync(inner.bytes);
    for (var have = 1; have <= inner.bytes.length; have++) {
      told++;
      progress(have);
    }
  }
}

void main() {
  late Directory dir;
  late FakeService service;
  final installed = <String>[];

  Updater updater({String current = '1.0.1', String? kind = 'android'}) => Updater(
    source: service,
    current: current,
    kind: kind,
    folder: Directory('${dir.path}/updates'),
    install: (file) async {
      installed.add(file.uri.pathSegments.last);
      return const Installed('Android is installing the update.', waiting: true);
    },
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-update-');
    service = FakeService();
    installed.clear();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a mismatched update range leaves the resumable prefix intact', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await server.close(force: true);
    });
    server.listen((request) async {
      final response = request.response;
      response.statusCode = 206;
      response.headers.set('content-range', 'bytes 0-1/10000000');
      response.add([0, 1]);
      await response.close();
    });
    final source = ServiceUpdates((_) async => null, (path, headers) async {
      final request = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
      headers.forEach(request.headers.set);
      return request.close();
    }, fullSpeed: () => true);
    final part = await File('${dir.path}/pkg.part').writeAsBytes([1, 2, 3]);
    await expectLater(
      source.fetchPackage(const UpdateFile('x.apk', '', 10000000), part, (_) {}),
      throwsA(isA<HttpException>()),
    );
    expect(await part.readAsBytes(), [1, 2, 3]);
  });

  for (final ranges in [true, false]) {
    test('package resumes in order with range support $ranges', () async {
      const size = 10 * 1024 * 1024 + 73;
      final server = await HttpServer.bind('127.0.0.1', 0);
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.close(force: true);
      });
      var active = 0, peak = 0;
      final data = Uint8List(size);
      for (var i = 0; i < size; i++) {
        data[i] = i % 251;
      }
      server.listen((request) async {
        final response = request.response;
        active++;
        if (active > peak) peak = active;
        try {
          final range = request.headers.value('range')!;
          final pair = range.substring(6).split('-');
          final start = ranges ? int.parse(pair.first) : 0;
          final end = ranges ? int.parse(pair.last) : size - 1;
          if (ranges) {
            response.statusCode = 206;
            response.headers.set('content-range', 'bytes $start-$end/$size');
          }
          await Future<void>.delayed(Duration(milliseconds: start == 2097163 ? 80 : 10));
          response.add(data.sublist(start, end + 1));
          await response.close();
        } on SocketException {
          // The probe stopped a server that ignored its range.
        } finally {
          active--;
        }
      });
      final source = ServiceUpdates((_) async => null, (path, headers) async {
        final request = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
        headers.forEach(request.headers.set);
        return request.close();
      }, fullSpeed: () => true);
      final part = File('${dir.path}/pkg.part');
      await part.writeAsBytes(data.take(11).toList());
      final progress = <int>[];
      await source.fetchPackage(const UpdateFile('x.apk', '', size), part, progress.add);
      expect(progress.last, size);
      expect(await sha256.bind(part.openRead()).first, sha256.convert(data));
      if (ranges) expect(peak, 4);
    });
  }

  test('a newer version is fetched, checked whole, and installed with a tap', () async {
    final u = updater();
    await u.check();
    await u.download();
    expect(u.state.value.stage, UpdateStage.ready);
    expect(u.state.value.update?.version, '1.0.2');
    await u.install();
    expect(installed, ['Watcher-1.0.2-android.apk']);
    expect(u.state.value.stage, UpdateStage.waiting);
  });

  test('the same or an older version is left alone, and so is a copy that can’t update', () async {
    service.version = '1.0.1';
    final same = updater();
    await same.check();
    expect(same.state.value.stage, UpdateStage.none);
    service.version = '1.0.0';
    await same.check();
    expect(same.state.value.stage, UpdateStage.none);
    service.version = '2.0.0';
    final dev = updater(kind: null);
    await dev.check();
    expect(dev.state.value.stage, UpdateStage.none);
    // A version with no package for this system: nothing to offer.
    final linux = updater(kind: 'linux');
    await linux.check();
    expect(linux.state.value.stage, UpdateStage.none);
    expect(linux.state.value.checkMessage, contains('no update package'));
  });

  test('an unavailable update service is shown as a retryable check failure', () async {
    service.unavailable = true;
    final u = updater()..mayFetchAlone = () => false;
    await u.check();
    expect(u.state.value.stage, UpdateStage.none);
    expect(u.state.value.checkMessage, contains('Couldn’t check'));
    service.unavailable = false;
    await u.check();
    expect(u.state.value.stage, UpdateStage.found);
    expect(u.state.value.checkMessage, isEmpty);
  });

  test('a dropped download carries on from where it stopped', () async {
    service.dropAfter = 1200;
    final u = updater();
    await u.check();
    await u.download();
    expect(u.state.value.stage, UpdateStage.failed);
    await u.download();
    expect(u.state.value.stage, UpdateStage.ready);
    expect(service.fetches, 2);
    final saved = File('${dir.path}/updates/${service.name}').readAsBytesSync();
    expect(saved, service.bytes);
  });

  test('a damaged download is never installed', () async {
    service.damaged = true;
    final u = updater();
    await u.check();
    await u.download();
    expect(u.state.value.stage, UpdateStage.failed);
    expect(u.state.value.message, contains('damaged'));
    await u.install();
    expect(installed, isEmpty);
    expect(File('${dir.path}/updates/${service.name}').existsSync(), isFalse);
  });

  test('on mobile data a phone waits for a tap, then fetches and installs', () async {
    final u = updater()..mayFetchAlone = () => false;
    await u.check();
    expect(u.state.value.stage, UpdateStage.found);
    expect(service.fetches, 0);
    await u.install();
    expect(service.fetches, 1);
    expect(installed, ['Watcher-1.0.2-android.apk']);
  });

  test('a newer version replaces the package of an older one', () async {
    final u = updater();
    await u.check();
    await u.download();
    service.version = '1.0.3';
    service.bytes = List.generate(4000, (i) => i % 7);
    await u.check();
    await u.download();
    expect(u.state.value.update?.version, '1.0.3');
    final left = Directory('${dir.path}/updates').listSync().map((f) => f.uri.pathSegments.last);
    expect(left, ['Watcher-1.0.3-android.apk']);
  });

  test('"Not now" hides the notice but keeps the update', () async {
    final u = updater();
    await u.check();
    await u.download();
    u.dismiss();
    expect(u.state.value.hidden, isTrue);
    expect(u.state.value.stage, UpdateStage.ready);
    await u.install();
    expect(installed, hasLength(1));
  });

  test('a download is told once for each whole percent, not for each piece', () async {
    var told = 0;
    service.bytes = List.generate(20000, (i) => i % 251);
    final pieces = _Pieces(service);
    final v = Updater(
      source: pieces,
      current: '1.0.1',
      kind: 'android',
      folder: Directory('${dir.path}/pieces'),
      install: (file) async => null,
    )..mayFetchAlone = () => false;
    v.state.addListener(() => told++);
    await v.check();
    await v.download();
    expect(v.state.value.stage, UpdateStage.ready);
    expect(pieces.told, 20000);
    expect(told, lessThanOrEqualTo(103));
  });

  test('a failed update keeps "Not now", and is tried again only after a wait', () async {
    var clock = DateTime(2026, 12, 19, 12);
    service.damaged = true;
    final u = Updater(
      source: service,
      current: '1.0.1',
      kind: 'android',
      folder: Directory('${dir.path}/updates'),
      install: (file) async => null,
      clock: () => clock,
    );
    await u.check();
    await u.download();
    expect(u.state.value.stage, UpdateStage.failed);
    u.dismiss();
    expect(service.fetches, 1);
    // Back in the app a minute on: left as it is.
    clock = clock.add(const Duration(minutes: 1));
    await u.check();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(service.fetches, 1);
    expect(u.state.value.stage, UpdateStage.failed);
    expect(u.state.value.hidden, isTrue);
    // After its wait: fetched again, still hidden.
    clock = clock.add(const Duration(minutes: 30));
    await u.check();
    await u.download();
    expect(service.fetches, 2);
    expect(u.state.value.hidden, isTrue);
    // Failed twice: the next wait is longer.
    clock = clock.add(const Duration(minutes: 31));
    await u.check();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(service.fetches, 2);
    expect(Updater.retryWait(1), const Duration(minutes: 30));
    expect(Updater.retryWait(2), const Duration(hours: 1));
    expect(Updater.retryWait(20), const Duration(days: 1));
  });

  test('an unzipped copy swaps its files in, keeping the old ones aside until it restarts', () {
    final from = Directory('${dir.path}/new/Watcher')..createSync(recursive: true);
    final into = Directory('${dir.path}/app')..createSync();
    File('${from.path}/watcher.exe').writeAsStringSync('new exe');
    Directory('${from.path}/data').createSync();
    File('${from.path}/data/app.so').writeAsStringSync('new code');
    File('${from.path}/data/added.txt').writeAsStringSync('new file');
    File('${into.path}/watcher.exe').writeAsStringSync('old exe');
    Directory('${into.path}/data').createSync();
    File('${into.path}/data/app.so').writeAsStringSync('old code');
    File('${into.path}/films.json').writeAsStringSync('mine');
    expect(swapInto(from, into.path), isTrue);
    expect(File('${into.path}/watcher.exe').readAsStringSync(), 'new exe');
    expect(File('${into.path}/watcher.exe.old').readAsStringSync(), 'old exe');
    expect(File('${into.path}/data/app.so').readAsStringSync(), 'new code');
    expect(File('${into.path}/data/added.txt').readAsStringSync(), 'new file');
    expect(
      File('${into.path}/films.json').readAsStringSync(),
      'mine',
      reason: 'nothing else touched',
    );
  });

  test('a package already downloaded is kept at the next start, not fetched again', () async {
    final first = updater();
    await first.check();
    await first.download();
    expect(service.fetches, 1);
    // Watcher closed without updating, and opened again: a new updater, the same folder, given
    // with the other kind of slash, as Windows may.
    final again = Updater(
      source: service,
      current: '1.0.1',
      kind: 'android',
      folder: Directory([dir.path, 'updates'].join(Platform.pathSeparator)),
      install: (file) async => const Installed('', waiting: true),
    );
    await again.check();
    await again.download();
    expect(again.state.value.stage, UpdateStage.ready);
    expect(service.fetches, 1, reason: 'the finished download was used, not fetched again');
  });

  test('a whole download that was never put in place is checked, not asked for again', () async {
    final u = updater()..mayFetchAlone = () => false;
    await u.check();
    // Closed while it was checked last time: the part is full size, under its .part name.
    Directory('${dir.path}/updates').createSync();
    File('${dir.path}/updates/${service.name}.part').writeAsBytesSync(service.bytes);
    await u.download();
    expect(u.state.value.stage, UpdateStage.ready);
    expect(service.fetches, 0);
    expect(File('${dir.path}/updates/${service.name}').readAsBytesSync(), service.bytes);
    // A full-size part that isn't the package is fetched again from the start.
    final v = updater()..mayFetchAlone = () => false;
    service.version = '1.0.3';
    await v.check();
    File('${dir.path}/updates/${service.name}.part')
        .writeAsBytesSync(List.filled(service.bytes.length, 9));
    await v.download();
    expect(v.state.value.stage, UpdateStage.ready);
    expect(service.fetches, 1);
  });

  test('Android refusing or failing an install says so instead of "installing"', () async {
    final u = updater();
    await u.check();
    await u.install();
    expect(u.state.value.stage, UpdateStage.waiting);
    u.installStatus(3, '');
    expect(u.state.value.stage, UpdateStage.failed);
    expect(u.state.value.message, contains('cancelled'));
    // Once failed, a late answer changes nothing.
    u.installStatus(1, 'late');
    expect(u.state.value.message, contains('cancelled'));
  });

  test('a fetch whose connection goes quiet stops instead of waiting for ever', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      request.response
        ..contentLength = 100
        ..add(List.filled(10, 1));
      await request.response.flush();
      // Then nothing more.
    });
    final client = HttpClient();
    final source = ServiceUpdates((_) async => null, (path, headers) async {
      final request = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
      headers.forEach(request.headers.set);
      return request.close();
    }, idle: const Duration(milliseconds: 300));
    final part = File('${dir.path}/quiet.part');
    await expectLater(source.fetch('x.apk', part, (_) {}), throwsA(isA<Exception>()));
    client.close(force: true);
    await server.close(force: true);
  });

  test('a package name that isn’t a plain file name is refused', () async {
    for (final bad in ['../watcher.json', r'..\watcher.json', '.hidden', 'a/b.apk', '']) {
      final source = _Named(bad);
      final u = Updater(
        source: source,
        current: '1.0.1',
        kind: 'android',
        folder: Directory('${dir.path}/updates'),
      );
      await u.check();
      expect(u.state.value.stage, UpdateStage.none, reason: bad);
      expect(source.fetches, 0, reason: bad);
    }
  });

  test(
    'a tap on Install while the service is asked isn’t overwritten by what it answers',
    () async {
      final slow = _Slow(service);
      final u = Updater(
        source: slow,
        current: '1.0.1',
        kind: 'android',
        folder: Directory('${dir.path}/updates'),
        install: (file) async => const Installed('', waiting: true),
      )..mayFetchAlone = () => false;
      await u.check();
      await u.download();
      slow.gate = Completer<void>();
      final asking = u.check();
      // Tapped while it asks, and meanwhile a newer version came out.
      u.state.value = u.state.value.copy(stage: UpdateStage.installing);
      service.version = '1.0.3';
      slow.gate!.complete();
      await asking;
      expect(u.state.value.stage, UpdateStage.installing);
      expect(u.state.value.update?.version, '1.0.2');
    },
  );

  test(
    'up to date, what an earlier update left is cleared, and one file that won’t go is skipped',
    () async {
      final updates = Directory('${dir.path}/updates')..createSync();
      File('${updates.path}/Watcher-1.0.0-android.apk').writeAsStringSync('old');
      Directory('${updates.path}/unpacked/Watcher').createSync(recursive: true);
      service.version = '1.0.1';
      await updater().check();
      expect(updates.listSync(), isEmpty);
      // A newer one's download goes ahead even when an old file is held open.
      final held = File('${updates.path}/held.apk')..writeAsStringSync('x');
      final handle = held.openSync(mode: FileMode.append);
      service.version = '1.0.2';
      final u = updater();
      await u.check();
      await u.download();
      handle.closeSync();
      expect(u.state.value.stage, UpdateStage.ready);
    },
  );

  test('a Windows file passes only when signed by Watcher and untouched since', () {
    expect(signedByWatcher('UnknownError', windowsSigner), isTrue);
    expect(signedByWatcher('Valid', windowsSigner.toLowerCase()), isTrue);
    expect(
      signedByWatcher('HashMismatch', windowsSigner),
      isFalse,
      reason: 'changed after signing',
    );
    expect(signedByWatcher('NotSigned', ''), isFalse);
    expect(signedByWatcher('Valid', 'ABCDEF'), isFalse, reason: 'someone else’s');
    final ok = [
      'UnknownError|$windowsSigner|C:\\u\\Watcher\\watcher.exe',
      'UnknownError|$windowsSigner|C:\\u\\Watcher\\libmpv-2.dll',
      'NotSigned||C:\\u\\Watcher\\flutter_windows.dll',
      'Valid|MSFT|C:\\u\\Watcher\\vcruntime140.dll',
    ];
    expect(unpackedSigned(ok), isTrue);
    expect(
      unpackedSigned([...ok, 'NotSigned||C:\\u\\Watcher\\extra.exe']),
      isFalse,
      reason: 'any program',
    );
    expect(unpackedSigned([...ok, 'HashMismatch|MSFT|C:\\u\\Watcher\\msvcp140.dll']), isFalse);
    expect(
      unpackedSigned([...ok.skip(1), 'HashMismatch|$windowsSigner|C:\\u\\Watcher\\watcher.exe']),
      isFalse,
    );
    expect(unpackedSigned(ok.skip(1).toList()), isFalse, reason: 'no watcher.exe');
  });

  test('a phone takes the APK for its own processor, or the one for every phone', () async {
    final arm = List.generate(3000, (i) => i % 7);
    final both = _Abis(arm);
    Updater phone(UpdateSource source, String? own) => Updater(
      source: source,
      current: '1.0.1',
      kind: 'android',
      ownKind: () async => own,
      folder: Directory('${dir.path}/updates-$own'),
      install: (file) async => null,
    );
    final arm64 = phone(both, 'android-arm64');
    await arm64.check();
    expect(arm64.state.value.update?.file.name, 'Watcher-1.0.2-android-arm64.apk');
    expect(arm64.state.value.update?.file.size, arm.length);
    // None built for this one (a 32-bit x86 system), or none said: the APK for every phone.
    for (final own in ['android-x86', null]) {
      final other = phone(both, own);
      await other.check();
      expect(other.state.value.update?.file.name, 'Watcher-1.0.2-android.apk', reason: own);
    }
    // A release from before there were APKs per processor.
    final older = phone(service, 'android-arm64');
    await older.check();
    expect(older.state.value.update?.file.name, 'Watcher-1.0.2-android.apk');
    // Android's names for its processors.
    expect(abiKind('arm64-v8a'), 'android-arm64');
    expect(abiKind('armeabi-v7a'), 'android-arm');
    expect(abiKind('x86_64'), 'android-x64');
    expect(abiKind('x86'), isNull);
    expect(abiKind(null), isNull);
  });

  test('compares versions as numbers', () {
    expect(isNewer('1.10.0', '1.9.9'), isTrue);
    expect(isNewer('v2.0.0', '1.99.99'), isTrue);
    expect(isNewer('1.0.1+7', '1.0.1'), isFalse);
    expect(isNewer('1.0.0', '1.0.0-beta.2'), isTrue);
    expect(isNewer('1.0.0-beta.2', '1.0.0'), isFalse);
    expect(isNewer('1.0', '1.0.0'), isFalse);
  });

  test('the built-in version matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    // Release builds may pass it in with --dart-define; tests run without it, so this guards
    // the fallback against pubspec.yaml moving on without it.
    expect(appVersion, version);
  });

  test('PowerShell quoting holds every kind of single quote a path may have', () async {
    expect(psQuoted(r'C:\Users\Ana\x'), r"'C:\Users\Ana\x'");
    expect(psQuoted("O'Neil"), "'O''Neil'");
    for (final q in ['\u2018', '\u2019', '\u201A', '\u201B']) {
      expect(psQuoted('a${q}b'), "'a$q${q}b'");
    }
    // Dollar signs and backticks mean nothing inside single quotes, and are left as they are.
    expect(psQuoted(r'a$b`c'), r"'a$b`c'");
    if (!Platform.isWindows) return;
    // PowerShell itself reads each back as it was.
    const odd = "C:\\Users\\Ana O'Neil \u2018x\u2019 \u201Ay\u201B \$env:TEMP `n [1]";
    final said = await Process.run('powershell', [
      '-NoProfile',
      '-Command',
      '[Console]::OutputEncoding = [Text.Encoding]::UTF8; Write-Output ${psQuoted(odd)}',
    ], stdoutEncoding: const Utf8Codec());
    expect((said.stdout as String).trim(), odd);
  });
}
