// The Download button says "Already in Downloads" once everything it saves is there, downloading
// or done, and then opens Downloads instead of looking for another copy.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/save_best.dart';

void main() {
  late Directory folder;
  final made = <Downloads>[];

  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-save-'));
  tearDown(() {
    for (final d in made) {
      d.dispose();
    }
    made.clear();
    folder.deleteSync(recursive: true);
  });

  Map<String, Object?> item(String id, String slug, String state, {String? ep}) {
    final file = '${folder.path}/$id.mkv';
    if (state == 'done') File(file).writeAsBytesSync([0]);
    return {
      'id': id,
      'slug': slug,
      'title': slug,
      'label': '1080p',
      // Nothing listens there, and nothing here is queued, so nothing asks.
      'url': 'http://127.0.0.1:1/$id.mkv',
      'kind': 'file',
      'file': file,
      'ep': ?ep,
      'state': state,
      'total': 1000,
      'received': state == 'done' ? 1000 : 400,
    };
  }

  Future<Downloads> make(WidgetTester tester, List<Map<String, Object?>> items) async {
    final d = (await tester.runAsync(() async {
      final list = File('${folder.path}/list-${made.length}.json')
        ..writeAsStringSync(jsonEncode({'items': items}));
      return Downloads(list);
    }))!;
    made.add(d);
    return d;
  }

  Future<void> show(WidgetTester tester, Widget button) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: button)),
      ),
    );
    await tester.pump();
  }

  testWidgets('a film being downloaded, or downloaded, says so and opens Downloads', (
    tester,
  ) async {
    final d = await make(tester, [
      item('a', 'heat', 'paused'),
      item('b', 'alien', 'done'),
      item('c', 'jaws', 'failed'),
    ]);
    var opened = 0, saved = 0;
    Widget button(String slug) => SaveButton(
      key: ValueKey(slug),
      downloads: d,
      saves: [slug],
      onSave: () async {
        saved++;
        return '';
      },
      onOpen: () => opened++,
    );

    for (final slug in ['heat', 'alien']) {
      await show(tester, button(slug));
      expect(find.text(SaveButton.already), findsOneWidget, reason: slug);
      expect(find.byIcon(Icons.download_done), findsOneWidget);
      await tester.tap(find.byType(SaveButton));
      await tester.pump();
    }
    expect(opened, 2);
    expect(saved, 0);

    // A failed download, or none at all, still offers Download.
    for (final slug in ['jaws', 'up']) {
      await show(tester, button(slug));
      expect(find.text('Download'), findsOneWidget, reason: slug);
      await tester.tap(find.byType(SaveButton));
      await tester.pump();
    }
    expect(saved, 2);
    expect(opened, 2);
  });

  testWidgets('a season says so only when every episode is there', (tester) async {
    final d = await make(tester, [
      item('a', 'dark', 'done', ep: '1:1'),
      item('b', 'dark', 'paused', ep: '1:2'),
    ]);
    Future<void> season(List<String> eps) => show(
      tester,
      SaveButton(
        key: ValueKey(eps.join()),
        label: 'Download season',
        downloads: d,
        saves: [for (final e in eps) 'dark/$e'],
        onSave: () async => '',
      ),
    );
    await season(['1:1', '1:2']);
    expect(find.text(SaveButton.already), findsOneWidget);
    await season(['1:1', '1:2', '1:3']);
    expect(find.text('Download season'), findsOneWidget);
  });
}
