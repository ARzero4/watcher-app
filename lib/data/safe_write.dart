// A settings or list file, written beside the old copy and swapped in, so a crash or a full disk
// can't leave half a file. Returns false if it couldn't be written; the caller keeps what it has
// in memory and the next change tries again.
import 'dart:io';

// A disk-full error, as Linux, Android and macOS (28) and Windows (112, or 39 on some drives)
// number it.
bool diskFull(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 28 || code == 112 || code == 39;
}

bool writeSafely(File file, String text) {
  try {
    final next = File('${file.path}.new')..writeAsStringSync(text, flush: true);
    next.renameSync(file.path);
    return true;
  } on FileSystemException {
    return false;
  }
}

// The same, away from the screen's thread, for a file written often (the list and progress).
// [aside]: the name the new copy is written under first, apart from writeSafely's, so the two
// never write the same one at once. [still]: asked once it's written; false when a newer copy
// was saved meanwhile, which then stands (this one is left aside, true is returned).
Future<bool> writeSafelyAsync(
  File file,
  String text, {
  String aside = '.new',
  bool Function()? still,
}) async {
  try {
    final next = await File('${file.path}$aside').writeAsString(text, flush: true);
    if (still != null && !still()) return true;
    await next.rename(file.path);
    return true;
  } on FileSystemException {
    return false;
  }
}
