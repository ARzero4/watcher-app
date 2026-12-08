// Directors and cast from the catalogue's persons and credits (data/people.dart), and what's
// built on them: sorts, the people filter, following someone, Home's directors shelf. A catalogue
// without them (format 2's people table included) hides it all.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show ZstdEncoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/android/new_people.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/catalogue_file.dart' show applyPatch;
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/people.dart';
import 'package:watcher/data/people_follow.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/title/more_info.dart';

void main() {
  late Directory dir;
  final open = <Catalogue>[];

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-people-'));
  tearDown(() {
    for (final c in open) {
      if (!c.closed) c.close();
    }
    open.clear();
    peopleSource = null;
    dir.deleteSync(recursive: true);
  });

  // (slug, title, year, series, credit)
  const films = [
    ('inception-2010', 'Inception', 2010, false, 'Christopher Nolan'),
    ('tenet-2020', 'Tenet', 2020, false, 'Christopher Nolan'),
    ('dunkirk-2017', 'Dunkirk', 2017, false, 'Christopher Nolan'),
    ('memento-2000', 'Memento', 2000, false, 'Christopher Nolan'),
    ('volver-2006', 'Volver', 2006, false, 'Pedro Almodóvar'),
    ('vicky-cristina-barcelona-2008', 'Vicky Cristina Barcelona', 2008, false, 'Woody Allen'),
    ('true-detective-2014', 'True Detective', 2014, true, 'Matthew McConaughey|Woody Harrelson'),
  ];

  // (fold, name, role, ord, slug, part)
  const credits = [
    ('christopher nolan', 'Christopher Nolan', 'director', 0, 'inception-2010', null),
    ('christopher nolan', 'Christopher Nolan', 'writer', 0, 'inception-2010', null),
    ('leonardo dicaprio', 'Leonardo DiCaprio', 'cast', 0, 'inception-2010', 'Cobb'),
    ('michael caine', 'Michael Caine', 'cast', 1, 'inception-2010', 'Miles'),
    ('christopher nolan', 'Christopher Nolan', 'director', 0, 'tenet-2020', null),
    ('john david washington', 'John David Washington', 'cast', 0, 'tenet-2020', null),
    ('michael caine', 'Michael Caine', 'cast', 5, 'tenet-2020', 'Crosby'),
    ('christopher nolan', 'Christopher Nolan', 'director', 0, 'dunkirk-2017', null),
    ('fionn whitehead', 'Fionn Whitehead', 'cast', 0, 'dunkirk-2017', null),
    ('christopher nolan', 'Christopher Nolan', 'director', 0, 'memento-2000', null),
    ('guy pearce', 'Guy Pearce', 'cast', 0, 'memento-2000', null),
    ('pedro almodovar', 'Pedro Almodóvar', 'director', 0, 'volver-2006', null),
    ('penelope cruz', 'Penélope Cruz', 'cast', 0, 'volver-2006', 'Raimunda'),
    ('woody allen', 'Woody Allen', 'director', 0, 'vicky-cristina-barcelona-2008', null),
    ('penelope cruz', 'Penélope Cruz', 'cast', 0, 'vicky-cristina-barcelona-2008', null),
    ('nic pizzolatto', 'Nic Pizzolatto', 'creator', 0, 'true-detective-2014', null),
    ('matthew mcconaughey', 'Matthew McConaughey', 'cast', 0, 'true-detective-2014', null),
    ('woody harrelson', 'Woody Harrelson', 'cast', 1, 'true-detective-2014', null),
  ];

  // A catalogue of [films], with [credits] (and [more]) as tool/build-db.mjs's format 3 keeps
  // them, or format 2's people table ([format2]), or no people at all.
  String build({
    bool withPeople = true,
    bool format2 = false,
    List<(String, String, String, int, String, String?)>? more,
  }) {
    final path = '${dir.path}/watcher-${DateTime.now().microsecondsSinceEpoch}.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
      ..execute('''INSERT INTO pages VALUES ('genres', '["Drama"]')''')
      ..execute('CREATE TABLE ranks (region TEXT PRIMARY KEY, positions TEXT NOT NULL)')
      ..execute(
        'CREATE TABLE titles (at INTEGER PRIMARY KEY, slug TEXT NOT NULL, title TEXT NOT NULL, '
        'year INTEGER, type INTEGER, genres TEXT, runtime INTEGER, episodes INTEGER, '
        'credit TEXT, countries TEXT, programme TEXT, play INTEGER, poster TEXT, id INTEGER)',
      )
      ..execute('CREATE UNIQUE INDEX titles_id ON titles (id, slug)')
      ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT NOT NULL)');
    final all = [...credits, ...?more];
    final titleIds = lastingIds([for (final f in films) f.$1]);
    final add = db.prepare("INSERT INTO titles VALUES (?,?,?,?,?,'[0]',120,?,?,'US','',0,NULL,?)");
    for (final (i, f) in films.indexed) {
      add.execute([i, f.$1, f.$2, f.$3, f.$4 ? 1 : 0, f.$4 ? 16 : null, f.$5, titleIds[f.$1]]);
    }
    add.close();
    if (withPeople && format2) {
      db.execute(
        'CREATE TABLE people (fold TEXT, name TEXT, role TEXT, ord INTEGER, slug TEXT, part TEXT)',
      );
      final put = db.prepare('INSERT INTO people VALUES (?,?,?,?,?,?)');
      for (final c in all) {
        put.execute([c.$1, c.$2, c.$3, c.$4, c.$5, c.$6]);
      }
      put.close();
    } else if (withPeople) {
      db
        ..execute('CREATE TABLE persons (id INTEGER PRIMARY KEY, name TEXT NOT NULL, fold TEXT)')
        ..execute(
          'CREATE TABLE credits (title INTEGER NOT NULL, role INTEGER NOT NULL, '
          'ord INTEGER NOT NULL, person INTEGER NOT NULL, part TEXT, '
          'PRIMARY KEY (title, role, ord)) WITHOUT ROWID',
        )
        ..execute('CREATE INDEX credits_person ON credits (person)');
      final names = <String, String>{for (final c in all) c.$1: c.$2};
      final personIds = lastingIds(names.keys);
      final person = db.prepare('INSERT INTO persons VALUES (?,?,?)');
      for (final MapEntry(key: fold, value: name) in names.entries) {
        // The fold only where it isn't the name in lower case, as the build keeps it.
        final lower = name.replaceAllMapped(RegExp('[A-Z]'), (m) => m[0]!.toLowerCase());
        person.execute([personIds[fold], name, fold == lower ? null : fold]);
      }
      person.close();
      final put = db.prepare('INSERT INTO credits VALUES (?,?,?,?,?)');
      for (final c in all) {
        put.execute([titleIds[c.$5], roles.indexOf(c.$3), c.$4, personIds[c.$1], c.$6]);
      }
      put.close();
    }
    db.close();
    return path;
  }

  // The catalogue at [path] in use; its database is where people are read from.
  Database use(String path) {
    final c = Catalogue(path);
    open.add(c);
    peopleSource = () => c.db;
    return c.db;
  }

  test('lasting ids start where the build starts them', () {
    // As tool/build-db.mjs's idStart gives them.
    expect(idStart(''), 1883654);
    expect(idStart('christopher nolan'), 1240069);
    expect(idStart('penelope cruz'), 1605618);
    expect(idStart('inception-2010'), 2419593);
    expect(idStart('李安'), 13045);
    expect(idStart('ø'), 1954143);
    // Taken ones move along to the next free one, and are still found there.
    final ids = lastingIds(['a', 'b', 'c'], start: (_) => 7);
    expect(ids.values, unorderedEquals([7, 8, 9]));
  });

  test('a format 2 catalogue\'s people table isn\'t read', () {
    expect(People.of(use(build(format2: true))).present, isFalse);
    expect(people, isNull);
  });

  test('names fold as the table folds them, and file under the surname', () {
    expect(foldName('  Penélope   Cruz '), 'penelope cruz');
    expect(foldName('Robert Downey Jr.'), 'robert downey jr');
    expect(foldName("Lupita Nyong'o"), 'lupita nyongo');
    expect(surnameKey('Christopher Nolan'), 'nolan christopher nolan');
    expect(surnameKey('Robert Downey Jr.'), 'downey robert downey');
    expect(surnameKey('Zendaya'), 'zendaya zendaya');
  });

  test('a person\'s titles and a title\'s people, in role and billing order', () {
    final p = People.of(use(build()));
    expect(p.present, isTrue);
    expect(p.creditsOf('inception-2010').map((c) => '${c.role}:${c.name}:${c.part ?? ''}'), [
      'director:Christopher Nolan:',
      'writer:Christopher Nolan:',
      'cast:Leonardo DiCaprio:Cobb',
      'cast:Michael Caine:Miles',
    ]);
    expect(p.slugsOf('christopher nolan'), hasLength(4));
    expect(p.slugsOf('christopher nolan', role: 'writer'), {'inception-2010'});
    expect(p.nameOf('penelope cruz'), 'Penélope Cruz');
    expect(p.nameOf('nobody'), isNull);
    expect(p.slugsFor(['christopher nolan', 'michael caine']), {'inception-2010', 'tenet-2020'});
    expect(p.slugsFor(['guy pearce', 'fionn whitehead'], any: true), {
      'memento-2000',
      'dunkirk-2017',
    });
    // Read away from the screen in the app; here at once.
    p.readFirstsNow();
    expect(p.directors!['tenet-2020'], 'Christopher Nolan');
    expect(p.leads!['inception-2010'], 'Leonardo DiCaprio');
  });

  test(
    'the firsts for the sorts are read away from the screen, then the lists sorted again',
    () async {
      final p = People.of(use(build()));
      expect(p.directors, isNull);
      final ticked = creditSearches.value;
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return creditSearches.value == ticked;
      });
      expect(p.directors!['tenet-2020'], 'Christopher Nolan');
      expect(p.leads!['inception-2010'], 'Leonardo DiCaprio');
    },
  );

  test('search finds people by any word of the name, most titles first', () async {
    final path = build();
    final p = People.of(use(path));
    expect(p.find('nolan').map((h) => (h.name, h.titles)), [('Christopher Nolan', 4)]);
    expect(p.find('chris nol').single.fold, 'christopher nolan');
    expect(p.find('penelope').single.name, 'Penélope Cruz');
    expect(p.find('Pénélope Cr').single.titles, 2);
    expect(p.find('woody').map((h) => h.fold), ['woody allen', 'woody harrelson']);
    expect(p.find('no'), isEmpty, reason: 'too short');
    expect(p.find('olan'), isEmpty, reason: 'only from a word\'s start');
    expect((await People.findAway(path, 'caine')).single.titles, 2);
    expect(await People.findAway(build(withPeople: false), 'caine'), isEmpty);
  });

  test('a catalogue without the people table hides it all', () {
    final path = build(withPeople: false);
    expect(People.of(use(path)).present, isFalse);
    expect(people, isNull);
    final rows = Catalogue.readAll(path);
    final view = browse(
      'movies',
      {'people': 'christopher nolan'},
      Store(File('${dir.path}/s.json')),
      rows,
      1,
    );
    expect(view.results, hasLength(6), reason: 'the choice is ignored');
    expect(sortsFor('movies', readFilters(const {})).map((s) => s.value), isNot(contains('lead')));
  });

  test('the people filter keeps titles with all of them or any, shown as chips', () {
    final path = build();
    use(path);
    final rows = Catalogue.readAll(path);
    final store = Store(File('${dir.path}/s.json'));
    List<String> shown(Map<String, String> params) =>
        browse('all', params, store, rows, 2).results.map((m) => m.slug).toList()..sort();
    expect(shown({'people': 'christopher nolan,michael caine'}), ['inception-2010', 'tenet-2020']);
    expect(shown({'people': 'guy pearce,fionn whitehead', 'peoplemode': 'any'}), [
      'dunkirk-2017',
      'memento-2000',
    ]);
    final view = browse('all', {'people': 'penelope cruz'}, store, rows, 2);
    expect(view.chosen, 1);
    final chip = choicesOf(view).single;
    expect((chip.key, chip.label), ('people', 'Penélope Cruz'));
    expect(without(view.state, chip)['people'], isEmpty);
    // The address keeps it, and Clear all clears it.
    expect(writeFilters(const {}, view.state, defaultSort), {'people': 'penelope cruz'});
    expect(writeFilters(const {'people': 'x'}, noFilters(), defaultSort), isEmpty);
  });

  test('sorts by director and by lead actor go by surname, nobody known last', () {
    final path = build();
    // The firsts are read away from the screen in the app; here at once.
    People.of(use(path)).readFirstsNow();
    final rows = Catalogue.readAll(path);
    final store = Store(File('${dir.path}/s.json'));
    final sorts = sortsFor('movies', readFilters(const {})).map((s) => s.value);
    expect(sorts, containsAll(['director', 'lead']));
    expect(
      sortsFor('series', readFilters(const {})).map((s) => s.value),
      isNot(contains('director')),
    );
    final byDirector = browse('movies', {'sort': 'director'}, store, rows, 3).results;
    // Allen, Almodóvar, then Nolan's in the order they came out.
    expect(byDirector.map((m) => m.slug), [
      'vicky-cristina-barcelona-2008',
      'volver-2006',
      'memento-2000',
      'inception-2010',
      'dunkirk-2017',
      'tenet-2020',
    ]);
    final byLead = browse('all', {'sort': 'lead'}, store, rows, 3).results.map((m) => m.slug);
    // Cruz (twice), DiCaprio, McConaughey (a series' lead), Pearce, Washington, Whitehead.
    expect(byLead, [
      'volver-2006',
      'vicky-cristina-barcelona-2008',
      'inception-2010',
      'true-detective-2014',
      'memento-2000',
      'tenet-2020',
      'dunkirk-2017',
    ]);
  });

  test('From directors you like: other films of the directors of what was liked or finished', () {
    final path = build();
    final p = People.of(use(path));
    final rows = {for (final m in Catalogue.readAll(path)) m.slug: m};
    final store = Store(File('${dir.path}/s.json'));
    expect(fromDirectorsYouLike(store, rows, p), isEmpty);
    store.setRating('inception-2010', 1);
    final liked = fromDirectorsYouLike(store, rows, p).map((m) => m.slug).toSet();
    expect(liked, {'tenet-2020', 'dunkirk-2017', 'memento-2000'});
    store.setRating('tenet-2020', -1);
    expect(fromDirectorsYouLike(store, rows, p).map((m) => m.slug), isNot(contains('tenet-2020')));
  });

  test('following someone shows their new titles once, and tells them once', () {
    final before = People.of(use(build()));
    final followed = FollowedPeople(File('${dir.path}/followed.json'));
    followed.follow('michael caine', 'Michael Caine', before.slugsOf('michael caine'));
    expect(followed.fresh(before), isEmpty);
    // A newer catalogue has another of his.
    final after = People.of(
      use(build(more: [('michael caine', 'Michael Caine', 'cast', 1, 'memento-2000', null)])),
    );
    expect(followed.fresh(after).single.slugs, ['memento-2000']);
    // Kept on the device.
    final again = FollowedPeople(File('${dir.path}/followed.json'));
    expect(again.follows('michael caine'), isTrue);
    final told = again.untold(after);
    expect(told.single.slugs, ['memento-2000']);
    expect(again.untold(after), isEmpty, reason: 'told once');
    expect(again.fresh(after), hasLength(1), reason: 'still new in Coming soon');
    again.looked(after);
    expect(again.fresh(after), isEmpty);
    again.unfollow('michael caine');
    expect(FollowedPeople(File('${dir.path}/followed.json')).any, isFalse);
  });

  test('a notification names the person and the titles', () {
    String name(String slug) => {'a': 'Alpha', 'b': 'Beta'}[slug] ?? slug;
    final one = NewPeopleAlerts.noteFor([
      (fold: 'x y', name: 'X Y', slugs: ['a']),
    ], name);
    expect(one, (title: 'New from X Y', text: 'Alpha', place: '/title/a'));
    final two = NewPeopleAlerts.noteFor([
      (fold: 'x y', name: 'X Y', slugs: ['a', 'b']),
    ], name);
    expect(two, (title: '2 new from X Y', text: 'Alpha, Beta', place: '/person/x%20y'));
    final many = NewPeopleAlerts.noteFor([
      (fold: 'x', name: 'X', slugs: ['a']),
      (fold: 'z', name: 'Z', slugs: ['b']),
    ], name);
    expect(many.title, '2 new from people you follow');
    expect(many.place, '');
  });

  test('a search finds titles through anyone credited, after those found by name', () async {
    final path = build();
    use(path);
    final rows = Catalogue.readAll(path);
    final store = Store(File('${dir.path}/s.json'));
    var version = 10;
    Future<List<String>> results(String q) async {
      browse('all', {'q': q}, store, rows, version++);
      // The people are read away from the screen; the list is asked for again once they're in.
      await Future.doWhile(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return creditHits(q) == null;
      });
      return browse('all', {'q': q}, store, rows, version++).results.map((m) => m.slug).toList();
    }

    expect(await results('caine'), unorderedEquals(['inception-2010', 'tenet-2020']));
    expect(creditedWhy['tenet-2020'], 'with Michael Caine');
    // The search's own list carries why each came up; nothing else's rows say it.
    expect(browse('all', {'q': 'caine'}, store, rows, version++).why, {
      'inception-2010': 'with Michael Caine',
      'tenet-2020': 'with Michael Caine',
    });
    // A name's words must all be one person's: Michael Caine and Christopher Nolan are both in
    // Inception and Tenet, but nobody is "michael nolan".
    expect(await results('michael nolan'), isEmpty);
    expect(await results('christopher nolan'), hasLength(4));
    // Typed without accents, and part of a name.
    expect(
      await results('penel'),
      unorderedEquals(['volver-2006', 'vicky-cristina-barcelona-2008']),
    );
    expect(creditedWhy['volver-2006'], 'with Penélope Cruz');
    // A name and a title together.
    expect(await results('nolan memento'), ['memento-2000']);
    // A writer is found as one.
    expect(await results('pizzolatto'), ['true-detective-2014']);
    expect(creditedWhy['true-detective-2014'], 'created by Nic Pizzolatto');
    // Titles found by name come first.
    final both = await results('dunkirk whitehead');
    expect(both, ['dunkirk-2017']);
    expect(await results(''), hasLength(films.length));
    expect(creditedWhy, isEmpty);
  });

  test('More info reads what the details have, and leaves out what they don\'t', () {
    data(Map<String, dynamic>? record) => Title(
      slug: 'x',
      title: 'Lagaan',
      year: 2001,
      type: 'movie',
      genres: const [],
      runtime: 224,
      episodes: null,
      director: const [],
      cast: const [],
      poster: null,
      language: 'hi',
      record: record,
    );
    expect(moreFacts(data(null)), isEmpty);
    final facts = moreFacts(
      data({
        'original': 'लगान',
        'spoken': ['hi', 'en'],
        'companies': [
          {'name': 'Aamir Khan Productions'},
        ],
        'releases': {'US': '2001-05-08', 'IN': '2001-06-15'},
        'certificates': {'IN': 'U', 'US': 'PG'},
        'budget': 6000000,
        'revenue': 1250000000,
        'keywords': ['cricket', 'colonialism'],
      }),
    );
    expect(facts, [
      ('Original title', 'लगान'),
      ('Spoken languages', 'Hindi, English'),
      ('Made by', 'Aamir Khan Productions'),
      ('Released', '15 June 2001 in India'),
      ('Budget', r'$6 million'),
      ('Box office', r'$1.3 billion'),
    ]);
    // The language and certificate are among the page's own facts.
    expect(
      certificateOf(
        data({
          'certificates': {'IN': 'U', 'US': 'PG'},
        }),
      ),
      'U in India',
    );
    expect(certificateOf(data({'certification': 'R'})), 'R');
    expect(certificateOf(data(null)), isNull);
    expect(
      keywordsOf(
        data({
          'keywords': ['cricket', 'colonialism'],
        }),
      ),
      ['cricket', 'colonialism'],
    );
    expect(money(950), r'$950');
  });

  test('a daily patch changes credits and persons like any other table', () async {
    final path = build();
    File('$path.copy').writeAsBytesSync(File(path).readAsBytesSync());
    final copy = sqlite3.open('$path.copy')
      ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
      ..execute("INSERT INTO meta VALUES ('version', 'v1')");
    int idOf(String sql, String key) => copy.select(sql, [key]).first.values.first as int;
    final memento = idOf('SELECT id FROM titles WHERE slug = ?', 'memento-2000');
    final caine = idOf("SELECT id FROM persons WHERE name = ?", 'Michael Caine');
    final pearce = idOf("SELECT id FROM persons WHERE name = ?", 'Guy Pearce');
    copy.close();
    final lines = [
      {'from': 'v1', 'to': 'v2'},
      {
        't': 'credits',
        'key': ['title', 'role', 'ord'],
        'delete': [
          [memento, 3, 0],
        ],
      },
      {
        't': 'credits',
        'columns': ['title', 'role', 'ord', 'person', 'part'],
        'rows': [
          [memento, 3, 0, caine, 'Teddy'],
        ],
      },
      {
        't': 'persons',
        'key': ['id'],
        'delete': [
          [pearce],
        ],
      },
      {
        't': 'persons',
        'columns': ['id', 'name', 'fold'],
        'rows': [
          [caine, 'Sir Michael Caine', 'michael caine'],
        ],
      },
      {
        't': 'meta',
        'columns': ['key', 'value'],
        'rows': [
          ['version', 'v2'],
        ],
      },
      {'end': true, 'lines': 7},
    ];
    // zstd, as format 3's patches come.
    final patch = File('${dir.path}/people.patch.zst')
      ..writeAsBytesSync(ZstdEncoder().encodeBytes(utf8.encode(lines.map(jsonEncode).join('\n'))));
    await applyPatch('$path.copy', patch.path, from: 'v1', to: 'v2');
    final p = People.of(use('$path.copy'));
    expect(p.slugsOf('guy pearce'), isEmpty);
    expect(p.creditsOf('memento-2000').map((c) => '${c.name}:${c.part}'), [
      'Christopher Nolan:null',
      'Sir Michael Caine:Teddy',
    ]);
    expect(p.nameOf('michael caine'), 'Sir Michael Caine');
    expect(p.slugsOf('michael caine'), {'inception-2010', 'tenet-2020', 'memento-2000'});
  });
}

// Lasting ids for [keys], as tool/build-db.mjs's stableIds gives them: each where it starts
// (idStart), or the next free one, the keys taken in order.
Map<String, int> lastingIds(Iterable<String> keys, {int Function(String)? start}) {
  final taken = <int>{};
  return {
    for (final key in keys.toSet().toList()..sort())
      key: () {
        var id = (start ?? idStart)(key);
        while (!taken.add(id)) {
          id++;
        }
        return id;
      }(),
  };
}
