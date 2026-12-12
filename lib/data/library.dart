// The whole catalogue in memory, as the site's useIndex: only loaded once a search, a filter
// or a full list asks for it. The rows are read away from the screen, so nothing stutters.
import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'catalogue.dart';
import 'hidden.dart';
import 'names.dart';

// For matching: lower case without accents.
String fold(String text) {
  final lower = text.toLowerCase();
  if (lower.codeUnits.every((c) => c < 128)) return lower;
  return String.fromCharCodes(lower.runes).splitMapJoin(
    RegExp('.', unicode: true, dotAll: true),
    onMatch: (m) => foldings[m[0]!] ?? m[0]!,
    onNonMatch: (s) => s,
  );
}

// Filing order: "The Stranger" files under S.
String sortKey(String title) =>
    title.replaceFirst(RegExp(r'^(the|a|an)\s+', caseSensitive: false), '').toLowerCase();

String regionName(String code) => regionNames[code] ?? code;

class Library extends ChangeNotifier {
  Library(this.path, this.catalogue);

  final String path;
  Catalogue catalogue;
  // The titles offered: search, filters, browsing, a person's titles, More like this. A title
  // released with no source (Title.noSource) isn't among them.
  List<Title>? rows;
  // Every title, those with no source too, for what the person already has (My list, Continue
  // watching, history) and a title page's facts. Not for offering titles: use [rows], or
  // [shownBySlug].
  Map<String, Title> bySlug = const {};
  // Every title in index order (a title's position is its `at`), for ranking.
  List<Title> _all = const [];
  // Every title with no source, for asking about them again (filters.dart hiddenOffered).
  List<Title> get hidden {
    if (_hiddenFor == version) return _hidden;
    _hiddenFor = version;
    return _hidden = [
      for (final m in _all)
        if (m.noSource) m,
    ];
  }

  List<Title> _hidden = const [];
  int? _hiddenFor;
  // A title by its slug, only if it's offered (in [rows]).
  Title? shownBySlug(String slug) => switch (bySlug[slug]) {
    final Title m when !m.noSource => m,
    _ => null,
  };
  String? _ranked;
  Future<void>? _loading;
  // Changes when the rows or their order do, so anything worked out from them is redone.
  int version = 0;

  // The country asked for last: one chosen while the catalogue is still loading is the one it's
  // ranked by when it arrives.
  String? _wanted;

  // Goes up with each swap, so rows read from the catalogue before are dropped when they arrive.
  int _generation = 0;

  // A newer catalogue took over while the app is open: everything is read again from it.
  void swap(Catalogue next) {
    final loaded = rows != null || _loading != null;
    _generation++;
    catalogue = next;
    rows = null;
    _all = const [];
    bySlug = const {};
    _ranked = null;
    _loading = null;
    version++;
    notifyListeners();
    if (loaded) unawaited(load(_wanted ?? ''));
  }

  Future<void> load(String region) {
    _wanted = region;
    final loading = _loading;
    if (loading != null) return loading;
    // One that failed is let go, so Try again (or the next page) loads afresh.
    late final Future<void> started;
    started = _load().catchError((Object e) {
      if (identical(_loading, started)) _loading = null;
      throw e;
    });
    return _loading = started;
  }

  Future<void> _load() async {
    final path = this.path;
    final generation = _generation;
    final list = await Isolate.run(() => Catalogue.readAll(path));
    if (generation != _generation) return;
    _all = list;
    rows = [
      for (final m in list)
        if (!m.noSource) m,
    ];
    bySlug = {for (final m in list) m.slug: m};
    rank(_wanted ?? '');
  }

  // The service's list of titles with no source changed (data/hidden.dart): the titles offered are
  // picked again from those read, and everything worked out from them redone. Only the titles
  // whose say changed are looked at, when that's known: those now hidden leave the list, those
  // back join it in their place.
  void refilter() {
    final list = rows;
    if (list == null) return;
    final changed = HiddenTitles.shared.changedSlugs;
    if (changed == null || changed.length > 5000) {
      rows = [
        for (final m in _all)
          if (!m.noSource) m,
      ];
    } else {
      final going = <String>{}, coming = <Title>[];
      for (final slug in changed) {
        final m = bySlug[slug];
        if (m == null) continue;
        m.noSource ? going.add(slug) : coming.add(m);
      }
      if (going.isEmpty && coming.isEmpty) return;
      final shown = {for (final m in coming) m.slug};
      // In the catalogue's order, as the whole list is.
      coming.sort((a, b) => (a.at ?? 0).compareTo(b.at ?? 0));
      final next = <Title>[];
      var c = 0;
      for (final m in list) {
        if (going.contains(m.slug) || shown.contains(m.slug)) continue;
        while (c < coming.length && (coming[c].at ?? 0) < (m.at ?? 0)) {
          next.add(coming[c++]);
        }
        next.add(m);
      }
      next.addAll(coming.skip(c));
      rows = next;
    }
    version++;
    notifyListeners();
  }

  // Order the catalogue by popularity in a country. A country with no ranking keeps the
  // global order.
  void rank(String region) {
    _wanted = region;
    final list = _all;
    if (rows == null || region == _ranked || catalogue.closed) return;
    _ranked = region;
    final order = catalogue.rankOf(region);
    // Everything starts in the global order, after the ranked titles, so nothing keeps a place
    // from the country before.
    final ranked = order?.length ?? 0;
    for (final (i, m) in list.indexed) {
      m.rank = ranked + i;
    }
    if (order != null) {
      for (final (i, position) in order.indexed) {
        if (position < list.length) list[position].rank = i;
      }
    }
    version++;
    notifyListeners();
  }
}
