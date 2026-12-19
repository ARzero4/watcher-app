// Notifications on an Android phone or tablet (a TV doesn't show Watcher's), asked for only right
// after something that needs them: Notify on a series, or a download. Never
// at the start or in the background. Watcher first says why in a short sheet: Allow brings
// Android's own question (and Android remembers its answer), Not now leaves it for a month, after
// which the sheet may come once more. Meanwhile Settings shows a line while they're off, which
// opens Android's page for them. Following and downloading work the same either way.
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../design/tap.dart';
import '../design/tokens.dart';
import 'host.dart';

enum NotifyWhy { series, download }

String notifyReason(NotifyWhy why) => switch (why) {
  NotifyWhy.series => 'Allow notifications so Watcher can tell you when a new episode is out.',
  NotifyWhy.download =>
    'Allow notifications so Watcher can tell you when a download finishes, and so it can keep '
        'going in the background.',
};

class NotifyAsk {
  NotifyAsk({
    Future<File> Function()? memory,
    Future<({bool on, bool canAsk})?> Function()? state,
    Future<String?> Function()? ask,
    Future<bool> Function()? openSettings,
    bool Function()? offered,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _memory = memory ?? _kept,
       _state = state ?? AndroidHost.notifications,
       _ask = ask ?? AndroidHost.askNotifications,
       _open = openSettings ?? AndroidHost.notificationSettings,
       _offered = offered ?? (() => Platform.isAndroid && !onTv);

  static final shared = NotifyAsk();

  static Future<File> _kept() async =>
      File('${(await getApplicationSupportDirectory()).path}/notifications-asked');

  final Future<File> Function() _memory;
  final Future<({bool on, bool canAsk})?> Function() _state;
  final Future<String?> Function() _ask;
  final Future<bool> Function() _open;
  final bool Function() _offered;
  final DateTime Function() _clock;

  // How long Not now holds before the sheet may come again.
  static const notNowFor = Duration(days: 30);

  // False while Android says Watcher's notifications don't show; true until known.
  final on = ValueNotifier<bool>(true);

  bool get offered => _offered();

  // Settings' line, while they're off.
  bool get offLine => offered && !on.value;

  Future<void> refresh() async {
    if (!offered) return;
    final now = await _state();
    if (now != null) on.value = now.on;
  }

  AppLifecycleListener? _resumes;

  // Known now, and again each time Watcher comes back (from Android's settings, say).
  void watch() {
    if (!offered || _resumes != null) return;
    _resumes = AppLifecycleListener(onResume: () => unawaited(refresh()));
    unawaited(refresh());
  }

  bool? _asked;

  // When Not now was answered, while it holds: the sheet may come again once it's [notNowFor]
  // old. A file from before Not now was told apart (only a date) counts as one.
  DateTime? _notNowAt;

  Future<bool> asked() async {
    if (_asked case final known?) {
      if (!known) return false;
      final at = _notNowAt;
      return at == null || _clock().difference(at) < notNowFor;
    }
    try {
      final file = await _memory();
      if (!file.existsSync()) return _asked = false;
      final said = file.readAsStringSync().trim();
      _asked = true;
      if (!said.startsWith('allow')) {
        _notNowAt = DateTime.tryParse(said.replaceFirst('later ', '')) ?? DateTime(2000);
      }
      return await asked();
    } on Object {
      return _asked = false;
    }
  }

  Future<void> _remember({required bool allowed}) async {
    final now = _clock();
    _asked = true;
    _notNowAt = allowed ? null : now;
    try {
      (await _memory()).writeAsStringSync(
        '${allowed ? 'allow' : 'later'} ${now.toIso8601String()}\n',
      );
    } on Object {
      // Remembered until Watcher closes.
    }
  }

  Future<bool> openSettings() => _open();

  bool _busy = false;

  // Right after [why]: says why, and on Allow, Android asks. Nothing when they're on already,
  // Android can't ask, or it's been asked on this device before. Done once the sheet is answered;
  // Android's question carries on by itself.
  Future<void> after(BuildContext context, NotifyWhy why) async {
    if (!offered || _busy) return;
    _busy = true;
    try {
      final now = await _state();
      if (now == null) return;
      on.value = now.on;
      if (now.on || !now.canAsk || await asked() || !context.mounted) return;
      final allow = await showNotifyWhy(context, why);
      await _remember(allowed: allow == true);
      if (allow == true) unawaited(_askAndroid());
    } finally {
      _busy = false;
    }
  }

  Future<void> _askAndroid() async {
    final clock = Stopwatch()..start();
    final answer = await _ask();
    // Refused twice before, Android says no at once without asking: its page for Watcher's
    // notifications is where Allow can still turn them on.
    if (answer == 'blocked' && clock.elapsed < const Duration(milliseconds: 700)) {
      await _open();
    }
    await refresh();
  }
}

// Why notifications are wanted, with Allow (true) and Not now (false): a sheet on a phone, a
// dialog on a tablet.
Future<bool?> showNotifyWhy(BuildContext context, NotifyWhy why) {
  Widget body(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Notifications', style: textStyle(size: TypeSize.fs21, weight: 600)),
      const SizedBox(height: Space.s3),
      Text(notifyReason(why), style: textStyle(color: Tone.silver)),
      const SizedBox(height: Space.s6),
      Wrap(
        spacing: Space.s2,
        runSpacing: Space.s2,
        children: [
          FilterButton(label: 'Allow', onTap: () => Navigator.of(context).pop(true)),
          FilterButton(label: 'Not now', onTap: () => Navigator.of(context).pop(false)),
        ],
      ),
    ],
  );
  if (phoneLayout(MediaQuery.sizeOf(context))) {
    return showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.s5, 0, Space.s5, Space.s5),
          child: SizedBox(width: double.infinity, child: body(sheet)),
        ),
      ),
    );
  }
  return showDialog<bool>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: 400,
        margin: const EdgeInsets.symmetric(horizontal: Space.s4),
        padding: const EdgeInsets.all(Space.s6),
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(type: MaterialType.transparency, child: body(dialog)),
      ),
    ),
  );
}
