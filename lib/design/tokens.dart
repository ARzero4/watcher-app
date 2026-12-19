// The site's design values (src/styles/tokens.css), kept under the same names.
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/widgets.dart';

abstract final class Tone {
  static const screen = Color(0xFF000000);
  static const rule = Color(0xFF3A3A38);
  static const ruleStrong = Color(0xFF4A4A4A);
  static const silver = Color(0xFFA6A6A0);
  static const print = Color(0xFFECEAE4);

  static const logoInk = Color(0xFFFFF4E2);
  static const logoEye = Color(0xFFFFFFFF);
  static const logoGlow = Color.fromRGBO(255, 226, 178, 0.32);

  static const surface1 = Color(0xFF0C0C0B);
  static const surface1Glass = Color.fromRGBO(12, 12, 11, 0.82);
  static const surface2 = Color(0xFF1A1A19);
  static const surface3 = Color(0xFF222220);

  static const control = Color(0xFF2A2A27);
  static const controlHover = Color(0xFF34342F);
  static const controlEdge = Color(0xFF6B6B64);
  static const onSelected = Color(0xFF0B0B0A);
  static const onSelectedQuiet = Color(0xFF55554F);
  static const edgeTop = Color.fromRGBO(255, 255, 255, 0.1);
  static const edgeSide = Color.fromRGBO(255, 255, 255, 0.05);
  static const veil = Color.fromRGBO(0, 0, 0, 0.6);
}

abstract final class Face {
  static const display = 'Big Shoulders Display';
  static const text = 'Libre Franklin';
}

abstract final class TypeSize {
  static const fs13 = 13.0;
  static const fs15 = 15.0;
  static const fs17 = 17.0;
  static const fs21 = 21.0;
  static const fs28 = 28.0;
  static const fs42 = 42.0;
  static const fs64 = 64.0;
}

abstract final class Space {
  static const s1 = 4.0;
  static const s2 = 8.0;
  static const s3 = 12.0;
  static const s4 = 16.0;
  static const s5 = 20.0;
  static const s6 = 24.0;
  static const s8 = 32.0;
  static const s10 = 40.0;
  static const s12 = 48.0;
  static const s16 = 64.0;
  static const s24 = 96.0;
}

const ease = Cubic(0.2, 0.7, 0.2, 1);

// --edge and --gutter.
double edge(double width) => (width * 0.04).clamp(16, 64);
double gutter(double width) => max(edge(width), (width - 1600) / 2);

// From this wide, a computer's header sits in the middle of the window (header.dart).
const centredFrom = 1280.0;

// A shelf's or a section's heading: 30 on a wide window, smaller as it narrows, 20 on a phone,
// 28 on a TV. Bold (a little less on a phone) and a little tight, the same white as the rest.
double headingSize(double width) => onTv
    ? 28
    : width <= phoneWidth
    ? 20
    : (width * 0.021).clamp(24.0, 30.0);

TextStyle headingStyle(double width) {
  final size = headingSize(width);
  return textStyle(
    size: size,
    weight: width <= phoneWidth && !onTv ? 600 : 700,
    height: 1.2,
  ).copyWith(letterSpacing: size * -0.015);
}

// Where a window gets the phone's pages. The computer's header works out for itself where its
// links need a second row (Header.fitsOneRow).
const phoneWidth = 720.0;

// Set once at start: a TV gets the computer's pages at a TV's size, and the remote's keys.
bool onTv = false;

// Where a computer runs Watcher (not a phone, tablet or TV). There's no iOS build: Android is the
// only one that isn't.
bool get onComputer => !Platform.isAndroid;
// A phone or a tablet, not a TV.
bool handheld = false;

// A device whose graphics chip and memory can't carry a computer's effects every frame: an Android
// phone, tablet or TV (lowMemory, set at start, marks boxes with little memory). Blurs over moving
// things, full-screen masks, long trails and the like are left out or made lighter there.
bool get lowPower => Platform.isAndroid || lowMemory;
// Set at start from Engine.lowMemory (under about 1.5 GB of memory).
bool lowMemory = false;

// Whether Watcher tells of new episodes here: only on an Android phone or tablet, where its daily
// job runs (android/host.dart), never on a TV or a computer. Notify on a series and Settings' New
// episodes show only then.
bool get notifies => notifiesHere ?? (Platform.isAndroid && !onTv);
// Stands in for the device (tests).
@visibleForTesting
bool? notifiesHere;

// Whether a screen this size gets the phone's pages: a narrow window, or a phone or small tablet
// turned sideways, whose short side is still a phone's. Never a TV, whose short side is small in
// points but seen from across the room.
bool phoneLayout(Size size) =>
    !onTv && (size.width <= phoneWidth || (handheld && size.shortestSide < 600));

TextStyle textStyle({
  double size = TypeSize.fs17,
  int weight = 400,
  Color color = Tone.print,
  double height = 1.6,
}) => TextStyle(
  fontFamily: Face.text,
  fontSize: size,
  fontVariations: [FontVariation.weight(weight.toDouble())],
  color: color,
  height: height,
  leadingDistribution: TextLeadingDistribution.even,
  decoration: TextDecoration.none,
);

// WCAG's contrast ratio between two opaque colours: 4.5 is the least for small text, 3 for large.
double contrastRatio(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}
