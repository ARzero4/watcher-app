// Android's daily look for new episodes with Watcher closed (lib/android/episode_check.dart):
// nothing is told, nor any file made, until someone is signed in and Watcher has looked once.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/android/episode_check.dart';
import 'package:watcher/android/new_episodes.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/store.dart';

// A catalogue with nothing in it but its genres.
void _catalogue(String path) {
  if (File(path).existsSync()) File(path).deleteSync();
  sqlite3.open(path)
    ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
    ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
    ..execute('''INSERT INTO pages VALUES ('genres', '[]')''')
    ..close();
}

void main() {
  late Directory folder;

  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-episodes'));
  tearDown(() => folder.deleteSync(recursive: true));

  void write(String name, Object json) =>
      File('${folder.path}/$name').writeAsStringSync(jsonEncode(json));

  test('nothing here yet: nothing told', () {
    expect(episodesToTell(folder.path), isNull);
    expect(episodesToTell('${folder.path}/missing'), isNull);
  });

  test('no catalogue, or no one signed in: nothing told', () {
    write('watcher.json', {'owner': 'sam', 'list': <String>[], 'progress': <String, Object>{}});
    expect(episodesToTell(folder.path), isNull);
    File('${folder.path}/watcher.db').writeAsStringSync('');
    write('watcher.json', {'list': <String>[], 'progress': <String, Object>{}});
    expect(episodesToTell(folder.path), isNull);
  });

  test('signed out, or Watcher looking at this moment: nothing told, nothing changed', () {
    final looked = DateTime(2026, 12, 1).millisecondsSinceEpoch;
    write('watcher.json', {
      'owner': 'sam',
      'out': true,
      'list': <String>[],
      'progress': <String, Object>{},
    });
    File('${folder.path}/watcher.db').writeAsStringSync('');
    write('episode-alerts.json', {'since': looked, 'told': <String, int>{}});
    final alerts = File('${folder.path}/episode-alerts.json');
    final before = alerts.readAsStringSync();
    expect(episodesToTell(folder.path), isNull);
    expect(alerts.readAsStringSync(), before);
    // Signed in, but the app is looking (its lock is there): the job leaves it.
    write('watcher.json', {'owner': 'sam', 'list': <String>[], 'progress': <String, Object>{}});
    _catalogue('${folder.path}/watcher.db');
    File('${folder.path}/episode-alerts.json.lock').writeAsStringSync('');
    expect(episodesToTell(folder.path), isNull);
    expect(alerts.readAsStringSync(), before);
    // A lock left by a look that never finished doesn't hold it up for good.
    File('${folder.path}/episode-alerts.json.lock')
        .setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    expect(episodesToTell(folder.path), isNull, reason: 'nothing new to tell');
    expect(File('${folder.path}/episode-alerts.json.lock').existsSync(), isFalse);
  });

  test('two looks read what the other told, so nothing is told twice', () {
    final file = File('${folder.path}/episode-alerts.json');
    final app = NewEpisodeAlerts(file);
    final job = NewEpisodeAlerts(file);
    write('watcher.json', {'owner': 'sam', 'list': <String>[], 'progress': <String, Object>{}});
    _catalogue('${folder.path}/watcher.db');
    final store = Store(File('${folder.path}/watcher.json'), away: false);
    final catalogue = Catalogue('${folder.path}/watcher.db');
    addTearDown(catalogue.close);
    // The job's look notes the time; the app, which read the file before, takes it up.
    expect(job.look(store, catalogue), isNull);
    final since = job.since;
    expect(app.since, isNull);
    write('episode-alerts.json', {
      'since': since!.millisecondsSinceEpoch,
      'told': {'dark/2:5': DateTime.now().millisecondsSinceEpoch},
    });
    app.look(store, catalogue);
    expect(app.since?.millisecondsSinceEpoch, since.millisecondsSinceEpoch);
    expect(app.told.keys, ['dark/2:5']);
  });

  test('Watcher never looked on this phone: the first look is its own', () {
    write('watcher.json', {'owner': 'sam', 'list': <String>[], 'progress': <String, Object>{}});
    File('${folder.path}/watcher.db').writeAsStringSync('');
    expect(episodesToTell(folder.path), isNull);
    expect(File('${folder.path}/episode-alerts.json').existsSync(), isFalse);
  });
}
