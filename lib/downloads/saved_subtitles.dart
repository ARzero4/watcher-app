// Subtitles saved beside a downloaded film, so it plays with them with no connection: the
// language the viewer reads subtitles in, and English too when that's another language.
import '../player/streams.dart' as s;

// A subtitle file saved beside a download, and its language as the add-on named it.
class SavedSubtitle {
  const SavedSubtitle({required this.lang, required this.path, this.label});

  final String lang, path;
  final String? label;

  Map<String, Object?> toJson() => {'lang': lang, 'path': path, 'label': ?label};

  static SavedSubtitle? fromJson(Object? j) {
    if (j is! Map) return null;
    final lang = j['lang'], path = j['path'], label = j['label'];
    if (lang is! String || path is! String || path.isEmpty) return null;
    return SavedSubtitle(lang: lang, path: path, label: label is String ? label : null);
  }

  // As the player lists subtitles: in its language's group, read from the file on this device.
  // The address is a file:// one, which the player hands to the engine as it is.
  s.Subtitle get subtitle => s.Subtitle(
    id: 'saved:$path',
    url: Uri.file(path).toString(),
    lang: lang,
    label: label ?? s.languageName(lang),
    release: 'Saved with the download',
  );
}

// Which of the subtitles on offer to save: the best match to the copy in [language], and the best
// in English when [language] is another one. The viewer's own files and the film's own tracks
// aren't offered here; only the add-ons' are.
List<s.Subtitle> subtitlesToSave(List<s.Subtitle> offered, String language, {s.Stream? stream}) {
  final groups = s.subtitleGroups([
    for (final x in offered)
      if (x.url.isNotEmpty && x.lang != 'own' && x.lang != 'file') x,
  ], stream);
  s.Subtitle? inLanguage(String code) {
    if (code.isEmpty) return null;
    final name = s.languageName(code);
    return groups.where((g) => g.lang == code || g.name == name).firstOrNull?.items.firstOrNull;
  }

  final chosen = <s.Subtitle>[];
  for (final code in [language, 'eng']) {
    final x = inLanguage(code);
    if (x != null && !chosen.contains(x)) chosen.add(x);
  }
  return chosen;
}

// The kind of subtitle file [text] is, by what it starts with, for its ending; null when it isn't
// one (a host's error page, say).
String? subtitleKind(String text) {
  final t = text.replaceFirst('﻿', '').trimLeft();
  if (t.startsWith('WEBVTT')) return 'vtt';
  if (t.startsWith('[Script Info]')) return 'ass';
  if (RegExp(r'^\d+\s*\r?\n\s*\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->').hasMatch(t)) return 'srt';
  return null;
}

// Where a subtitle is saved: beside the film, named as players look for one ("Film (2010).eng.srt"
// for "Film (2010).mkv"). [taken] says whether a name is already used; a file someone else put
// there is never written over, so another name is found.
String subtitlePath(String film, String lang, String kind, bool Function(String path) taken) {
  final base = film.replaceFirst(RegExp(r'\.[A-Za-z0-9]+$'), '');
  final code = lang.replaceAll(RegExp('[^A-Za-z0-9-]'), '');
  final tag = code.isEmpty ? 'und' : code;
  var path = '$base.$tag.$kind';
  for (var n = 2; taken(path); n++) {
    path = '$base.$tag.$n.$kind';
  }
  return path;
}
