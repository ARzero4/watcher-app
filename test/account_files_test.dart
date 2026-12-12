// What each person keeps on a device several accounts sign in to (data/account_files.dart): put
// aside when another account signs in, back when they sign in again, none of it shown to anyone
// else. The player's settings for the device stay; only its per-title ones are a person's.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:watcher/android/new_episodes.dart';
import 'package:watcher/data/account_files.dart';
import 'package:watcher/data/recent_searches.dart';
import 'package:watcher/data/series_alerts.dart';
import 'package:watcher/data/ui_memory.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/player/prefs.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-accounts-'));
  tearDown(() => dir.deleteSync(recursive: true));

  File at(String name) => File(p.join(dir.path, name));

  test('one account’s files are put aside for the next, and come back with it', () {
    final searches = RecentSearches(at('searches.json'))..add('dune');
    final memory = UiMemory(at('ui.json'))..set('hero', 'random');
    final views = ViewChoice(at('views.json'))..choose(null, ResultsView.list);
    final alerts = SeriesAlerts()
      ..open(at('series-alerts.json'))
      ..follow('severance', true);
    at('episode-alerts.json').writeAsStringSync(jsonEncode({'since': 1, 'told': {}}));
    final prefs = PlayerPrefs(at('player.json'))
      ..set({
        'appVolume': 1.5,
        'delays': {'heat': 0.5},
        'seriesLangs': {
          'severance': {'subLang': 'fre'},
        },
      });

    // Files from before they were parked are the account signed in then: ana's.
    parkAccountFiles(dir.path, from: 'ana', to: 'ben', prefs: prefs);
    for (final r in [searches.reload, memory.reload, views.reload, alerts.reload]) {
      r();
    }
    expect(searches.words, isEmpty);
    expect(memory.get<String>('hero'), isNull);
    expect(views.of(), ResultsView.posters);
    expect(alerts.followed, isEmpty);
    expect(at('episode-alerts.json').existsSync(), isFalse);
    expect(prefs.values['delays'], isEmpty);
    expect(prefs.values['seriesLangs'], isEmpty);
    // The device's own settings stay with the device.
    expect(prefs.values['appVolume'], 1.5);
    // And none of ana's is in the file ben's settings are saved to.
    expect(at('player.json').readAsStringSync(), isNot(contains('heat')));

    // Ben's own, then ana again.
    searches.add('alien');
    prefs.set({
      'delays': {'alien': -1.0},
    });
    parkAccountFiles(dir.path, from: 'ben', to: 'ana', prefs: prefs);
    for (final r in [searches.reload, memory.reload, views.reload, alerts.reload]) {
      r();
    }
    expect(searches.words, ['dune']);
    expect(memory.get<String>('hero'), 'random');
    expect(views.of(), ResultsView.list);
    expect(alerts.followed, {'severance'});
    expect(at('episode-alerts.json').existsSync(), isTrue);
    expect(prefs.values['delays'], {'heat': 0.5});
    expect((prefs.values['seriesLangs'] as Map)['severance'], {'subLang': 'fre'});
    // Ana's folder is emptied as she takes it back; ben's holds his.
    expect(Directory(accountFolder(dir.path, 'ana')).existsSync(), isFalse);
    expect(
      jsonDecode(File(p.join(accountFolder(dir.path, 'ben'), 'searches.json')).readAsStringSync()),
      ['alien'],
    );
  });

  test('the episodes told are each account’s own, in memory too, after a switch', () {
    at('episode-alerts.json').writeAsStringSync(
      jsonEncode({
        'since': 1000,
        'told': {'dark/2:5': 1000},
      }),
    );
    final told = NewEpisodeAlerts(at('episode-alerts.json'));
    expect(told.since, DateTime.fromMillisecondsSinceEpoch(1000));
    parkAccountFiles(dir.path, from: 'ana', to: 'ben');
    told.reload();
    expect(told.since, isNull);
    expect(told.told, isEmpty);
    parkAccountFiles(dir.path, from: 'ben', to: 'ana');
    told.reload();
    expect(told.since, DateTime.fromMillisecondsSinceEpoch(1000));
    expect(told.told, {'dark/2:5': 1000});
    // A file that couldn't be put aside is still the last account's: none of it is read.
    told.reload(empty: true);
    expect(told.since, isNull);
    expect(told.told, isEmpty);
  });

  test('an account with nothing parked starts with nothing; an old parked copy is replaced', () {
    at('searches.json').writeAsStringSync(jsonEncode(['first']));
    parkAccountFiles(dir.path, from: 'ana', to: 'ben');
    expect(at('searches.json').existsSync(), isFalse);
    // Ana's newer searches, written while ben had none, go over her older parked ones.
    at('searches.json').writeAsStringSync(jsonEncode(['second']));
    parkAccountFiles(dir.path, from: 'ana', to: 'cy');
    final parked = File(p.join(accountFolder(dir.path, 'ana'), 'searches.json'));
    expect(jsonDecode(parked.readAsStringSync()), ['second']);
    // The same account again changes nothing.
    parkAccountFiles(dir.path, from: 'cy', to: 'cy');
    expect(parked.existsSync(), isTrue);
  });

  test('a name that isn’t plain lower case gets a folder of its own, safe on any system', () {
    expect(p.basename(accountFolder(dir.path, 'ana_b-2')), 'ana_b-2');
    final upper = p.basename(accountFolder(dir.path, 'Ana'));
    final lower = p.basename(accountFolder(dir.path, 'ana'));
    expect(upper, isNot(lower.toLowerCase()));
    expect(upper.toLowerCase(), upper);
    expect(p.basename(accountFolder(dir.path, '../x')), matches(RegExp(r'^x-[0-9a-f]+$')));
  });
}
