// My list, as src/pages/MyList.jsx.
import 'package:flutter/material.dart';

import '../app.dart';
import '../data/catalogue.dart' as data;
import '../shell/router.dart';
import 'browse_page.dart';

class MyListPage extends StatefulWidget {
  const MyListPage({super.key, required this.router});

  final AppRouter router;

  @override
  State<MyListPage> createState() => _MyListPageState();
}

class _MyListPageState extends State<MyListPage> {
  @override
  void initState() {
    super.initState();
    app.store.addListener(refresh);
  }

  @override
  void dispose() {
    app.store.removeListener(refresh);
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final movies = <data.Title>[for (final slug in app.store.list) ?app.catalogue.title(slug)];
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: PageHeading(
            title: 'My list',
            intro: Intro(
              movies.isEmpty ? 'Nothing saved yet.' : 'Saved to your account.',
              action: movies.isEmpty ? 'Browse everything' : null,
              onAction: () => widget.router.go('/all'),
            ),
          ),
        ),
        IndexSliver(
          movies: movies,
          router: widget.router,
          empty: 'Choose "Add to my list" on any title and it will appear here.',
        ),
      ],
    );
  }
}
