// The licences of what Watcher ships besides Dart packages: the playback engine (our LGPL
// libmpv and the libraries inside it), the two fonts, the torrent helper's Rust crates and the
// picture enhancement's shaders.
// Their texts are in assets/licences/ and show on Flutter's licence page with the rest.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Each file in assets/licences/ and the names it is listed under. A test checks that every
/// file there is listed here.
const licenceFiles = <String, String>{
  'ffmpeg.txt': 'FFmpeg',
  'mpv.txt': 'mpv',
  'libplacebo.txt': 'libplacebo',
  'libass.txt': 'libass',
  'dav1d.txt': 'dav1d',
  'harfbuzz.txt': 'HarfBuzz',
  'fribidi.txt': 'FriBidi',
  'freetype.txt': 'FreeType',
  'zlib.txt': 'zlib',
  // The desktop engine's network backend (engine/windows.Dockerfile, linux.Dockerfile,
  // macos/build.sh); OpenSSL is in the Windows, Mac and Android engines.
  'curl.txt': 'curl',
  'nghttp2.txt': 'nghttp2',
  'ngtcp2.txt': 'ngtcp2',
  'nghttp3.txt': 'nghttp3',
  'openssl.txt': 'OpenSSL',
  // Android's engine only (engine/android.Dockerfile), for FFmpeg's DASH demuxer.
  'libxml2.txt': 'libxml2',
  'winpthreads.txt': 'winpthreads (mingw-w64)',
  'big-shoulders-display.txt': 'Big Shoulders Display',
  'libre-franklin.txt': 'Libre Franklin',
  'rust-crates.txt': 'watcher-torrent',
  // The picture enhancement's shaders (assets/shaders/anime4k).
  'anime4k.txt': 'Anime4K',
  // The controller layouts inside the gamepads package (lib/input/controller.dart).
  'sdl-gamecontrollerdb.txt': 'SDL_GameControllerDB',
};

// rust-crates.txt holds one licence per crate group, between lines of 78 "=" signs
// (tool/package-sources.ps1 -RustNotices writes it).
final _separator = RegExp(r'\n={78}\n');

const _folder = 'assets/licences';

bool _registered = false;

/// Adds the texts in assets/licences/ to [LicenseRegistry]. Call once at start-up; later calls
/// do nothing.
void registerLicences([AssetBundle? bundle]) {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() => licenceEntries(bundle ?? rootBundle));
}

/// The entries [registerLicences] adds, read from [bundle].
Stream<LicenseEntry> licenceEntries(AssetBundle bundle) async* {
  for (final MapEntry(key: file, value: name) in licenceFiles.entries) {
    // A Windows checkout may have turned the line ends into CRLF.
    final text = (await bundle.loadString('$_folder/$file', cache: false)).replaceAll('\r\n', '\n');
    for (final part in text.split(_separator)) {
      if (part.trim().isNotEmpty) yield LicenseEntryWithLineBreaks([name], part.trim());
    }
  }
}
