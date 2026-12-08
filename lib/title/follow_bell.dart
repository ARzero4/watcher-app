// The bell on a series' page: whether its new episodes are told (in Coming soon, by the dot on
// My list and, on a phone, in a notification). Lit while the series is followed, by My list, a
// recent episode or the bell itself; a press turns it off or on (series_alerts.dart). Turned on,
// an Android phone may ask for notifications (notify_ask.dart).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../android/notify_ask.dart';
import '../app.dart';
import '../data/coming.dart' show followedTitles;
import '../data/series_alerts.dart';
import '../design/tap.dart';
import '../design/tokens.dart';

class FollowBell extends StatelessWidget {
  const FollowBell({super.key, required this.slug});

  final String slug;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([SeriesAlerts.shared, app.store]),
    builder: (context, _) {
      final on = followedTitles(app.store).contains(slug);
      return Semantics(
        toggled: on,
        child: Tap(
          label: on ? 'Stop telling me of new episodes' : 'Tell me of new episodes',
          onTap: () {
            // A thumbs down stops them; following again takes it off.
            if (!on && app.store.rating(slug) < 0) app.store.setRating(slug, 0);
            SeriesAlerts.shared.follow(slug, !on);
            if (!on) unawaited(NotifyAsk.shared.after(context, NotifyWhy.series));
          },
          builder: (_, hover) => Padding(
            padding: const EdgeInsets.all(Space.s2),
            child: Icon(
              on ? Icons.notifications_active : Icons.notifications_none,
              size: 22,
              color: hover || on ? Tone.print : Tone.silver,
            ),
          ),
        ),
      );
    },
  );
}
