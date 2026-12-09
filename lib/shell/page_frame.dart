// The one rule for a page that is a single column on a computer (Settings, Downloads, Controls,
// Requests): 960 across in the middle of the window, its heading and text starting at the
// column's left, and a few far-off stars in the empty margins either side of it, never behind
// the column itself.
import 'package:flutter/widgets.dart';

import '../browse/browse_page.dart' show CentredPage;
import '../design/stars.dart';
import '../design/tokens.dart';

const singleColumnWidth = 960.0;

class SingleColumnPage extends StatelessWidget {
  const SingleColumnPage({
    super.key,
    required this.seed,
    this.width = singleColumnWidth,
    required this.child,
  });

  // Which stars: each page keeps its own, where they were.
  final int seed;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final page = CentredPage(width: width, child: child);
    final screen = MediaQuery.sizeOf(context);
    final margin = starMargin(screen.width, width);
    if (margin == 0 || !starsWanted(screen)) return page;
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: margin,
          child: StarField(seed: seed),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: margin,
          child: StarField(seed: seed + 1),
        ),
        page,
      ],
    );
  }
}

// How wide the empty margin either side of a centred column is, kept 32 clear of the column;
// none when it's too thin to hold a star away from everything.
double starMargin(double window, double column) {
  final margin = (window - column) / 2 - Space.s8;
  return margin < 96 ? 0 : margin;
}
