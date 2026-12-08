// Android TV's Continue watching row: what Watcher sends the TV from its own Continue watching,
// and the places a tap on the row may open. Also why Android stopped the downloads.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/android/host.dart';
import 'package:watcher/android/watch_next.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/data/store.dart';

data.Title title(String slug, String name, {String? backdrop, String? poster, int? year}) =>
    data.Title(
      slug: slug,
      title: name,
      year: year,
      type: 'movie',
      genres: const [],
      runtime: null,
      episodes: null,
      director: const [],
      cast: const [],
      poster: poster,
      backdrop: backdrop,
    );

void main() {
  test('Continue watching as the TV takes it, the latest first', () {
    final dir = Directory.systemTemp.createTempSync('watcher-next-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(File('${dir.path}/w.json'))
      ..progress = {
        'heat-1995': {'time': 600, 'duration': 6000, 'updated': 1000},
        'dark/1:3': {'time': 120.5, 'duration': 3000, 'updated': 3000},
        // The next episode, waiting at its start once the last was finished.
        'lost/2:1': {'time': 0, 'duration': 1, 'updated': 2000},
        // Finished: not on the row.
        'up-2009': {'time': 0, 'duration': 0, 'updated': 4000},
        // Not in the catalogue (any more): left out.
        'gone-2001': {'time': 300, 'duration': 6000, 'updated': 5000},
      };
    final titles = {
      'heat-1995': title('heat-1995', 'Heat', backdrop: 'b.jpg', year: 1995),
      'dark': title('dark', 'Dark', poster: 'p'),
      'lost': title('lost', 'Lost', poster: '/own/lost'),
      'up-2009': title('up-2009', 'Up'),
    };
    final entries = watchNextEntries(store.continueWatching, (slug) => titles[slug]);
    expect(entries.map((e) => e['key']), ['dark/1:3', 'lost/2:1', 'heat-1995']);
    final dark = entries[0];
    expect(dark['title'], 'Dark');
    expect(dark['season'], '1');
    expect(dark['episode'], '3');
    expect(dark['position'], 120500);
    expect(dark['duration'], 3000000);
    expect(dark['next'], false);
    expect(dark['wide'], false);
    expect(dark['picture'], data.posterUrl('p', 342));
    expect(placeFrom(dark['place']), dark['place']);
    expect(Uri.parse(dark['place']! as String).queryParameters['ep'], '1:3');
    final lost = entries[1];
    expect(lost['next'], true);
    expect(lost.containsKey('position'), isFalse);
    // A poster Watcher's service holds itself isn't one the TV can fetch.
    expect(lost.containsKey('picture'), isFalse);
    final heat = entries[2];
    expect(heat['wide'], true);
    expect(heat['picture'], data.imageUrl('b.jpg', 780));
    expect(heat['year'], 1995);
    expect(heat['place'], '/watch/heat-1995');
    expect(heat.containsKey('season'), isFalse);
    expect(watchNextEntries(store.continueWatching, (slug) => titles[slug], most: 1), hasLength(1));
  });

  test('a tap opens only a player or a title page of Watcher’s own', () {
    expect(placeFrom('/watch/heat-1995'), '/watch/heat-1995');
    expect(Uri.parse(placeFrom('/watch/dark?ep=1:3')!).queryParameters, {'ep': '1:3'});
    expect(placeFrom('/title/dark'), '/title/dark');
    for (final bad in [
      null,
      42,
      '',
      '/settings',
      '/watch/',
      '/watch/../settings',
      '/watch/dark?ep=1',
      '/watch/dark?ep=1:3&pick=x',
      '/title/dark?ep=1:3',
      'https://example.com/watch/dark',
      '//example.com/watch/dark',
      '/watch/Dark',
      '/watch/dark#x',
      '/all',
      '/all?q=',
      '/all?q=dark&genre=x',
    ]) {
      expect(placeFrom(bad), isNull, reason: '$bad');
    }
  });

  test('a search from the system opens Watcher’s own search', () {
    expect(Uri.parse(placeFrom('/all?q=the%20dark%20knight')!).queryParameters, {
      'q': 'the dark knight',
    });
  });

  test('My list as the TV’s own row takes it, in its order, with posters', () {
    final known = {
      'heat-1995': title('heat-1995', 'Heat', poster: 'heat', year: 1995),
      'dark': title('dark', 'Dark', poster: '/own'),
    };
    final entries = myListEntries(['dark', 'franchise:x', 'gone', 'heat-1995'], (s) => known[s]);
    expect(entries.map((e) => e['key']), ['dark', 'heat-1995']);
    expect(entries.first['picture'], isNull, reason: 'only pictures the TV can fetch');
    expect(entries.last['picture'], data.posterUrl('heat', 342));
    expect(entries.last['place'], '/title/heat-1995');
    expect(entries.last['year'], 1995);
  });

  test('why Android stopped the downloads', () {
    expect(AndroidHost.heldReason('user'), contains('running apps'));
    expect(AndroidHost.heldReason('1731400000000'), contains('six hours'));
  });

  test('a "New from <person>" tap opens the person; an invite link waits for Join', () {
    expect(placeFrom('/person/tom%20hanks'), '/person/tom%20hanks');
    expect(placeFrom('/person/${Uri.encodeComponent('zoë')}'), '/person/zo%C3%AB');
    for (final bad in [
      '/person/',
      '/person/a/b',
      '/person/a%2Fb',
      '/person/a?x=1',
      '/person/%E0%A4',
      '/person/${'x' * 201}',
    ]) {
      expect(placeFrom(bad), isNull, reason: bad);
    }
    expect(placeFrom('watcher://invite/K7QM-2HXP-9RTA-W4NC'), '/invite/K7QM2HXP9RTAW4NC');
    expect(placeFrom('watcher://invite/k7qm2hxp9rtaw4nc/'), '/invite/K7QM2HXP9RTAW4NC');
  });
}
