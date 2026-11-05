// Stream lists asked for before Play: the longest wait after pressing Play is usually Watcher's
// service asking every add-on, and some search for up to ten seconds. A title page open a
// moment, or an episode near its end, asks for the next list in the background, and Play takes
// it at once. Only the list, from the service: no film data, and no add-on host is contacted
// until Play.
import '../access/access_client.dart';
import '../data/catalogue.dart' as data;
import 'streams.dart';

class StreamsAhead {
  StreamsAhead._();

  // An answer kept this long is used; after that Play asks again, as streams come and go.
  static const keep = Duration(minutes: 10);
  static final _kept = <String, ({DateTime at, Future<StreamAnswer> answer})>{};

  static String _key(String slug, String? ep) => '$slug|${ep ?? ''}';

  static void _forgetOld(DateTime now) => _kept.removeWhere((_, v) => now.difference(v.at) > keep);

  // Asks for a title's (or an episode's) streams in the background, unless asked lately.
  static void ask(Api api, data.Title movie, String? ep, {DateTime? now}) {
    final at = now ?? DateTime.now();
    _forgetOld(at);
    final key = _key(movie.slug, ep);
    if (_kept.containsKey(key)) return;
    final answer = findStreams(api, movie, ep);
    _kept[key] = (at: at, answer: answer);
    // One that failed, or threw, is let go, so Play asks again rather than taking the failure.
    void forget() {
      if (identical(_kept[key]?.answer, answer)) _kept.remove(key);
    }

    answer.then((a) {
      if (a.error) forget();
    }, onError: (Object _) => forget());
  }

  // The answer asked for ahead, if there's one still fresh; it's used once.
  static Future<StreamAnswer>? take(String slug, String? ep, {DateTime? now}) {
    _forgetOld(now ?? DateTime.now());
    return _kept.remove(_key(slug, ep))?.answer;
  }
}
