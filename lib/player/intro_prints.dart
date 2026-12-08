// Episodes' sound fingerprints (intro_finder.dart), kept on this device so the next episode of a
// season can be matched against them: its opening's and its end's, per series (by IMDb id),
// season and episode, a few dozen kilobytes each. A series not played for 60 days is let go.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'intro_finder.dart';

class IntroPrints {
  IntroPrints._();
  static final shared = IntroPrints._();

  Future<Directory> _folder(String imdb) async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/intro-prints/$imdb');
  }

  String _name(int season, int episode, String part) => '${season}x$episode-$part.bin';

  Future<void> keep(String imdb, int season, int episode, String part, Int32List print) async {
    final folder = await _folder(imdb);
    await folder.create(recursive: true);
    await File('${folder.path}/${_name(season, episode, part)}').writeAsBytes(printBytes(print));
    unawaited(_tidy());
  }

  Future<bool> has(String imdb, int season, int episode, String part) async =>
      File('${(await _folder(imdb)).path}/${_name(season, episode, part)}').exists();

  // The other episodes' prints of [part] in [season] (and the season before's last, whose intro
  // is often the same), newest first, at most [most].
  Future<List<({int season, int episode, Int32List print})>> others(
    String imdb,
    int season,
    int episode,
    String part, {
    int most = 3,
  }) async {
    final folder = await _folder(imdb);
    if (!await folder.exists()) return const [];
    final found = <({int season, int episode, Int32List print, DateTime at})>[];
    final name = RegExp(r'^(\d+)x(\d+)-' + part + r'\.bin$');
    await for (final f in folder.list()) {
      if (f is! File) continue;
      final m = name.firstMatch(f.uri.pathSegments.last);
      if (m == null) continue;
      final s = int.parse(m[1]!), e = int.parse(m[2]!);
      if ((s == season && e == episode) || (s != season && s != season - 1)) continue;
      found.add((
        season: s,
        episode: e,
        print: printFrom(await f.readAsBytes()),
        at: (await f.stat()).modified,
      ));
    }
    found.sort((a, b) => b.at.compareTo(a.at));
    return [
      for (final f in found.take(most)) (season: f.season, episode: f.episode, print: f.print),
    ];
  }

  // Series folders not written to in 60 days.
  Future<void> _tidy() async {
    try {
      final root = Directory('${(await getApplicationSupportDirectory()).path}/intro-prints');
      final old = DateTime.now().subtract(const Duration(days: 60));
      await for (final d in root.list()) {
        if (d is Directory && (await d.stat()).modified.isBefore(old)) {
          await d.delete(recursive: true);
        }
      }
    } on Object {
      // Tidied another time.
    }
  }
}
