// The whole catalogue in memory, as the site's useIndex: only loaded once a search, a filter
// or a full list asks for it. The rows are read away from the screen, so nothing stutters.
import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'catalogue.dart';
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
  List<Title>? rows;
  Map<String, Title> bySlug = const {};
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
    rows = list;
    bySlug = {for (final m in list) m.slug: m};
    rank(_wanted ?? '');
  }

  // Order the catalogue by popularity in a country. A country with no ranking keeps the
  // global order.
  void rank(String region) {
    _wanted = region;
    final list = rows;
    if (list == null || region == _ranked || catalogue.closed) return;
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
