// Watched marks, Continue watching and My list's order, which sync with the account; a poster's
// own options; and the rows-or-posters choice kept on this device.
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide Title;
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/browse/results_view.dart' show posterColumns;
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/view_choice.dart';
import 'package:watcher/home/poster_options.dart';
import 'package:watcher/shell/router.dart';

Title title(String slug, {String type = 'movie', int? episodes, String? trailer}) => Title(
  slug: slug,
  title: slug,
  year: 2001,
  type: type,
  genres: const [],
  runtime: 100,
  episodes: episodes,
  director: const [],
  cast: const [],
  poster: null,
  trailer: trailer,
);

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-mylist-'));
  tearDown(() => folder.deleteSync(recursive: true));
  Store store([String name = 'watcher.json']) => Store(File('${folder.path}/$name'));

  test('watched is kept, synced, and takes a title out of Continue watching', () {
    final s = store();
    s.saveProgress('heat', 1200, 6000);
    expect(s.continueWatching.single['slug'], 'heat');
    s.setWatched('heat', true);
    expect(s.watched('heat'), isTrue);
    expect(s.continueWatching, isEmpty);
    // Another device takes it in.
    final other = store('other.json')
      ..merge(jsonDecode(jsonEncode(s.toSync())) as Map<String, dynamic>);
    expect(other.watched('heat'), isTrue);
    s.setWatched('heat', false);
    expect(s.watched('heat'), isFalse);
    // A film played to its end is watched by itself.
    s.saveProgress('alien', 5900, 6000);
    expect(s.watched('alien'), isTrue);
    // An episode played to its end doesn't mark the whole series.
    s.saveProgress('dark/1:1', 3500, 3600);
    expect(s.watched('dark'), isFalse);
  });

  test('Remove from Continue watching, and Move to top', () {
    final s = store();
    s.saveProgress('dark/2:4', 300, 3600);
    s.forgetResume('dark');
    expect(s.continueWatching, isEmpty);
    for (final slug in ['a', 'b', 'c', 'd']) {
      s.toggleList(slug);
    }
    expect(s.list, ['d', 'c', 'b', 'a']);
    s.moveToTop(['b', 'a']);
    expect(s.list, ['b', 'a', 'd', 'c']);
  });

  test('a poster\'s options suit what it is, never more than five', () {
    final s = store();
    final router = AppRouter();
    List<String> labels(Title m, {bool inContinue = false, bool onHome = false}) => [
      for (final o in posterOptions(
        _context,
        m,
        router,
        inContinue: inContinue,
        onHome: onHome,
        given: s,
      ))
        o.label,
    ];
    // Out, with a source: Play, My list, Show on my Home, Details; Not for me only on Home's
    // shelves.
    expect(labels(title('heat', trailer: 'x')), [
      'Play',
      'Add to my list',
      'Show on my Home',
      'Details',
    ]);
    expect(labels(title('heat'), onHome: true), [
      'Play',
      'Add to my list',
      'Show on my Home',
      'Details',
      'Not for me',
    ]);
    // A series not started is chosen on its page.
    expect(labels(title('dark', type: 'series', episodes: 26), onHome: true), [
      'Details',
      'Add to my list',
      'Show on my Home',
      'Not for me',
    ]);
    // One started resumes where it was left; in Continue watching it can leave it.
    s.saveProgress('dark/2:4', 300, 3600);
    expect(labels(title('dark', type: 'series', episodes: 26)).first, 'Resume');
    expect(labels(title('dark', type: 'series', episodes: 26), inContinue: true), [
      'Resume',
      'Details',
      'Remove from Continue watching',
    ]);
    // A film in Continue watching can also be marked as watched.
    s.saveProgress('heat', 1200, 6000);
    expect(labels(title('heat'), inContinue: true), [
      'Resume',
      'Details',
      'Remove from Continue watching',
      'Mark as watched',
    ]);
    expect(playHrefOf(title('dark', type: 'series', episodes: 26), s), '/watch/dark?ep=2%3A4');
    // A folder opens, or goes on the list.
    expect(labels(title('franchise:mcu')), ['Open', 'Add to my list']);
    // Nothing changes until an option is picked; My list then changes.
    final mine = posterOptions(_context, title('alien'), router, given: s);
    expect(s.list, isEmpty);
    mine.firstWhere((o) => o.label == 'Add to my list').onPick();
    expect(s.list, ['alien']);
    final again = posterOptions(_context, title('alien'), router, given: s)[1];
    expect(again.label, 'Remove from my list');
    // A switch is read out as what it is, with its state.
    expect((again.toggle, again.on), ('My list', true));
    // Not for me takes it off Home.
    final off = posterOptions(_context, title('alien'), router, onHome: true, given: s).last;
    expect((off.label, off.removes), ('Not for me', true));
    off.onPick();
    expect(s.rating('alien'), -1);
  });

  test('rows or posters is kept per place on this device', () {
    final file = File('${folder.path}/views.json');
    final views = ViewChoice(file);
    expect(views.of('results'), ResultsView.posters);
    views.choose('mylist', ResultsView.posters);
    expect(ViewChoice(file).of('mylist'), ResultsView.posters);
    expect(ViewChoice(file).of('results'), ResultsView.posters);
    views.choose('results', ResultsView.list);
    expect(ViewChoice(file).of('results'), ResultsView.list);
    expect(<double>[360, 600, 900, 1440, 2560].map(posterColumns), [2, 3, 4, 6, 7]);
  });
}

// The options read only the store and the router here; the context is for a download's note.
final BuildContext _context = _Fake();

class _Fake implements BuildContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
