import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/settings_page.dart';
import 'package:watcher/shell/licences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every file in assets/licences is listed and has text', () {
    final files = Directory('assets/licences').listSync().whereType<File>().toList();
    final names = files.map((f) => f.uri.pathSegments.last).toSet();
    expect(names, licenceFiles.keys.toSet());
    for (final f in files) {
      expect(f.readAsStringSync().trim(), isNotEmpty, reason: f.path);
    }
  });

  test('pubspec.yaml ships the licences folder', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('- assets/licences/'));
  });

  test('registerLicences adds the engine, the fonts and the Rust crates', () async {
    registerLicences();
    registerLicences(); // a second call adds nothing more
    final entries = await LicenseRegistry.licenses.toList();
    final packages = entries.expand((e) => e.packages).toList();
    for (final name in [
      'FFmpeg',
      'mpv',
      'libplacebo',
      'FreeType',
      'Big Shoulders Display',
      'Libre Franklin',
      'watcher-torrent',
    ]) {
      expect(packages, contains(name));
    }
    // One entry per file, except the crates: one per licence text.
    expect(packages.where((p) => p == 'FFmpeg'), hasLength(1));
    expect(packages.where((p) => p == 'watcher-torrent').length, greaterThan(10));

    String text(String package) => entries
        .firstWhere((e) => e.packages.contains(package))
        .paragraphs
        .map((p) => p.text)
        .join('\n');
    expect(text('FFmpeg'), contains('GNU LESSER GENERAL PUBLIC LICENSE'));
    expect(text('mpv'), contains('GNU LESSER GENERAL PUBLIC LICENSE'));
    expect(text('FreeType'), contains('The FreeType Project LICENSE'));
    expect(text('Big Shoulders Display'), contains('SIL OPEN FONT LICENSE Version 1.1'));
    expect(text('Libre Franklin'), contains('Copyright 2020 The Libre Franklin Project Authors'));

    final crates = entries.where((e) => e.packages.contains('watcher-torrent'));
    final all = crates.expand((e) => e.paragraphs).map((p) => p.text).join('\n');
    expect(all, contains('librqbit 9.1.0'));
  });

  testWidgets('the credits head the licences, not Settings', (tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: SingleChildScrollView(child: AboutCard(version: '1.2.3')),
      ),
    );
    expect(find.textContaining('Version 1.2.3'), findsOneWidget);
    // Settings itself stays clear; the notices head the Licences page.
    expect(find.textContaining('GNU Lesser General Public License'), findsNothing);

    await tester.tap(find.text('Licences').last);
    // The licence page keeps a spinner going while it reads, so it never settles in a test.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LicensePage), findsOneWidget);
    expect(credits, contains('GNU Lesser General Public License'));
    expect(credits, contains('Information courtesy of IMDb (www.imdb.com). Used with permission.'));
    expect(credits, contains('not endorsed or certified by TMDB'));
    expect(credits, contains('anime offline database'));
    expect(find.textContaining('Information courtesy of IMDb'), findsOneWidget);
  });
}
