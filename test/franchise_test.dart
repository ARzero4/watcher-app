// Franchise folders from the catalogue, and catalogues built before them.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/store.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-franchise-'));
  tearDown(() => dir.deleteSync(recursive: true));

  // The two folders as a catalogue from before folders had their own art writes them.
  const plain = [
    {
      'id': 'marvel-cinematic-universe',
      'name': 'Marvel Cinematic Universe',
      'films': [0, 1],
    },
    {
      'id': 'yrf-spy-universe',
      'name': 'YRF Spy Universe',
      'films': [3, 2],
    },
  ];

  String build({bool folders = true, List<Map<String, Object?>> page = plain}) {
    final path = '${dir.path}/watcher.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Action"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT)',
      );
    final add = db.prepare('INSERT INTO titles VALUES (?,?,?,?,0,?,120,NULL,?,?,?,0,?)');
    final films = [
      ('iron-man-2008', 'Iron Man', 2008, 'Jon Favreau', 'US', 'im'),
      ('avengers-endgame-2019', 'Avengers: Endgame', 2019, 'Russo', 'US', 'ae'),
      ('pathaan-2023', 'Pathaan', 2023, 'Siddharth Anand', 'IN', 'pa'),
      ('war-2019', 'War', 2019, 'Siddharth Anand', 'IN', 'wa'),
    ];
    for (final (i, f) in films.indexed) {
      add.execute([i, f.$1, f.$2, f.$3, '[0]', f.$4, f.$5, '', f.$6]);
    }
    add.close();
    // India knows the spy films best; the United States the Marvel ones.
    db.execute("INSERT INTO ranks VALUES ('IN', '[2, 3, 1, 0]')");
    db.execute("INSERT INTO ranks VALUES ('US', '[1, 0, 3, 2]')");
    if (folders) {
      db.execute('INSERT INTO pages VALUES (?, ?)', ['franchises', jsonEncode(page)]);
    }
    db.close();
    return path;
  }

  test('folders come most popular in the country first, each with its best film\'s poster', () {
    final catalogue = Catalogue(build());
    final india = catalogue.folderCards('IN');
    expect(india.map((m) => m.title), ['YRF Spy Universe', 'Marvel Cinematic Universe']);
    expect(india.first.poster, 'pa');
    expect(india.first.shortCredit, '2 films');
    expect(india.first.folder, isTrue);
    expect(hrefOf(india.first), '/franchise/yrf-spy-universe');
    final us = catalogue.folderCards('US');
    expect(us.first.title, 'Marvel Cinematic Universe');
    expect(us.first.poster, 'ae');
    // A folder's own page lists its films in release order.
    final spy = catalogue.franchise('yrf-spy-universe')!;
    expect(catalogue.titlesAt(spy.films).map((m) => m.title), ['War', 'Pathaan']);
    // My list's folders keep the order they were saved in.
    expect(
      catalogue
          .folderCards('IN', only: ['marvel-cinematic-universe', 'gone', 'yrf-spy-universe'])
          .map((m) => m.slug),
      ['franchise:marvel-cinematic-universe', 'franchise:yrf-spy-universe'],
    );
    catalogue.close();
  });

  test('a folder with its own poster wears it; its backdrop and overview come along', () {
    final catalogue = Catalogue(
      build(
        page: [
          {
            ...plain[0],
            'poster': 'mcuPosterAbc123.jpg',
            'backdrop': 'mcuBackdropAbc123.jpg',
            'overview': '  Heroes, assembled.  ',
          },
          plain[1],
        ],
      ),
    );
    final us = catalogue.folderCards('US');
    expect(us.map((m) => m.title), ['Marvel Cinematic Universe', 'YRF Spy Universe']);
    // Without ".jpg", as a title row's poster is; the other folder keeps its best film's.
    expect(us.first.poster, 'mcuPosterAbc123');
    expect(us.last.poster, 'wa');
    expect(
      catalogue.folderCards('IN', only: ['marvel-cinematic-universe']).single.poster,
      'mcuPosterAbc123',
    );
    final mcu = catalogue.franchise('marvel-cinematic-universe')!;
    expect(mcu.backdrop, 'mcuBackdropAbc123.jpg');
    expect(mcu.overview, 'Heroes, assembled.');
    final spy = catalogue.franchise('yrf-spy-universe')!;
    expect([spy.poster, spy.backdrop, spy.overview], [null, null, null]);
    // Both are asked of TMDB's address, which the picture loader turns into Watcher's own picture
    // service's (/v1/picture/w<size>/<name>): the device never asks TMDB itself.
    final tmdb = RegExp(r'^https://image\.tmdb\.org/t/p/(w\d+)/([A-Za-z0-9]{10,40}\.(?:jpg|png))$');
    expect(posterUrl(us.first.poster!, 342), 'https://image.tmdb.org/t/p/w342/mcuPosterAbc123.jpg');
    expect(tmdb.hasMatch(posterUrl(us.first.poster!, 342)), isTrue);
    expect(tmdb.hasMatch(imageUrl(mcu.backdrop!, 1280)), isTrue);
    catalogue.close();
  });

  test('art that is not a plain TMDB picture name is left out, for the fallback', () {
    final catalogue = Catalogue(
      build(
        page: [
          {
            ...plain[0],
            'poster': 'https://example.com/mcuPosterAbc123.jpg',
            'backdrop': '/mcuBackdropAbc123.jpg',
            'overview': '   ',
          },
          {...plain[1], 'poster': 'spyPosterAbc123.webp', 'backdrop': 42, 'overview': null},
        ],
      ),
    );
    final us = catalogue.folderCards('US');
    expect(us.map((m) => m.poster), ['ae', 'wa']);
    for (final f in catalogue.franchises()) {
      expect([f.poster, f.backdrop, f.overview], [null, null, null]);
    }
    catalogue.close();
  });

  test('a catalogue from before the folders has none', () {
    final catalogue = Catalogue(build(folders: false));
    expect(catalogue.franchises(), isEmpty);
    expect(catalogue.folderCards('IN'), isEmpty);
    expect(catalogue.franchise('yrf-spy-universe'), isNull);
    catalogue.close();
  });

  test('a saved folder stays in My list apart from titles, through the account copy', () {
    final folder = Directory.systemTemp.createTempSync('watcher-store-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = Store(File('${folder.path}/watcher.json'))
      ..toggleList('pathaan-2023')
      ..toggleList('franchise:yrf-spy-universe');
    final other = Store(File('${folder.path}/other.json'))
      ..merge(jsonDecode(jsonEncode(store.toSync())) as Map<String, dynamic>);
    expect(other.list, containsAll(['pathaan-2023', 'franchise:yrf-spy-universe']));
    expect(
      hrefOf(
        Title(
          slug: 'pathaan-2023',
          title: 'Pathaan',
          year: 2023,
          type: 'movie',
          genres: const [],
          runtime: null,
          episodes: null,
          director: const [],
          cast: const [],
          poster: null,
        ),
      ),
      '/title/pathaan-2023',
    );
  });
}
