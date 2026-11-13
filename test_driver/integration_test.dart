// Runs an on-device test through `flutter drive`, which (unlike `flutter test`) passes Gradle
// project properties, e.g. media_kit's Android engine instead of Watcher's own
// (integration_test/engine_test.dart):
//   flutter drive --driver test_driver/integration_test.dart \
//     --target integration_test/engine_test.dart -d <device> -P watcherEngine=media_kit
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
