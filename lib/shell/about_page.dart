// About Watcher: its version, the LGPL engine and where its source is, credits for the film
// data and art (in MoviePedia's words), and Flutter's licence page.
import 'package:flutter/material.dart' show showLicensePage;
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../browse/browse_page.dart' show Intro, PageHeading;
import '../design/tap.dart';
import '../design/tokens.dart';
import '../home/widgets.dart' show LinkButton;
import 'update_check.dart' show releasesPage;

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, this.version});

  // Stands in for the installed version in tests.
  final String? version;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  String version = '';

  @override
  void initState() {
    super.initState();
    version = widget.version ?? '';
    if (widget.version == null) {
      PackageInfo.fromPlatform().then((info) {
        if (mounted) setState(() => version = info.version);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = gutter(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeading(title: 'About Watcher', intro: Intro(version.isEmpty ? '' : 'Version $version')),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: g),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Part(
                    title: 'Playback',
                    children: [
                      const _Line(
                        'Video plays through FFmpeg and mpv, used under the GNU Lesser General '
                        'Public License, version 2.1 or later. Their source, with the recipes to '
                        'rebuild them or put in your own build, comes with every release.',
                      ),
                      LinkButton(label: 'Engine sources', onTap: () => openLink(releasesPage)),
                    ],
                  ),
                  const _Part(
                    title: 'Film data and images',
                    children: [
                      _Line('Information courtesy of IMDb (www.imdb.com). Used with permission.'),
                      _Line(
                        'Art from TMDB (www.themoviedb.org). This product uses the TMDB API but is '
                        'not endorsed or certified by TMDB.',
                      ),
                      _Line(
                        'Anime from the anime offline database '
                        '(github.com/manami-project/anime-offline-database), under the ODbL.',
                      ),
                    ],
                  ),
                  _Part(
                    title: 'Licences',
                    children: [
                      const _Line('Everything Watcher is built with, and the terms it comes under.'),
                      const SizedBox(height: Space.s2),
                      FilterButton(
                        label: 'Licences',
                        onTap: () => showLicensePage(
                          context: context,
                          applicationName: 'Watcher',
                          applicationVersion: version,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Part extends StatelessWidget {
  const _Part({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: textStyle(size: 22, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s4),
        Container(height: 1, color: Tone.rule),
        const SizedBox(height: Space.s4),
        ...children,
      ],
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Space.s2),
    child: Text(text, style: textStyle(color: Tone.silver)),
  );
}
