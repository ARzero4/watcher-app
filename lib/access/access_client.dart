// The account service at api.abhiman.dev. An account is linked to one PC and one phone, so
// every sign-in says which device this is.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'android_device.dart';
import 'file_vault.dart';
import 'windows_id.dart';

const apiAddress = 'https://api.abhiman.dev';
const _renewEarly = Duration(minutes: 2);

// This machine's own ID, from the system. Only a hash leaves the device.
class ThisDevice {
  const ThisDevice({required this.platform, required this.label, required this.hardware});

  final String platform, label, hardware;

  Map<String, String> toJson() => {'platform': platform, 'label': label, 'hardware': hardware};

  static String hashOf(String raw) =>
      sha256.convert(utf8.encode('watcher-device-v1:${raw.trim().toLowerCase()}')).toString();

  static Future<String> _rawId() async {
    if (Platform.isWindows) {
      final read = windowsMachineGuid();
      if (read != null) return read;
      final found = await Process.run('reg', [
        'query',
        r'HKLM\SOFTWARE\Microsoft\Cryptography',
        '/v',
        'MachineGuid',
      ]);
      return RegExp(r'MachineGuid\s+REG_SZ\s+(\S+)').firstMatch('${found.stdout}')?[1] ?? '';
    }
    if (Platform.isMacOS) {
      final found = await Process.run('ioreg', ['-rd1', '-c', 'IOPlatformExpertDevice']);
      return RegExp(r'"IOPlatformUUID" = "([^"]+)"').firstMatch('${found.stdout}')?[1] ?? '';
    }
    if (Platform.isLinux) {
      for (final path in ['/etc/machine-id', '/var/lib/dbus/machine-id']) {
        final file = File(path);
        if (await file.exists()) return file.readAsString();
      }
    }
    if (Platform.isAndroid) return AndroidDevice.id();
    return '';
  }

  static Future<ThisDevice?> find() async {
    final raw = await _rawId();
    if (raw.trim().isEmpty) return null;
    return ThisDevice(
      platform: Platform.isWindows
          ? 'windows'
          : Platform.isMacOS
          ? 'mac'
          : Platform.isAndroid
          ? 'android'
          : 'linux',
      label: Platform.isAndroid ? await AndroidDevice.model() : Platform.localHostname,
      hardware: hashOf(raw),
    );
  }
}

// Where the renewal token lives, so a restart stays signed in.
abstract class DeviceVault {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

class SecureVault implements DeviceVault {
  // On Linux the keyring is often missing or not running, so a file of our own takes over
  // (see file_vault.dart). So it does on Android when its keystore fails to save (some phones'
  // keystores break after an update or a lock-screen change): the service has already moved on
  // to the new token, and losing it would sign the device out. Elsewhere the system's store is
  // the only one.
  SecureVault({DeviceVault? fallback})
    : _fallback =
          fallback ?? (Platform.isLinux || Platform.isAndroid ? FileVault.standard() : null);

  // On a Mac, the login keychain (as Watcher's Mac app is signed without an Apple Developer
  // profile, which the newer data-protection keychain asks for: there, saving the sign-in failed
  // and every start asked for it again). Plan F17.
  static const _storage = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static const _key = 'watcher-renewal';
  final DeviceVault? _fallback;

  @override
  Future<String?> read() async {
    // The file first: a save the keyring took deletes it, so a file that's there was written
    // after the keyring's copy (the keyring failed that time) and holds the newest token.
    final saved = await _fallback?.read();
    if (saved != null) return saved;
    try {
      return await _storage.read(key: _key);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> write(String value) async {
    final fallback = _fallback;
    if (fallback == null) return _storage.write(key: _key, value: value);
    try {
      await _storage.write(key: _key, value: value);
    } on PlatformException {
      return fallback.write(value);
    } on MissingPluginException {
      return fallback.write(value);
    }
    // The keyring has it, so an older copy in the file goes. One that won't go would be read
    // first next time, so it gets the new token too.
    await fallback.clear();
    if (await fallback.read() != null) await fallback.write(value);
  }

  @override
  Future<void> clear() async {
    final fallback = _fallback;
    if (fallback == null) return _storage.delete(key: _key);
    await fallback.clear();
    try {
      await _storage.delete(key: _key);
    } on PlatformException {
      // No keyring: the file was the only copy.
    } on MissingPluginException {
      // Likewise.
    }
  }
}

class Answer {
  const Answer({required this.http, this.data = const {}, this.date, this.tag, this.retryAfter});

  // 0 means no connection.
  final int http;
  final Map<String, dynamic> data;
  // The service's clock when it answered, from the Date header.
  final DateTime? date;
  // The answer's ETag: the synced data's, to send back when saving it (If-Match).
  final String? tag;
  // How long the service (or its proxy) asked to wait before trying again (Retry-After).
  final Duration? retryAfter;

  bool get ok => http >= 200 && http < 300;
  bool get passing => http == 0 || http == 429 || http >= 500;
  // The service itself saying this device is signed out, or its account disabled: its own JSON
  // answer, not a proxy's page or a 404 while it's being deployed.
  bool get refused => (http == 401 && code == 'SIGNED_OUT') || (http == 403 && code == 'DISABLED');
  // The service's error, {code, message}; anything else in its place (a proxy's {"error": "…"})
  // says nothing more than the status.
  Map<String, dynamic> get _error => switch (data['error']) {
    final Map<String, dynamic> e => e,
    _ => const {},
  };
  // The device holding the account's place, when the service names it (DEVICE_LIMIT).
  String? get device => _error['device'] is String ? _error['device'] as String : null;
  String? get code => switch (_error['code']) {
    final String c => c,
    _ => null,
  };
  String get message => http == 0
      ? 'Can’t reach Watcher. Check your connection and try again.'
      : switch (_error['message']) {
          final String m => m,
          _ => 'Something went wrong. Try again.',
        };
}

// A Retry-After header's wait: seconds, or a date (measured from the answer's own Date). Null
// when there's none or it can't be read; at most a day.
Duration? retryAfterOf(String? said, DateTime? now) {
  if (said == null) return null;
  final seconds = int.tryParse(said.trim());
  if (seconds != null) return seconds < 0 ? null : Duration(seconds: seconds.clamp(0, 86400));
  try {
    final at = HttpDate.parse(said.trim());
    final wait = at.difference(now ?? DateTime.now());
    return wait.isNegative ? Duration.zero : (wait > const Duration(days: 1) ? null : wait);
  } on Object {
    return null;
  }
}

class Api {
  Api(this.vault, this.device, {this.address = apiAddress, this.app = '', HttpClient? http})
    : http = (http ?? HttpClient())..connectionTimeout = const Duration(seconds: 15);

  final DeviceVault vault;
  final ThisDevice? device;
  final String address;
  // "<version> <platform>", so the admin can see which app each device runs.
  final String app;
  final HttpClient http;
  String? session;
  String? username;
  DateTime? expires;
  Future<Answer>? _renewing;

  static const _wait = Duration(seconds: 30);

  bool get signedIn => session != null;
  Map<String, String> get authHeader => {'authorization': 'Bearer $session'};

  void _sign(HttpClientRequest request) {
    if (session != null) request.headers.set('authorization', 'Bearer $session');
    if (app.isNotEmpty) request.headers.set('x-watcher-app', app);
  }

  // A request the service refuses as signed out is tried once more after a renewal, which
  // covers a session that ran out while the computer slept.
  Future<Answer> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
  }) async {
    final answer = await _send(method, path, body, headers);
    if (answer.http != 401 || session == null || !path.startsWith('/v1/') || _public(path)) {
      return answer;
    }
    final renewed = await renew();
    return renewed.ok ? _send(method, path, body, headers) : answer;
  }

  static bool _public(String path) => const [
    '/v1/signup',
    '/v1/signin',
    '/v1/renew',
    '/v1/reset',
    '/v1/codes/check',
  ].contains(path);

  Future<Answer> _send(
    String method,
    String path,
    Map<String, dynamic>? body, [
    Map<String, String> headers = const {},
  ]) async {
    try {
      final request = await http.openUrl(method, Uri.parse('$address$path'));
      _sign(request);
      headers.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(_wait);
      final text = await response.transform(utf8.decoder).join().timeout(_wait);
      Map<String, dynamic> data = const {};
      try {
        final parsed = jsonDecode(text);
        if (parsed is Map<String, dynamic>) data = parsed;
      } on FormatException {
        // An error page. The status says enough.
      }
      return Answer(
        http: response.statusCode,
        data: data,
        date: response.headers.date,
        tag: response.headers.value(HttpHeaders.etagHeader),
        retryAfter: retryAfterOf(response.headers.value('retry-after'), response.headers.date),
      );
    } on IOException {
      return const Answer(http: 0);
    } on TimeoutException {
      return const Answer(http: 0);
    }
  }

  // A text file from the service, or null if it can't be had.
  Future<String?> text(String path) async {
    try {
      final request = await http.getUrl(Uri.parse('$address$path'));
      _sign(request);
      final response = await request.close().timeout(_wait);
      final body = await response.transform(utf8.decoder).join().timeout(_wait);
      return response.statusCode == 200 ? body : null;
    } on IOException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  // A file from the service, signed in, to read as it arrives. A session that ran out (the
  // computer slept through a renewal) is renewed and the request made once more, as send does.
  Future<HttpClientResponse> open(String path, {Map<String, String> headers = const {}}) async {
    Future<HttpClientResponse> once() async {
      final request = await http.getUrl(Uri.parse('$address$path'));
      _sign(request);
      headers.forEach(request.headers.set);
      return request.close().timeout(_wait);
    }

    final response = await once();
    if (response.statusCode != 401 || session == null) return response;
    await response.drain<void>().catchError((Object _) {});
    await renew();
    return once();
  }

  Future<Answer> _enter(String path, Map<String, dynamic> body) async {
    final answer = await send('POST', path, body: body);
    if (!answer.ok) return answer;
    try {
      await _keep(answer);
    } on Object {
      return _unsaved;
    }
    return answer;
  }

  // The sign-in worked but this device couldn't keep it (no keyring and no machine ID, a full
  // disk), so it would be lost at the next start.
  static const _unsaved = Answer(
    http: 400,
    data: {
      'error': {
        'message': 'This device couldn’t save your sign-in. Free up some space and try again.',
      },
    },
  );

  Future<void> _keep(Answer a) async {
    // The new token is saved before anything uses the session, so a crash can't leave the
    // device holding the old one, which the service would take for a copy.
    await vault.write(a.data['renewal'] as String);
    session = a.data['session'] as String;
    username = a.data['username'] as String?;
    // Timed by the service's own clock, so a computer clock that's off can't make it renew
    // too late or every few seconds.
    final ends = DateTime.fromMillisecondsSinceEpoch(a.data['sessionExpiresAt'] as int);
    expires = DateTime.now().add(ends.difference(a.date ?? DateTime.now()));
  }

  Answer get _noDevice => const Answer(
    http: 400,
    data: {
      'error': {'message': 'This device couldn’t be identified.'},
    },
  );

  Future<Answer> signUp(String invite, String name, String password) async => device == null
      ? _noDevice
      : _enter('/v1/signup', {
          'invite': invite,
          'username': name,
          'password': password,
          'device': device!.toJson(),
        });

  // Whether an invite or reset code is good, before the rest of the form: 'valid' (with
  // 'days' left), 'used', 'expired' or 'unknown'. Nothing is used up.
  Future<Answer> checkCode(String code, {bool reset = false}) =>
      send('POST', '/v1/codes/check', body: {'kind': reset ? 'reset' : 'invite', 'code': code});

  Future<Answer> signIn(String name, String password) async => device == null
      ? _noDevice
      : _enter('/v1/signin', {'username': name, 'password': password, 'device': device!.toJson()});

  Future<Answer> reset(String name, String code, String password) async => device == null
      ? _noDevice
      : _enter('/v1/reset', {
          'username': name,
          'code': code,
          'password': password,
          'device': device!.toJson(),
        });

  // Picks up where the last run left off. A refused renewal means signing in again; a
  // passing fault keeps the token for the next try. Only one runs at a time: the service takes
  // a token shown twice for a copy and ends the device's sign-in.
  Future<Answer> renew() => _renewing ??= _renew().whenComplete(() => _renewing = null);

  Future<Answer> _renew() async {
    final renewal = await vault.read();
    if (renewal == null || device == null) return const Answer(http: 401);
    // The current session keeps working for other requests while this one is out.
    final answer = await _send('POST', '/v1/renew', {
      'renewal': renewal,
      'hardware': device!.hardware,
    });
    if (answer.ok) {
      try {
        await _keep(answer);
      } on Object {
        // Not saved: a passing fault, tried again later, rather than an error for the caller.
        return const Answer(http: 0);
      }
      return answer;
    }
    // Only the service's own refusal ends the sign-in. Anything else (a proxy's 403, a 404 while
    // the service is deployed) is a passing fault, and the token is kept for the next try.
    if (!answer.refused) return answer.passing ? answer : const Answer(http: 0);
    final had = session != null;
    await forget();
    // Refused while the app was signed in (a request found the session had run out): the app
    // goes back to the sign-in page now, not at the next timed renewal.
    if (had) refusal.value = answer;
    return answer;
  }

  // The last renewal the service refused while this device was signed in; main.dart listens.
  final refusal = ValueNotifier<Answer?>(null);

  Duration get renewIn {
    final left = (expires ?? DateTime.now()).difference(DateTime.now()) - _renewEarly;
    return left.isNegative ? const Duration(seconds: 30) : left;
  }

  Future<void> forget() async {
    session = null;
    username = null;
    expires = null;
    await vault.clear();
  }

  // A new password, after the current one. This device stays signed in, with a new session;
  // every other device signed in to the account has to sign in again.
  Future<Answer> changePassword(String current, String password) =>
      _enter('/v1/password', {'current': current, 'password': password});

  Future<void> signOut() async {
    await send('POST', '/v1/signout');
    await forget();
  }
}
