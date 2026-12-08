// New titles of the people someone follows, told in a notification on an Android phone or
// tablet, as new episodes are (new_episodes.dart, whose notification this shares). Each title is
// told once (people_follow.dart keeps what was told).
import 'package:flutter/foundation.dart';

import '../data/catalogue.dart';
import '../data/people.dart';
import '../data/people_follow.dart';
import 'new_episodes.dart' show EpisodeNote;

class NewPeopleAlerts {
  NewPeopleAlerts(this.followed);

  final FollowedPeople followed;

  // The notification for titles not told yet, or null; what's returned counts as told.
  EpisodeNote? look(Catalogue catalogue) {
    if (!followed.any) return null;
    final p = people;
    if (p == null) return null;
    final fresh = followed.untold(p);
    if (fresh.isEmpty) return null;
    return noteFor(fresh, (slug) {
      try {
        return catalogue.title(slug)?.title ?? slug;
      } on Object {
        return slug;
      }
    });
  }

  @visibleForTesting
  static EpisodeNote noteFor(List<NewFromPerson> fresh, String Function(String slug) name) {
    final slugs = [for (final f in fresh) ...f.slugs];
    final place = slugs.length == 1
        ? '/title/${slugs.single}'
        : fresh.length == 1
        ? '/person/${Uri.encodeComponent(fresh.single.fold)}'
        : '';
    if (fresh.length == 1) {
      final f = fresh.single;
      return (
        title: slugs.length == 1 ? 'New from ${f.name}' : '${slugs.length} new from ${f.name}',
        text: slugs.map(name).join(', '),
        place: place,
      );
    }
    return (
      title: '${slugs.length} new from people you follow',
      text: fresh.map((f) => f.name).join(', '),
      place: place,
    );
  }
}
