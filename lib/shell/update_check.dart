// Watcher updates itself from the service, so nobody has to fetch a new app by hand. At start and
// every few hours it asks api.abhiman.dev what the newest app is (tool/publish-update.ps1 puts
// it there), fetches this system's package in the background, and checks it whole against the
// answer. Then one tap installs it: a computer closes, updates and opens again; a phone hands
// it to Android's installer. The first time, Android asks to allow installs from Watcher and to
// confirm; from Android 12, once Watcher has installed itself, the tap is all it takes (before
// 12, Android asks to confirm each update).
import 'dart:async';
import 'dart:io';
import 'dart:math' show min;
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../design/tokens.dart' show handheld;

/// This build's version. The fallback must equal pubspec.yaml's version, which a test checks;
/// release builds may pass `--dart-define=WATCHER_VERSION=x.y.z`.
const appVersion = String.fromEnvironment('WATCHER_VERSION', defaultValue: '1.0.35');

// Watcher's own certificate, which signs every Windows file it ships. An update signed by
// anything else isn't run.
const windowsSigner = 'DFCA036506AE80C80A4332B4FCF0C97F00DA36D6';

/// One package of the newest app, as the service describes it.
class UpdateFile {
  const UpdateFile(this.name, this.sha256, this.size);

  final String name, sha256;
  final int size;
}

class Update {
  const Update(this.version, this.notes, this.file);

  final String version, notes;
  final UpdateFile file;
}

enum UpdateStage { none, found, downloading, ready, installing, waiting, failed }

class UpdateState {
  const UpdateState(
    this.stage, [
    this.update,
    this.progress = 0,
    this.message = '',
    this.hidden = false,
    this.checkMessage = '',
  ]);

  final UpdateStage stage;
  final Update? update;
  final double progress;
  // What to tell the viewer: why it failed, or what to do in Android's installer.
  final String message;
  // "Not now" was pressed: the notice stays away, and Settings still offers the update.
  final bool hidden;
  // A failed check or a newer release without a package for this system. Separate from [message],
  // which belongs to an update already being downloaded or installed.
  final String checkMessage;

  UpdateState copy({
    UpdateStage? stage,
    double? progress,
    String? message,
    bool? hidden,
    String? checkMessage,
  }) =>
      UpdateState(
        stage ?? this.stage,
        update,
        progress ?? this.progress,
        message ?? this.message,
        hidden ?? this.hidden,
        checkMessage ?? this.checkMessage,
      );
}

/// Where updates come from: the service, or a stand-in in tests.
abstract class UpdateSource {
  /// The newest app's description, or null when the service can't answer.
  Future<Map<String, dynamic>?> latest();

  /// Fetches [name] into [to], carrying on from what's already there.
  Future<void> fetch(String name, File to, void Function(int have) progress);
}

/// What an install said when it couldn't finish by itself. [waiting] is for a step the viewer
/// takes in Android's own screens; otherwise it failed.
class Installed {
  const Installed(this.message, {this.waiting = false});

  final String message;
  final bool waiting;
}

/// Installs a checked package. Null means the app is closing for the update.
typedef Install = Future<Installed?> Function(File package);

class Updater {
  Updater({
    required this.source,
    this.current = appVersion,
    String? kind,
    Install? install,
    Directory? folder,
    this.every = const Duration(hours: 6),
    Future<String?> Function()? ownKind,
    DateTime Function()? clock,
  }) : now = clock ?? DateTime.now,
       kind = kind ?? packageKind(),
       _ownKind = ownKind ?? (Platform.isAndroid ? androidAbiKind : null),
       _install = install ?? installPackage,
       _folder = folder; // ignore: prefer_initializing_formals

  final UpdateSource source;
  final String current;
  // Which package this copy updates from, or null for one that can't (a development build).
  final String? kind;
  // A package built for this device alone, taken over [kind] when the newest version has one: on
  // Android, the APK for its processor, a third the size of the one for every phone. Asked once.
  final Future<String?> Function()? _ownKind;
  Future<String?>? _own;
  final Install _install;
  final Duration every;
  final DateTime Function() now;
  Directory? _folder;
  // A failed download or install, and how many in a row: the update is tried again by itself
  // only after a wait, longer after each failure (retryWait), not at every return to the app.
  DateTime? _failedAt;
  int _failures = 0;
  Timer? _timer;
  Future<void>? _checking, _fetching;

  final state = ValueNotifier<UpdateState>(const UpdateState(UpdateStage.none));

  // A phone fetches on its own only on Wi-Fi; a tap fetches on mobile data too.
  bool Function() mayFetchAlone = () => true;

  /// Asks now, then every few hours while the app is open.
  void start() {
    unawaited(check());
    _timer ??= Timer.periodic(every, (_) => unawaited(check()));
    if (Platform.isAndroid) {
      _installs.setMethodCallHandler((call) async {
        if (call.method == 'installStatus') {
          final said = (call.arguments as Map?) ?? const {};
          installStatus(said['status'] as int? ?? 1, said['message'] as String? ?? '');
        }
        return null;
      });
    }
  }

  /// Android's installer said it didn't install (MainActivity.kt sends every answer but success
  /// and "confirm this"): the viewer refused, or it failed. Said instead of "installing" for ever.
  (int, String)? _laterStatus;

  void installStatus(int status, String message) {
    final now = state.value.stage;
    // After Watcher was closed and opened again, the answer comes before the update is found
    // again; it's kept and said once the update is ready to install.
    if (now != UpdateStage.installing && now != UpdateStage.waiting && now != UpdateStage.ready) {
      _laterStatus = (status, message);
      return;
    }
    _laterStatus = null;
    _failed();
    state.value = state.value.copy(
      stage: UpdateStage.failed,
      message: switch (status) {
        // PackageInstaller.STATUS_FAILURE_ABORTED: cancelled in Android's screen.
        3 => 'The update was cancelled. ${handheld ? 'Tap' : 'Select'} to install it.',
        // STATUS_FAILURE_STORAGE.
        6 => 'This device is out of space. Free up some room and tap to try again.',
        _ =>
          'Android couldn’t install the update${message.isEmpty ? '' : ' ($message)'}. Try again.',
      },
    );
  }

  // Back in the foreground: asks again, if it's been started.
  void again() {
    if (_timer != null) unawaited(check());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> check() => _checking ??= _check().whenComplete(() => _checking = null);

  static bool _busy(UpdateState s) =>
      s.stage == UpdateStage.downloading || s.stage == UpdateStage.installing;

  Future<void> _check() async {
    if (kind == null || _busy(state.value)) return;
    final Map<String, dynamic>? answer;
    try {
      answer = await source.latest();
    } on Object {
      state.value = state.value.copy(checkMessage: 'Couldn’t check for updates. Try again later.');
      return;
    }
    if (answer == null) {
      state.value = state.value.copy(checkMessage: 'Couldn’t check for updates. Try again later.');
      return;
    }
    final version = answer['version'];
    if (version is! String || answer['files'] is! Map) {
      state.value = state.value.copy(checkMessage: 'Couldn’t check for updates. Try again later.');
      return;
    }
    // Read again: Install may have been tapped while the service was asked.
    var now = state.value;
    if (_busy(now)) return;
    if (now.checkMessage.isNotEmpty) {
      now = now.copy(checkMessage: '');
      state.value = now;
    }
    final found = _read(answer, await _ownPackage());
    if (found == null) {
      if (isNewer(version, current)) {
        state.value = state.value.copy(
          checkMessage: 'Watcher $version is newer, but has no update package for this system.',
        );
      }
      return;
    }
    if (!isNewer(found.version, current)) {
      // Up to date: a package or unpacked folder left from an earlier update has nothing to do.
      if (now.update == null) await _clearOld();
      return;
    }
    final same = now.update?.version == found.version;
    // Found already, and fetched or on its way: nothing new to do.
    if (same && now.stage != UpdateStage.failed) return;
    // Failed: left as it is (a tap tries again) until its wait is over.
    final failedAt = _failedAt;
    if (same && failedAt != null && this.now().difference(failedAt) < retryWait(_failures)) return;
    // "Not now" still stands for the same version.
    state.value = UpdateState(UpdateStage.found, found, 0, '', same && now.hidden);
    if (mayFetchAlone()) unawaited(download());
  }

  // How long after [failures] failures in a row the update is tried again by itself: half an
  // hour, then twice as long each time, up to a day.
  static Duration retryWait(int failures) {
    final wait = Duration(minutes: 30 << (failures - 1).clamp(0, 6));
    return wait < const Duration(days: 1) ? wait : const Duration(days: 1);
  }

  void _failed() {
    _failedAt = now();
    _failures++;
  }

  Future<String?> _ownPackage() => _own ??= () async {
    try {
      return await _ownKind?.call();
    } on Object {
      // Not said: the package for every device does.
      return null;
    }
  }();

  // The package this copy takes: the one built for it alone ([own]) when the version has one,
  // otherwise the one of its [kind] (an older release had only that).
  Update? _read(Map<String, dynamic>? answer, [String? own]) {
    final version = answer?['version'];
    final files = answer?['files'];
    if (version is! String || files is! Map) return null;
    final notes = answer?['notes'];
    for (final k in [?own, kind]) {
      final f = files[k];
      if (f is! Map || f['name'] is! String || f['sha256'] is! String || f['size'] is! int) {
        continue;
      }
      // The name becomes a path in the updates folder: only a plain file name is taken, so an
      // answer can't reach outside it ("../watcher.json") to have a file deleted or written.
      if (!_plainName.hasMatch(f['name'] as String)) continue;
      return Update(
        version,
        notes is String ? notes : '',
        UpdateFile(f['name'] as String, (f['sha256'] as String).toLowerCase(), f['size'] as int),
      );
    }
    return null;
  }

  static final _plainName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

  Future<Directory> _updates() async =>
      _folder ??= Directory('${(await getApplicationSupportDirectory()).path}/updates');

  Future<File> _file(Update found) async => File('${(await _updates()).path}/${found.file.name}');

  /// Fetches the package found and checks it's whole. Safe to call again.
  Future<void> download() => _fetching ??= _download().whenComplete(() => _fetching = null);

  Future<void> _download() async {
    final found = state.value.update;
    if (found == null) return;
    final file = await _file(found);
    final part = File('${file.path}.part');
    try {
      await file.parent.create(recursive: true);
      // Packages of other versions are let go. Compared by name: Windows writes the same folder
      // with \ or /, so whole paths that are the same file can differ.
      await for (final old in file.parent.list()) {
        final name = old.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        if (name == found.file.name || name == '${found.file.name}.part') continue;
        // One that won't go (a scan holding it) is left for next time, not a failed update.
        try {
          await old.delete(recursive: true);
        } on FileSystemException {
          // Next time.
        }
      }
      if (!await _whole(file, found.file)) {
        state.value = state.value.copy(stage: UpdateStage.downloading, progress: 0);
        // A part already full size arrived whole last time but wasn't put in place (the app
        // closed while it was checked, or the rename failed). It's checked now: asking for the
        // bytes after its end would only be refused.
        var whole = false;
        if (await part.exists() && await part.length() >= found.file.size) {
          whole = await _whole(part, found.file);
          if (!whole) await part.delete();
        }
        if (!whole) {
          // Told once for each whole percent, not for each piece of the download as it comes:
          // every change redraws whatever shows it.
          void progress(int have) {
            final share = have / found.file.size;
            if ((share * 100).floor() == (state.value.progress * 100).floor()) return;
            state.value = state.value.copy(progress: share);
          }

          final from = source;
          if (from is ServiceUpdates) {
            await from.fetchPackage(found.file, part, progress);
          } else {
            await from.fetch(found.file.name, part, progress);
          }
          if (!await _whole(part, found.file)) {
            await part.delete();
            throw const FormatException('The update arrived damaged. Try again.');
          }
        }
        await part.rename(file.path);
      }
      state.value = state.value.copy(stage: UpdateStage.ready, progress: 1, message: '');
      _failedAt = null;
      _failures = 0;
      if (_laterStatus case (final status, final message)) installStatus(status, message);
    } on Object catch (e) {
      _failed();
      state.value = state.value.copy(
        stage: UpdateStage.failed,
        message: e is FormatException
            ? e.message
            : 'The update couldn’t be downloaded. Try again later.',
      );
    }
  }

  // Everything in the updates folder, once there's no newer version to keep it for.
  Future<void> _clearOld() async {
    try {
      final folder = await _updates();
      if (!await folder.exists()) return;
      await for (final old in folder.list()) {
        try {
          await old.delete(recursive: true);
        } on FileSystemException {
          // Next time.
        }
      }
    } on Object {
      // No folder to look in: nothing to clear.
    }
  }

  static Future<bool> _whole(File file, UpdateFile wanted) async {
    if (!await file.exists() || await file.length() != wanted.size) return false;
    // A package is a hundred megabytes or more: it's hashed away from the screen's thread,
    // which would otherwise stutter while it's read.
    final path = file.path;
    return await Isolate.run(() => _hash(path)) == wanted.sha256;
  }

  /// Installs the package fetched, fetching it first if it isn't. A computer closes and opens
  /// again as the new version; on a phone Android's installer takes over.
  Future<void> install() async {
    final found = state.value.update;
    if (found == null) return;
    if (state.value.stage != UpdateStage.ready && state.value.stage != UpdateStage.waiting) {
      await download();
      if (state.value.stage != UpdateStage.ready) return;
    }
    // A computer quits to update: asked first while downloads run or a film is in the small
    // window (quit_guard.dart), which can put it off until Watcher closes.
    if (_restarts && askBeforeUpdate != null) {
      final choice = await askBeforeUpdate!();
      if (choice == null) return;
      if (choice == 'later') {
        _atClose = true;
        state.value = state.value.copy(
          stage: UpdateStage.waiting,
          message: 'Watcher ${found.version} updates when it closes.',
        );
        return;
      }
    }
    _atClose = false;
    state.value = state.value.copy(stage: UpdateStage.installing, message: '', hidden: false);
    final file = await _file(found);
    Installed? said;
    try {
      // Checked again just before it runs, in case anything touched it since.
      said = await _whole(file, found.file)
          ? await _install(file)
          : Installed(
              'The update was damaged. ${handheld ? 'Tap' : 'Select'} Update to fetch it again.',
            );
    } on Object {
      said = const Installed(
        'The update couldn’t be installed. Try again, or install the new app by hand.',
      );
    }
    if (said == null) return;
    if (!said.waiting) _failed();
    state.value = state.value.copy(
      stage: said.waiting ? UpdateStage.waiting : UpdateStage.failed,
      message: said.message,
    );
  }

  // Whether installing quits Watcher (a computer, but not a Mac, which opens the disk image).
  static bool get _restarts => Platform.isWindows || Platform.isLinux;

  /// " (48 MB)" for an update found but not fetched by itself (a phone on mobile data or under
  /// Data Saver), so the viewer knows what a tap fetches; '' otherwise.
  String get sizeToFetch {
    final now = state.value;
    final found = now.update;
    if (now.stage != UpdateStage.found || found == null || mayFetchAlone()) return '';
    return ' (${(found.file.size / (1024 * 1024)).ceil()} MB)';
  }

  // Chosen "Update when Watcher closes".
  bool _atClose = false;

  /// Asked before a computer quits to update itself (quit_guard.dart sets it): 'now', 'later'
  /// for when Watcher closes, or null to stay as it is.
  Future<String?> Function()? askBeforeUpdate;

  /// Watcher is closing: an update put off until then is installed now (it quits as it goes).
  Future<void> installAtClose() async {
    final found = state.value.update;
    if (!_atClose || found == null) return;
    _atClose = false;
    final file = await _file(found);
    if (await _whole(file, found.file)) await _install(file);
  }

  /// "Not now": the notice goes until the next start or a newer version. Settings still has it.
  void dismiss() => state.value = state.value.copy(hidden: true);
}

Future<String> _hash(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();

/// Which published package updates this copy: the installer for an installed Windows copy, the
/// zip for one unpacked by hand, the AppImage on Linux. Null where it can't update itself.
String? packageKind() {
  if (Platform.isAndroid) return 'android';
  if (Platform.isWindows) {
    final folder = File(Platform.resolvedExecutable).parent.path;
    return File('$folder\\unins000.exe').existsSync() ? 'windows-setup' : 'windows-zip';
  }
  if (Platform.isLinux) return Platform.environment['APPIMAGE'] == null ? null : 'linux';
  if (Platform.isMacOS) return 'macos';
  return null;
}

/// The Android package built for this device's processor alone, by the one Android says the
/// system runs first (MainActivity's primaryAbi): 'android-arm64', 'android-arm' or
/// 'android-x64'. Null for any other, or when Android doesn't say.
Future<String?> androidAbiKind() async =>
    abiKind(await _android.invokeMethod<String>('primaryAbi'));

@visibleForTesting
String? abiKind(String? abi) => switch (abi) {
  'arm64-v8a' => 'android-arm64',
  'armeabi-v7a' => 'android-arm',
  'x86_64' => 'android-x64',
  _ => null,
};

const _android = MethodChannel('watcher/android');
// The installer's answers arrive on their own channel: "watcher/android" already has its one
// Dart handler, in lib/android/host.dart.
const _installs = MethodChannel('watcher/install');

/// Installs a checked package the way this system does.
Future<Installed?> installPackage(File package) async {
  if (Platform.isAndroid) {
    final said = await _android.invokeMethod<String>('installApk', {'path': package.path});
    return switch (said) {
      'permission' => const Installed(
        'Allow installs from Watcher on the screen that opened, then come back and tap Install.',
        waiting: true,
      ),
      // No such screen on this device (some TVs).
      'permission-manual' => const Installed(
        'Allow Watcher to install apps in Android’s settings: Apps, Special app access, Install '
        'unknown apps (on a TV: Device Preferences, Security & restrictions, Unknown sources). '
        'Then come back and tap Install.',
        waiting: true,
      ),
      'started' => const Installed(
        'Android is installing the update. Confirm it if asked.',
        waiting: true,
      ),
      _ => const Installed('Android couldn’t start the update. Try again.'),
    };
  }
  if (Platform.isWindows) return _installWindows(package);
  if (Platform.isLinux) return _installLinux(package);
  if (Platform.isMacOS) {
    await Process.run('open', [package.path]);
    return const Installed(
      'Drag Watcher into Applications in the window that opened, replacing the old one.',
      waiting: true,
    );
  }
  return const Installed('This system can’t update itself.');
}

String _quoted(String s) => psQuoted(s);

/// [s] as a PowerShell string taken as it is. PowerShell ends a single-quoted string at any of
/// its five single quotes, the typewriter one and the curly ones (‘ ’ ‚ ‛) a user name or folder
/// may hold, and each is written twice to stand for itself. Nothing else is special inside one.
@visibleForTesting
String psQuoted(String s) =>
    "'${s.replaceAllMapped(RegExp('[\'\u2018\u2019\u201A\u201B]'), (m) => '${m[0]}${m[0]}')}'";

/// Whether Windows found a file signed by Watcher and untouched since. Watcher's certificate is
/// its own, not one Windows trusts, so an intact file says UnknownError (its chain ends in a root
/// that isn't trusted) rather than Valid. A file changed after signing says HashMismatch and
/// still names the signer, so the signer alone proves nothing.
bool signedByWatcher(String status, String thumbprint) =>
    (status == 'Valid' || status == 'UnknownError') &&
    thumbprint.trim().toUpperCase() == windowsSigner;

// The files the release signs (tool/package-windows.ps1).
const _ownFiles = {'watcher.exe', 'watcher-torrent.exe', 'libmpv-2.dll'};

/// Whether an unpacked update may go in, from one "status|thumbprint|path" line for each .exe
/// and .dll in it. Watcher's own files, and any program at all, must be signed by Watcher; any
/// other library that carries a signature (Microsoft's runtime) must be intact. Flutter's and
/// the plugins' libraries aren't signed by anyone, and the Dart code (data/app.so) can't be, so
/// for those the package's sha256 from the service is the only check.
bool unpackedSigned(List<String> lines) {
  var main = false;
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final [status, thumbprint, path, ...] = [...line.trim().split('|'), '', '', ''];
    final name = path.split(RegExp(r'[\\/]')).last.toLowerCase();
    if (name == 'watcher.exe') main = true;
    if (_ownFiles.contains(name) || name.endsWith('.exe')) {
      if (!signedByWatcher(status, thumbprint)) return false;
    } else if (!const {'NotSigned', 'Valid', 'UnknownError'}.contains(status)) {
      return false;
    }
  }
  return main;
}

// What Windows says of the signature of [path], or of every .exe and .dll in it when it's a
// folder: one "status|thumbprint|path" line each. Null if PowerShell failed.
Future<List<String>?> _signatures(String path, {bool folder = false}) async {
  final files = folder
      // (-Include doesn't filter alongside -LiteralPath, so the endings are picked out after.)
      ? 'Get-ChildItem -LiteralPath ${_quoted(path)} -Recurse -File | '
            r"Where-Object { $_.Extension -in '.exe', '.dll' }"
      : 'Get-Item -LiteralPath ${_quoted(path)}';
  final found = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    '$files | ForEach-Object { '
        r'$s = Get-AuthenticodeSignature -LiteralPath $_.FullName; '
        r'"$($s.Status)|$($s.SignerCertificate.Thumbprint)|$($_.FullName)" }',
  ]);
  if (found.exitCode != 0) return null;
  return [
    for (final line in (found.stdout as String).split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}

Future<bool> _signedByWatcher(String path) async {
  final lines = await _signatures(path);
  if (lines == null || lines.length != 1) return false;
  final [status, thumbprint, ...] = [...lines.single.split('|'), '', ''];
  return signedByWatcher(status, thumbprint);
}

const _unsigned = Installed('The update isn’t signed by Watcher, so it wasn’t installed.');

/// What has to be saved before Watcher quits to update itself (main.dart sets it): the same
/// save closing the window waits for, so a change made just before goes to the account and
/// to disk first.
Future<void> Function()? beforeQuit;

Future<void> _saveFirst() async {
  try {
    await beforeQuit?.call().timeout(const Duration(seconds: 4));
  } on Object {
    // Updated anyway: the change goes with the next start.
  }
}

// No helper script: a hidden PowerShell started as Watcher closes didn't reliably run, and the
// update never happened. An installed copy starts the signed installer itself and closes; the
// installer closes anything still holding Watcher's files, puts the new version in, and opens it.
// A copy unpacked by hand swaps its own files: Windows lets a running program's files be
// renamed, so each old one steps aside as *.old, the new one takes its name, and the new Watcher
// waits for this one to close, then clears the old ones away.
Future<Installed?> _installWindows(File package) async {
  final exe = Platform.resolvedExecutable;
  final folder = File(exe).parent.path;
  if (package.path.endsWith('.exe')) {
    if (!await _signedByWatcher(package.path)) return _unsigned;
    // Before the installer starts, as it closes anything still holding Watcher's files.
    await _saveFirst();
    await Process.start(package.path, const [
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/CLOSEAPPLICATIONS',
    ], mode: ProcessStartMode.detached);
    exit(0);
  }
  final unpacked = '${package.parent.path}\\unpacked';
  final result = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    'Remove-Item -LiteralPath ${_quoted(unpacked)} -Recurse -Force -ErrorAction SilentlyContinue; '
        'Expand-Archive -LiteralPath ${_quoted(package.path)} -DestinationPath ${_quoted(unpacked)} -Force',
  ]);
  final source = Directory('$unpacked\\Watcher');
  if (result.exitCode != 0 || !source.existsSync()) {
    return const Installed('The update couldn’t be unpacked. Try again.');
  }
  final signatures = await _signatures(source.path, folder: true);
  if (signatures == null || !unpackedSigned(signatures)) return _unsigned;
  if (!swapInto(source, folder)) {
    return const Installed(
      'Watcher couldn’t replace its own files. Install the new version by hand.',
    );
  }
  await _saveFirst();
  await Process.start(exe, ['--after-update', '$pid'], mode: ProcessStartMode.detached);
  exit(0);
}

/// Puts the files of [source] into [folder], moving any it replaces aside as *.old (which works
/// even for the running program's own files). If one can't be put in, everything moved is put
/// back and it says false.
bool swapInto(Directory source, String folder) {
  final moved = <String>[];
  final added = <String>[];
  try {
    for (final entry in source.listSync(recursive: true).whereType<File>()) {
      final target = '$folder${entry.path.substring(source.path.length)}';
      File(target).parent.createSync(recursive: true);
      if (File(target).existsSync()) {
        final old = File('$target.old');
        if (old.existsSync()) old.deleteSync();
        File(target).renameSync(old.path);
        moved.add(target);
      } else {
        added.add(target);
      }
      entry.copySync(target);
    }
    return true;
  } on FileSystemException {
    for (final target in [...moved, ...added]) {
      try {
        if (File(target).existsSync()) File(target).deleteSync();
        if (moved.contains(target)) File('$target.old').renameSync(target);
      } on FileSystemException {
        // Left as it is.
      }
    }
    return false;
  }
}

/// After an update of a copy unpacked by hand, the files it replaced (*.old) go.
Future<void> clearReplacedFiles() async {
  if (!Platform.isWindows) return;
  final folder = Directory(File(Platform.resolvedExecutable).parent.path);
  try {
    await for (final f in folder.list(recursive: true)) {
      if (f is File && f.path.endsWith('.old')) await f.delete().catchError((Object _) => f);
    }
  } on FileSystemException {
    // Next start.
  }
}

// The AppImage is one file: the new one goes in beside it, takes its name, and opens.
Future<Installed?> _installLinux(File package) async {
  final current = Platform.environment['APPIMAGE'];
  if (current == null) return const Installed('Only the AppImage can update itself.');
  final next = '${File(current).parent.path}/.watcher-update.AppImage';
  try {
    await package.copy(next);
    await Process.run('chmod', ['755', next]);
    await File(next).rename(current);
  } on FileSystemException {
    return const Installed(
      'Watcher can’t write to the folder its AppImage is in. Move it to a folder of yours.',
    );
  }
  await _saveFirst();
  // The new copy waits for this one to close, as only one copy runs at a time.
  await Process.start(current, ['--after-update', '$pid'], mode: ProcessStartMode.detached);
  exit(0);
}

/// The service, as the source of updates.
class ServiceUpdates implements UpdateSource {
  ServiceUpdates(this.ask, this.open, {this.idle = const Duration(seconds: 30), this.fullSpeed});

  final bool Function()? fullSpeed;

  // GETs a path, signed in: the answer's data, or null.
  final Future<Map<String, dynamic>?> Function(String path) ask;
  // Opens a signed-in GET for a path, with extra headers.
  final Future<HttpClientResponse> Function(String path, Map<String, String> headers) open;
  // How long the connection may go quiet (a phone losing its signal) before the fetch stops,
  // to carry on from where it was at the next try.
  final Duration idle;

  @override
  Future<Map<String, dynamic>?> latest() => ask('/v1/update');

  // Keep a contiguous, resumable prefix even if later ranges finish first. Probe
  // support with one part before opening a batch of at most 8 MiB.
  Future<void> fetchPackage(UpdateFile file, File to, void Function(int) progress) async {
    const chunk = 2 * 1024 * 1024;
    var done = await to.exists() ? await to.length() : 0;
    if (fullSpeed?.call() != true || file.size - done < chunk * 4) {
      return fetch(file.name, to, progress);
    }
    final path = '/v1/update/file?name=${Uri.encodeQueryComponent(file.name)}';
    Future<Uint8List?> read(int start) async {
      final end = min(start + chunk, file.size) - 1;
      final response = await open(path, {
        HttpHeaders.rangeHeader: 'bytes=$start-$end',
        HttpHeaders.acceptEncodingHeader: 'identity',
      }).timeout(idle);
      if (response.statusCode != 206 ||
          response.headers.value(HttpHeaders.contentRangeHeader) != 'bytes $start-$end/${file.size}') {
        await response.listen(null).cancel();
        if (response.statusCode == 200 || response.statusCode == 416) return null;
        throw HttpException('Invalid update range (HTTP ${response.statusCode})');
      }
      final bytes = Uint8List(end - start + 1);
      var at = 0;
      await for (final data in response.timeout(idle)) {
        if (at + data.length > bytes.length) throw const HttpException('Oversized update range');
        bytes.setRange(at, at + data.length, data);
        at += data.length;
      }
      if (at != bytes.length) throw const HttpException('Incomplete update range');
      return bytes;
    }

    var next = done;
    final output = await to.open(mode: FileMode.append);
    try {
      var width = 1;
      while (next < file.size && fullSpeed?.call() == true) {
        final parts = await Future.wait([
          for (var i = 0; i < width && next < file.size; i++, next += chunk) read(next),
        ]);
        if (parts.contains(null)) break;
        for (final bytes in parts.nonNulls) {
          await output.writeFrom(bytes);
          done += bytes.length;
          progress(done);
        }
        width = 4;
      }
    } finally {
      await output.close();
    }
    if (done < file.size) await fetch(file.name, to, progress);
  }

  @override
  Future<void> fetch(String name, File to, void Function(int have) progress) async {
    final have = await to.exists() ? await to.length() : 0;
    final response = await open('/v1/update/file?name=${Uri.encodeQueryComponent(name)}', {
      if (have > 0) HttpHeaders.rangeHeader: 'bytes=$have-',
    }).timeout(idle);
    if (response.statusCode != 200 && response.statusCode != 206) {
      await response.drain<void>();
      throw HttpException('The update answered ${response.statusCode}');
    }
    var done = response.statusCode == 206 ? have : 0;
    final sink = to.openWrite(mode: done > 0 ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in response.timeout(idle)) {
        sink.add(chunk);
        done += chunk.length;
        progress(done);
      }
    } finally {
      await sink.close();
    }
  }
}

/// "v1.2.3" or "1.2.3+4" -> "1.2.3".
String _clean(String tag) {
  var v = tag.trim();
  if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
  return v.split('+').first;
}

/// Whether version [a] is newer than [b]. Compares the dotted numbers; a version with a
/// pre-release part ("1.2.0-beta.1") is older than the same version without one.
bool isNewer(String a, String b) {
  List<int> numbers(String v) =>
      _clean(v).split('-').first.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = numbers(a), y = numbers(b);
  for (var i = 0; i < 3; i++) {
    final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
    if (p != q) return p > q;
  }
  final preA = _clean(a).contains('-'), preB = _clean(b).contains('-');
  return preB && !preA;
}
