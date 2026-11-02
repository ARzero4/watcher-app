// The whole catalogue in memory, as the site's useIndex: only loaded once a search, a filter
// or a full list asks for it. The rows are read away from the screen, so nothing stutters.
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
  final Catalogue catalogue;
  List<Title>? rows;
  Map<String, Title> bySlug = const {};
  String? _ranked;
  Future<void>? _loading;
  // Changes when the rows or their order do, so anything worked out from them is redone.
  int version = 0;

  Future<void> load(String region) => _loading ??= _load(region);

  Future<void> _load(String region) async {
    final path = this.path;
    final list = await Isolate.run(() => Catalogue.readAll(path));
    rows = list;
    bySlug = {for (final m in list) m.slug: m};
    rank(region);
  }

  // Order the catalogue by popularity in a country. A country with no ranking keeps the
  // global order.
  void rank(String region) {
    final list = rows;
    if (list == null || region == _ranked) return;
    _ranked = region;
    final order = catalogue.rankOf(region);
    if (order == null) {
      for (final (i, m) in list.indexed) {
        m.rank = i;
      }
    } else {
      for (final (i, position) in order.indexed) {
        list[position].rank = i;
      }
    }
    version++;
    notifyListeners();
  }
}
