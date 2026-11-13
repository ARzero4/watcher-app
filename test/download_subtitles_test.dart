// Subtitles saved beside a downloaded film: which are chosen, where they go, that they're
// remembered with the download, and that they go with it. Nothing here reaches the internet.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/downloads/downloads.dart';
import 'package:watcher/downloads/saved_subtitles.dart';
import 'package:watcher/player/streams.dart' as s;

const _srt = '1\n00:00:01,000 --> 00:00:02,000\nHello\n';

s.Subtitle sub(String id, String lang, {String? release}) =>
    s.Subtitle(id: id, url: '/api/subtitle/$id', lang: lang, release: release);

void main() {
  group('which are saved', () {
    test('the chosen language and English, each the closest to the copy', () {
      final offered = [
        sub('a', 'hin', release: 'Other.Release.WEB'),
        sub('b', 'hin', release: 'Film.2010.1080p.BluRay.x264'),
        sub('c', 'eng'),
        sub('d', 'fre'),
        s.Subtitle(id: 'e', url: '/mine.srt', lang: 'own'),
      ];
      final copy = s.Stream({'url': 'http://x/Film.2010.1080p.BluRay.x264.mkv', 'name': 'BluRay'});
      final chosen = subtitlesToSave(offered, 'hin', stream: copy);
      expect(chosen.map((x) => x.id), ['b', 'c']);
    });

    test('English once when it is the language chosen, and nothing when none is offered', () {
      expect(subtitlesToSave([sub('a', 'eng'), sub('b', 'eng')], 'eng').map((x) => x.id), ['a']);
      expect(subtitlesToSave([sub('a', 'fre')], 'eng'), isEmpty);
      // A language named by another code is the same language.
      expect(subtitlesToSave([sub('a', 'eng')], 'English').map((x) => x.id), ['a']);
    });

    test('the kind of file, by what it starts with', () {
      expect(subtitleKind('﻿WEBVTT\n\n00:01.000 --> 00:02.000\nHi'), 'vtt');
      expect(subtitleKind(_srt), 'srt');
      expect(subtitleKind('[Script Info]\nTitle: x'), 'ass');
      expect(subtitleKind('<html>Not found</html>'), isNull);
    });

    test('named beside the film, never over a file already there', () {
      final used = {'/f/Film (2010).eng.srt'};
      expect(
        subtitlePath('/f/Film (2010).mkv', 'hin', 'srt', used.contains),
        '/f/Film (2010).hin.srt',
      );
      expect(
        subtitlePath('/f/Film (2010).mkv', 'eng', 'srt', used.contains),
        '/f/Film (2010).eng.2.srt',
      );
    });
  });

  group('with a download', () {
    late Directory folder;
    late File list;
    late String film;
    setUp(() {
      folder = Directory.systemTemp.createTempSync('watcher-subs-');
      film = '${folder.path}/Film (2010).mkv';
      File(film).writeAsBytesSync([1, 2, 3]);
      list = File('${folder.path}/downloads.json')
        ..writeAsStringSync(
          jsonEncode({
            'items': [
              {
                'id': '1',
                'slug': 'film-2010',
                'title': 'Film',
                'label': '1080p',
                'url': 'http://127.0.0.1:1/film.mkv',
                'kind': 'file',
                'file': film,
                'state': 'done',
                'total': 3,
                'received': 3,
              },
            ],
          }),
        );
    });
    tearDown(() => folder.deleteSync(recursive: true));

    // Each subtitle fetched is a file in the temporary folder, as the player's are.
    Future<String?> fetched(s.Subtitle x) async {
      final f = File('${folder.path}/fetched-${x.id}.srt')..writeAsStringSync('$_srt${x.lang}\n');
      return f.path;
    }

    test('saved beside the film, remembered, offered to the player, and removed with it', () async {
      final downloads = Downloads(list)
        ..subtitlesOf = ((d) async => [sub('h', 'hin'), sub('e', 'eng'), sub('f', 'fre')])
        ..subtitleLanguage = ((slug) => 'hin')
        ..subtitleFile = fetched;
      addTearDown(downloads.dispose);
      final d = downloads.items.single;
      await downloads.saveSubtitles(d);
      expect(d.subtitles.map((x) => x.lang), ['hin', 'eng']);
      final hindi = '${folder.path}/Film (2010).hin.srt';
      expect(File(hindi).readAsStringSync(), contains('hin'));
      expect(File('${folder.path}/Film (2010).eng.srt').existsSync(), isTrue);
      expect(d.subtitlesAsked, isTrue);

      // The player lists them by language, read from the file on this device.
      final offered = d.savedSubtitles;
      expect(offered.first.lang, 'hin');
      expect(File(Uri.parse(offered.first.url).toFilePath()).readAsStringSync(), contains('hin'));
      expect(offered.first.id, startsWith('saved:'));

      // Kept with the download through a restart.
      downloads.save();
      final again = Downloads(list);
      addTearDown(again.dispose);
      expect(again.items.single.subtitles.map((x) => x.path), d.subtitles.map((x) => x.path));
      expect(again.items.single.subtitlesAsked, isTrue);

      await downloads.remove(d);
      expect(File(film).existsSync(), isFalse);
      expect(File(hindi).existsSync(), isFalse);
      expect(File('${folder.path}/Film (2010).eng.srt').existsSync(), isFalse);
    });

    test('asked again at the next sign-in when the service could not be reached', () async {
      var reachable = false;
      var asked = 0;
      final downloads = Downloads(list)
        ..subtitlesOf = ((d) async {
          asked++;
          return reachable ? [sub('e', 'eng')] : null;
        })
        ..subtitleFile = fetched;
      addTearDown(downloads.dispose);
      final d = downloads.items.single;
      await downloads.saveSubtitles(d);
      expect(d.subtitles, isEmpty);
      expect(d.subtitlesAsked, isFalse);
      // Once a start: a second sign-in in the same run doesn't ask again.
      reachable = true;
      await downloads.saveMissingSubtitles();
      expect(asked, 1);

      final later = Downloads(list)
        ..subtitlesOf = ((d) async => [sub('e', 'eng')])
        ..subtitleFile = fetched;
      addTearDown(later.dispose);
      await later.saveMissingSubtitles();
      expect(later.items.single.subtitles.single.lang, 'eng');
    });

    test('a page that is not subtitles is not saved, and is asked for again', () async {
      final downloads = Downloads(list)
        ..subtitlesOf = ((d) async => [sub('e', 'eng')])
        ..subtitleFile = ((x) async {
          final f = File('${folder.path}/error.html')..writeAsStringSync('<html>Busy</html>');
          return f.path;
        });
      addTearDown(downloads.dispose);
      final d = downloads.items.single;
      await downloads.saveSubtitles(d);
      expect(d.subtitles, isEmpty);
      expect(d.subtitlesAsked, isFalse);
      expect(folder.listSync().whereType<File>().where((f) => f.path.endsWith('.srt')), isEmpty);
    });
  });
}
