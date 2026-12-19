// Search worked out ahead, a piece at a time (filters.dart's searchAhead), finds just what the
// search on the page finds, and so does "Did you mean" for a search that finds nothing.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/library.dart';

Title _title(int i, String name, {String type = 'movie'}) => Title(
  slug: 'title-$i',
  title: name,
  year: 1990 + i % 30,
  type: type,
  genres: const ['Drama'],
  runtime: 100,
  episodes: null,
  director: const ['Someone'],
  cast: const [],
  poster: null,
  rank: i,
  key: sortKey(name),
  fold: fold(name),
  credits: 'someone ${i % 7 == 0 ? 'nolan' : 'else'}',
);

void main() {
  const names = ['The Dark Knight', 'Bulbbul', 'Rocky II', 'Spider-Man', 'Heat', 'Interstellar'];
  List<Title> catalogue() => [
    for (var i = 0; i < 6000; i++)
      _title(i, '${names[i % names.length]} $i', type: i.isEven ? 'movie' : 'series'),
  ];

  test('the answer kept ahead is the one the page would find', () async {
    for (final q in ['dark knight', 'nolan', 'rocky 2', 'spiderman', 'bulbull', 'zzzz', '&']) {
      final rows = catalogue();
      final page = catalogue();
      final ahead = searchAhead(q, rows, 'movies');
      expect(ahead, isNotNull, reason: q);
      await ahead;
      // Taken from what was kept: the same list again, without working it out.
      final kept = search(q, rows);
      expect(identical(kept, search(q, rows)), isTrue);
      expect([for (final m in kept) m.slug], [for (final m in search(q, page)) m.slug], reason: q);
      // Worked out once: nothing left to do ahead.
      expect(searchAhead(q, rows, 'all'), isNull, reason: q);
    }
  });

  test('a newer search stops an older one; a short list is searched as before', () async {
    final rows = catalogue();
    final old = searchAhead('heat', rows, 'all');
    final newer = searchAhead('interstellar', rows, 'all');
    await Future.wait([old!, newer!]);
    expect(search('interstellar', rows), isNotEmpty);
    expect(searchAhead('heat', rows.take(100).toList(), 'all'), isNull);
  });

  test('did you mean, worked out ahead when nothing is found, is the same', () async {
    final rows = catalogue();
    await searchAhead('intersteller 4', rows, 'all');
    final meant = didYouMean('intersteller 4', rows);
    final fresh = catalogue();
    expect(meant, didYouMean('intersteller 4', fresh));
    expect(meant, isNotNull);
  });
}
