// What the new-episode notification says (lib/android/new_episodes.dart).
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/android/new_episodes.dart';
import 'package:watcher/android/watch_next.dart' show placeFrom;
import 'package:watcher/data/coming.dart';

FollowedEpisode _ep(String slug, int season, int number, [String? name]) => FollowedEpisode(
  slug: slug,
  season: season,
  number: number,
  name: name,
  aired: DateTime(2026, 12, 1),
);

void main() {
  String name(String slug) => {'dark': 'Dark', 'severance': 'Severance'}[slug] ?? slug;

  test('one episode names it and opens it in the player', () {
    final note = NewEpisodeAlerts.noteFor([_ep('dark', 2, 5, 'Lost and Found')], name);
    expect(note.title, 'New episode of Dark');
    expect(note.text, 'S2 E5: Lost and Found');
    expect(note.place, '/watch/dark?ep=2%3A5');
  });

  test('several of one series list them; of several series, name the series', () {
    final one = NewEpisodeAlerts.noteFor([_ep('dark', 2, 5), _ep('dark', 2, 6)], name);
    expect(one.title, '2 new episodes of Dark');
    expect(one.text, 'S2 E5, S2 E6');
    expect(one.place, '/watch/dark?ep=2%3A5');
    final many = NewEpisodeAlerts.noteFor([_ep('dark', 2, 5), _ep('severance', 1, 1)], name);
    expect(many.title, '2 new episodes');
    expect(many.text, 'Dark, Severance');
    expect(many.place, '/list');
  });

  test(
    'a notification may open My list (an older one, Coming soon, too), and nothing under it',
    () {
      expect(placeFrom('/list'), '/list');
      expect(placeFrom('/coming'), '/list');
      expect(placeFrom('/coming?x=1'), isNull);
      expect(placeFrom('/watch/dark?ep=2%3A5'), '/watch/dark?ep=2%3A5');
    },
  );
}
