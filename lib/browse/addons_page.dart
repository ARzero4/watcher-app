// Anyone's own add-ons, as src/pages/MyAddons.jsx. They need only a manifest address, and work
// for that account alone.
import 'package:material_ui/material_ui.dart'
    show Icons, InputBorder, InputDecoration, Material, MaterialType, TextField;
import 'package:flutter/widgets.dart';

import '../access/access_client.dart';
import '../app.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../player/menu_parts.dart' show IconBox, RowMenuItem, showRowMenu;
import '../shell/settings_page.dart' show SettingSwitch;
import 'browse_page.dart';

const _offers = {'stream': 'streams', 'subtitles': 'subtitles'};

String _offering(Map<String, dynamic> a) {
  final offers = (a['offers'] as List? ?? const []).map((o) => _offers[o] ?? '$o');
  return 'Offers ${offers.join(' and ')}';
}

const _intro =
    'Add-ons find streams and subtitles for what you watch. Paste a Stremio add-on’s manifest '
    'address and it works straight away, for your account only. Add ones you trust: they see '
    'which titles you look up.';

class AddonsPage extends StatefulWidget {
  const AddonsPage({super.key, this.api, this.inSettings = false});

  // Stands in for the service in tests.
  final Api? api;
  // Shown as one of Settings' sections, beside the others: no heading or margins of its own.
  final bool inSettings;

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
    load();
  }

  // The lists, again from "Try again" after they couldn't be read.
  void load() {
    if (problem.isNotEmpty) setState(() => problem = '');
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

  // The switch moves at once; the list as the service has it comes back after, and puts it back
  // if the change didn't take.
  Future<void> turn(Map<String, dynamic> a) async {
    final on = a['enabled'] == true;
    setState(() => a['enabled'] = !on);
    final res = await post({
      'action': 'change',
      'keys': [a['key'] as String],
      'change': on ? 'off' : 'on',
    });
    if (!take(res) && mounted) setState(() => a['enabled'] = on);
  }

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
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.inSettings) ...[
          Text(
            _intro,
            style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.5),
          ),
          const SizedBox(height: Space.s5),
        ],
        // The box and its button at the one control height, side by side.
        SizedBox(
          height: controlHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _Paste(controller: url, onSubmit: submit),
              ),
              const SizedBox(width: Space.s3),
              _Add(
                label: busy ? 'Adding…' : 'Add',
                enabled: !busy && url.text.trim().isNotEmpty,
                onTap: submit,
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
          // The lists never came: they can be asked for again.
          if (data == null) ...[
            const SizedBox(height: Space.s4),
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                height: controlHeight,
                child: _Add(label: 'Try again', enabled: true, onTap: load),
              ),
            ),
          ],
        ],
        if (mine.isNotEmpty)
          _Part(
            title: 'Yours',
            rows: [
              for (final a in mine)
                _Row(
                  name: a['name'] as String? ?? '',
                  note: checking == a['key']
                      ? 'Checking…'
                      : (a['warnings'] as List?)?.firstOrNull as String? ?? _offering(a),
                  narrow: width <= phoneWidth,
                  // On or off with a switch at the right, on a phone too; Check and Remove wait
                  // behind its "⋯".
                  trailing: [
                    _Switch(
                      name: a['name'] as String? ?? 'Add-on',
                      on: a['enabled'] == true,
                      onTap: () => turn(a),
                    ),
                    IconBox(
                      icon: Icons.more_horiz,
                      label: 'More for ${a['name']}',
                      onTap: () => showRowMenu(
                        context,
                        heading: a['name'] as String? ?? 'Add-on',
                        items: [
                          RowMenuItem(
                            label: 'Check it works',
                            icon: Icons.task_alt,
                            onTap: checking == a['key'] ? null : () => check(a),
                          ),
                          RowMenuItem(
                            label: 'Remove',
                            icon: Icons.delete_outline,
                            onTap: () => change(a['key'] as String, 'remove'),
                          ),
                        ],
                      ),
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
                    FilterButton(label: 'Add', onTap: busy ? null : () => add(r['url'] as String)),
                  ],
                ),
            ],
          ),
        if (site.isNotEmpty)
          _Part(
            title: 'Already on Watcher',
            rows: [
              for (final a in site)
                _Row(name: a['name'] as String, note: _offering(a), narrow: width <= phoneWidth),
            ],
          ),
      ],
    );
    if (widget.inSettings) return body;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const PageHeading(title: 'Add-ons', intro: Intro(_intro)),
          PageColumn(child: body),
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
    padding: const EdgeInsets.symmetric(horizontal: Space.s3),
    alignment: Alignment.centerLeft,
    decoration: BoxDecoration(
      color: Tone.control,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: focus.hasFocus ? Tone.print : Tone.controlEdge),
    ),
    child: Material(
      type: MaterialType.transparency,
      child: ArrowsLeave(
        // On a TV the keyboard waits for OK, so the remote can move past the box.
        child: OkToType(
          focusNode: focus,
          builder: (focus, readOnly) => TextField(
            controller: widget.controller,
            focusNode: focus,
            readOnly: readOnly,
            showCursor: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => widget.onSubmit(),
            cursorColor: Tone.print,
            cursorWidth: 1,
            style: textStyle(size: TypeSize.fs15, height: 1.3),
            decoration: InputDecoration(
              isCollapsed: true,
              border: InputBorder.none,
              hintText: 'https://…/manifest.json',
              hintStyle: textStyle(size: TypeSize.fs15, height: 1.3, color: Tone.silver),
            ),
          ),
        ),
      ),
    ),
  );
}

// A FilterButton that takes the height it's given (the control height), beside the address box.
class _Add extends StatelessWidget {
  const _Add({required this.label, required this.onTap, required this.enabled});

  final String label;
  final VoidCallback onTap;
  // Drawn faded while there's nothing to add or it's adding; still pressable (doing nothing),
  // so a remote's focus stays on it rather than dropping when it starts.
  final bool enabled;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: () {
      if (enabled) onTap();
    },
    builder: (_, hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: ease,
      padding: const EdgeInsets.symmetric(horizontal: Space.s4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Tone.control,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: hover && enabled ? Tone.print : Tone.controlEdge),
      ),
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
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

// An add-on's switch: its row's name is what it turns on and off.
class _Switch extends StatelessWidget {
  const _Switch({required this.name, required this.on, required this.onTap});

  final String name;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: name,
    toggled: on,
    builder: (_, _) => SizedBox(
      height: controlHeight,
      child: Center(child: SettingSwitch(on: on)),
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.name,
    required this.note,
    required this.narrow,
    this.actions = const [],
    this.trailing = const [],
  });

  final String name, note;
  final bool narrow;
  // Buttons with words, which go under the name on a phone.
  final List<Widget> actions;
  // Small controls kept at the right of the row on every device.
  final List<Widget> trailing;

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
    final side = [
      for (final (i, t) in trailing.indexed) ...[SizedBox(width: i == 0 ? Space.s4 : Space.s3), t],
    ];
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Space.s3),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Tone.rule)),
      ),
      child: narrow && actions.isNotEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                about,
                const SizedBox(height: Space.s2),
                buttons,
              ],
            )
          : Row(
              children: [
                Expanded(child: about),
                if (actions.isNotEmpty) ...[const SizedBox(width: Space.s6), buttons],
                ...side,
              ],
            ),
    );
  }
}
