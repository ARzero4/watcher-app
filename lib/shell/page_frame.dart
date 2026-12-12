// The one rule for a page that is a single column on a computer (Settings, Downloads, Controls):
// 960 across in the middle of the window, its heading and text starting at the
// column's left, and a few far-off stars in the black beside the column and under a short page,
// never behind the column itself.
import 'package:flutter/widgets.dart';

import '../browse/browse_page.dart' show CentredPage;
import '../design/stars.dart';
import '../design/tokens.dart';
import 'header.dart' show phoneNavHeight;

const singleColumnWidth = 960.0;

class SingleColumnPage extends StatelessWidget {
  const SingleColumnPage({super.key, this.width = singleColumnWidth, required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => CentredPage(width: width, stars: true, child: child);
}

// A phone's page with stars in the black under it, down to the window's foot, when it's short
// (Settings' pages).
class StarsUnder extends StatelessWidget {
  const StarsUnder({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => StarField(
    fill: true,
    fillReserve:
        MediaQuery.paddingOf(context).bottom +
        (phoneLayout(MediaQuery.sizeOf(context)) ? phoneNavHeight : 0),
    alignment: Alignment.topLeft,
    child: SizedBox(width: double.infinity, child: child),
  );
}
