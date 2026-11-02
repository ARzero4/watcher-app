import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/update_check.dart';

/// Stands in for GitHub: counts calls and answers with whatever the test sets.
class FakeGitHub {
  int calls = 0;
  int status = 200;
  String tag = 'v1.0.0';
  String page = 'https://github.com/ARzero4/watcher-releases/releases/tag/v1.0.0';
  bool fail = false;
  Uri? asked;

  Future<({int status, String body})> call(Uri uri) async {
    calls++;
    asked = uri;
    if (fail) throw const SocketException('offline');
    return (status: status, body: jsonEncode({'tag_name': tag, 'html_url': page}));
  }
}

void main() {
  late Directory dir;
  late FakeGitHub github;
  var now = DateTime.utc(2026, 11, 2, 9);

  UpdateCheck check({String current = '1.0.0'}) => UpdateCheck(
    stateFile: File('${dir.path}/update-check.json'),
    fetch: github.call,
    current: current,
    now: () => now,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('watcher-update-');
    github = FakeGitHub();
    now = DateTime.utc(2026, 11, 2, 9);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a newer release gives a notice with its version and page', () async {
    github
      ..tag = 'v1.2.0'
      ..page = 'https://github.com/ARzero4/watcher-releases/releases/tag/v1.2.0';
    final c = check();
    final notice = await c.run();
    expect(github.asked.toString(), latestRelease);
    expect(notice?.version, '1.2.0');
    expect(notice?.page.toString(), 'https://github.com/ARzero4/watcher-releases/releases/tag/v1.2.0');
    expect(c.available.value, notice);
  });

  test('the same or an older release gives no notice', () async {
    github.tag = 'v1.0.0';
    expect(await check().run(), isNull);
    now = now.add(const Duration(days: 2));
    github.tag = 'v0.9.5';
    expect(await check().run(), isNull);
  });

  test('asks at most once a day, and keeps the notice from the last answer', () async {
    github.tag = 'v1.1.0';
    expect((await check().run())?.version, '1.1.0');
    now = now.add(const Duration(hours: 23));
    github.tag = 'v1.5.0';
    expect((await check().run())?.version, '1.1.0'); // a restart the same day: no new question
    expect(github.calls, 1);
    now = now.add(const Duration(hours: 2));
    expect((await check().run())?.version, '1.5.0');
    expect(github.calls, 2);
  });

  test('a failed attempt also counts, and never throws', () async {
    github.fail = true;
    expect(await check().run(), isNull);
    github.fail = false;
    github.tag = 'v2.0.0';
    expect(await check().run(), isNull);
    expect(github.calls, 1);
    now = now.add(const Duration(days: 1));
    expect((await check().run())?.version, '2.0.0');
  });

  test('a GitHub error keeps the previous answer', () async {
    github.tag = 'v1.1.0';
    await check().run();
    now = now.add(const Duration(days: 1));
    github.status = 403; // rate limited
    expect((await check().run())?.version, '1.1.0');
  });

  test('a broken state file is ignored', () async {
    File('${dir.path}/update-check.json').writeAsStringSync('{not json');
    github.tag = 'v1.0.1';
    expect((await check().run())?.version, '1.0.1');
  });

  test('only links to our own releases page', () async {
    github
      ..tag = 'v1.3.0'
      ..page = 'https://example.com/not-us';
    expect((await check().run())?.page.toString(), releasesPage);
  });

  test('dismissing hides that version until a newer one appears', () async {
    github.tag = 'v1.1.0';
    final c = check();
    await c.run();
    await c.dismiss();
    expect(c.available.value, isNull);
    expect(await check().run(), isNull);
    now = now.add(const Duration(days: 1));
    github.tag = 'v1.2.0';
    expect((await check().run())?.version, '1.2.0');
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
    final version = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
        .firstMatch(pubspec)!
        .group(1);
    // Release builds pass the tag in with --dart-define; tests run without it, so this
    // guards the fallback against pubspec.yaml moving on without it.
    expect(appVersion, version);
  });
}
