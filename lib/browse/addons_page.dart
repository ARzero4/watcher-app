// Anyone's own add-ons, as src/pages/MyAddons.jsx. They need only a manifest address, and work
// for that account alone.
import 'package:material_ui/material_ui.dart'
    show InputBorder, InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/widgets.dart';

import '../access/access_client.dart';
import '../app.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import 'browse_page.dart';

const _offers = {'stream': 'streams', 'subtitles': 'subtitles'};

String _offering(Map<String, dynamic> a) {
  final offers = (a['offers'] as List? ?? const []).map((o) => _offers[o] ?? '$o');
  return 'Offers ${offers.join(' and ')}';
}

class AddonsPage extends StatefulWidget {
  const AddonsPage({super.key, this.api});

  // Stands in for the service in tests.
  final Api? api;

  @override
  State<AddonsPage> createState() => _AddonsPageState();
}

class _AddonsPageState extends State<AddonsPage> {
  final url = TextEditingController();
  Map<String, dynamic>? data;
  bool busy = false;
  String problem = '';
  String checking = '';

  Api get api => widget.api ?? app.api;

  @override
  void initState() {
    super.initState();
    url.addListener(() => setState(() {}));
    api.send('GET', '/v1/addons').then(take);
  }

  @override
  void dispose() {
    url.dispose();
    super.dispose();
  }

  bool take(Answer res) {
    if (!mounted) return false;
    setState(() {
      if (res.ok) data = res.data;
      problem = res.ok ? (res.data['notice'] as String? ?? '') : res.message;
    });
    return res.ok;
  }

  Future<Answer> post(Map<String, dynamic> body) => api.send('POST', '/v1/addons', body: body);

  Future<void> add(String address) async {
    setState(() => busy = true);
    if (take(await post({'action': 'add', 'url': address})) && address == url.text.trim()) {
      url.clear();
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> change(String key, String value) async => take(
    await post({
      'action': 'change',
      'keys': [key],
      'change': value,
    }),
  );

  Future<void> check(Map<String, dynamic> a) async {
    final key = a['key'] as String;
    setState(() => checking = key);
    final res = await post({'action': 'check', 'key': key});
    if (take(res) && res.data['notice'] != null) {
      setState(() => problem = '${a['name']}: ${res.data['notice']}');
    }
    if (mounted) setState(() => checking = '');
  }

  List<Map<String, dynamic>> part(String name) =>
      ((data?[name] as List?) ?? const []).cast<Map<String, dynamic>>();

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final mine = part('mine');
    final extras = part('recommended').where((r) => r['installed'] != true).toList();
    final site = part('site');
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const PageHeading(
            title: 'Add-ons',
            intro: Intro(
              'Add-ons find streams and subtitles for what you watch. Paste a Stremio add-on’s '
              'manifest address and it works straight away, for your account only. Add ones you '
              'trust: they see which titles you look up.',
            ),
          ),
          PageColumn(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The button stands as tall as the box, whatever the text size.
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _Paste(controller: url, onSubmit: submit),
                      ),
                      const SizedBox(width: Space.s3),
                      _Add(
                        label: busy ? 'Adding…' : 'Add',
                        onTap: busy || url.text.trim().isEmpty ? null : submit,
                      ),
                    ],
                  ),
                ),
                // Room kept for the lists while they load, so the page doesn't jump down
                // under the reader when they arrive.
                if (data == null && problem.isEmpty) ...[
                  const SizedBox(height: Space.s8),
                  Text('Loading your add-ons…', style: textStyle(color: Tone.silver)),
                  const SizedBox(height: Space.s24 * 2),
                ],
                if (problem.isNotEmpty) ...[
                  const SizedBox(height: Space.s4),
                  Semantics(liveRegion: true, child: Text(problem, style: textStyle())),
                ],
                if (mine.isNotEmpty)
                  _Part(
                    title: 'Yours',
                    rows: [
                      for (final a in mine)
                        _Row(
                          name: '${a['name']}${a['enabled'] == true ? '' : ' (off)'}',
                          note: (a['warnings'] as List?)?.firstOrNull as String? ?? _offering(a),
                          narrow: width <= phoneWidth,
                          actions: [
                            FilterButton(
                              label: checking == a['key'] ? 'Checking…' : 'Check',
                              onTap: checking == a['key'] ? null : () => check(a),
                            ),
                            FilterButton(
                              label: a['enabled'] == true ? 'Turn off' : 'Turn on',
                              onTap: () =>
                                  change(a['key'] as String, a['enabled'] == true ? 'off' : 'on'),
                            ),
                            FilterButton(
                              label: 'Remove',
                              onTap: () => change(a['key'] as String, 'remove'),
                            ),
                          ],
                        ),
                    ],
                  ),
                if (extras.isNotEmpty)
                  _Part(
                    title: 'Recommended',
                    rows: [
                      for (final r in extras)
                        _Row(
                          name: r['name'] as String,
                          note: r['note'] as String? ?? '',
                          narrow: width <= phoneWidth,
                          actions: [
                            FilterButton(
                              label: 'Add',
                              onTap: busy ? null : () => add(r['url'] as String),
                            ),
                          ],
                        ),
                    ],
                  ),
                if (site.isNotEmpty)
                  _Part(
                    title: 'Already on Watcher',
                    rows: [
                      for (final a in site)
                        _Row(
                          name: a['name'] as String,
                          note: _offering(a),
                          narrow: width <= phoneWidth,
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void submit() {
    final address = url.text.trim();
    if (address.isNotEmpty && !busy) add(address);
  }
}

class _Paste extends StatefulWidget {
  const _Paste({required this.controller, required this.onSubmit});

  final TextEditingController controller;
  final VoidCallback onSubmit;

  @override
  State<_Paste> createState() => _PasteState();
}

class _PasteState extends State<_Paste> {
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(Space.s3),
    // Stretched as tall as the Add button beside it, the text stays in the middle.
    alignment: Alignment.centerLeft,
    decoration: BoxDecoration(
      color: Tone.control,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: focus.hasFocus ? Tone.print : Tone.controlEdge),
    ),
    child: Material(
      type: MaterialType.transparency,
      // Measured at least 48 tall beside the Add button, as the SDK's Material measured a
      // collapsed text box; material_ui measures only the line of text.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Align(
          alignment: Alignment.centerLeft,
          child: ArrowsLeave(
            child: TextField(
              controller: widget.controller,
              focusNode: focus,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => widget.onSubmit(),
              cursorColor: Tone.print,
              cursorWidth: 1,
              style: textStyle(height: 1.3),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'https://…/manifest.json',
                hintStyle: textStyle(height: 1.3, color: Tone.silver),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

// A FilterButton that takes the height it's given, to stand beside the address box.
class _Add extends StatelessWidget {
  const _Add({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      constraints: const BoxConstraints(minHeight: 40),
      padding: const EdgeInsets.symmetric(horizontal: Space.s4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: hover && onTap != null ? Tone.print : Tone.controlEdge),
      ),
      child: Opacity(
        opacity: onTap == null ? 0.5 : 1,
        child: Text(label, style: textStyle(size: TypeSize.fs15, weight: 500, height: 1.2)),
      ),
    ),
  );
}

class _Part extends StatelessWidget {
  const _Part({required this.title, required this.rows});

  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Space.s8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: textStyle(size: 22, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s6),
        Container(height: 1, color: Tone.rule),
        ...rows,
      ],
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.name,
    required this.note,
    required this.narrow,
    this.actions = const [],
  });

  final String name, note;
  final bool narrow;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: textStyle(weight: 600)),
        Text(
          note,
          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
        ),
      ],
    );
    final buttons = Wrap(spacing: Space.s2, runSpacing: Space.s2, children: actions);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: narrow
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                about,
                if (actions.isNotEmpty) ...[const SizedBox(height: Space.s2), buttons],
              ],
            )
          : Row(
              children: [
                Expanded(child: about),
                if (actions.isNotEmpty) ...[const SizedBox(width: Space.s6), buttons],
              ],
            ),
    );
  }
}
