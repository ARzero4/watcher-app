// The username last signed in with on this device, so the sign-in page after signing out (or a
// sign-in that ran out) has it filled in, and only the password is asked. Only the name is kept,
// never the password; it goes with Watcher's other files.
import 'dart:io';

class LastUsername {
  LastUsername(this.file);

  LastUsername.at(Directory folder) : file = File('${folder.path}/last-username.txt');

  final File file;

  String? read() {
    try {
      final name = file.readAsStringSync().trim();
      return name.isEmpty || name.length > 64 ? null : name;
    } on Object {
      return null;
    }
  }

  void write(String name) {
    try {
      file.writeAsStringSync(name.trim());
    } on Object {
      // Not kept: the box starts empty next time.
    }
  }
}
