// Development only: pictures of the sign-in screens with the real fonts, saved when
// ACCESS_PICTURES names a folder. Skipped otherwise.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/access/access_screen.dart';

class _Api implements Api {
  @override
  Future<Answer> checkCode(String code, {bool reset = false}) async =>
      const Answer(http: 200, data: {'state': 'valid', 'days': 12});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _out = Platform.environment['ACCESS_PICTURES'];

Future<void> _font(String family, String path) async {
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())));
  await loader.load();
}

void main() {
  setUpAll(() async {
    if (_out == null) return;
    await _font('Big Shoulders Display', 'assets/fonts/BigShouldersDisplay.ttf');
    await _font('Libre Franklin', 'assets/fonts/LibreFranklin.ttf');
    await _font(
      'MaterialIcons',
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    );
  });

  for (final (name, w, h) in [('phone', 390.0, 844.0), ('pc', 1280.0, 860.0)]) {
    testWidgets('pictures, $name', (tester) async {
      tester.view.physicalSize = Size(w, h);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(scaffoldBackgroundColor: Colors.black),
          home: Scaffold(
            body: RepaintBoundary(
              key: key,
              child: ColoredBox(
                color: Colors.black,
                child: AccessScreen(
                  api: _Api(),
                  pointer: ValueNotifier<Offset?>(null),
                  onSignedIn: () {},
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> shot(String part) async {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(() async {
          final box = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await box.toImage();
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File('$_out/access-$name-$part.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      Future<void> press(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.pump();
        await tester.tap(find.text(text));
        await tester.pump();
      }

      await shot('1-signin');
      await press('I have an invite');
      await tester.enterText(find.byType(TextField).first, 'K7QM2HXP9R');
      await shot('2-code-typing');
      await tester.enterText(find.byType(TextField).first, 'K7QM2HXP9RTAW4NC');
      await tester.pump();
      await tester.pump();
      await shot('3-code-valid');
      await press('Continue');
      await tester.enterText(find.byType(TextField).at(0), 'ravi');
      await tester.enterText(find.byType(TextField).at(1), 'correct h');
      await shot('4-account');
    }, skip: _out == null);
  }
}
