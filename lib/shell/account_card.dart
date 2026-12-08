// Settings' Account page: a new password, the titles asked for, the year in review (in December
// and January; Home has a card for it too), and signing out. Who's signed in heads Settings'
// main page (settings_page.dart's AccountLine).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../access/access_client.dart' show Answer;
import '../access/access_screen.dart' show AccessField;
import '../app.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import 'note.dart';
import 'router.dart';
import 'settings_page.dart';
import 'year_page.dart' show yearReviewDue, yearReviewed;

// The service's own rule: at least this many characters.
const _passwordMin = 10;

class AccountCard extends StatelessWidget {
  const AccountCard({super.key, this.router, required this.now});

  final AppRouter? router;
  // Today, which says whether the year in review is offered.
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    void go(String to) => (router ?? RouterScope.of(context))?.go(to);
    return SettingsCard(
      rows: [
        SettingsRow(
          icon: Icons.password,
          title: 'Change password',
          value: 'Your other devices will ask you to sign in again',
          onTap: () => showChangePassword(context),
        ),
        SettingsRow(
          icon: Icons.playlist_add,
          title: 'Requests',
          value: 'Titles you asked for, and what came of them',
          onTap: () => go('/requests'),
        ),
        if (yearReviewDue(now))
          SettingsRow(
            icon: Icons.auto_awesome_outlined,
            title: 'Your ${yearReviewed(now)} in review',
            value: 'Hours, films and series you watched',
            onTap: () => go('/year'),
          ),
        SettingsRow(
          icon: Icons.logout,
          title: 'Sign out',
          value: 'Downloaded films stay on this device',
          onTap: () => _confirmSignOut(context),
        ),
      ],
    );
  }
}

Future<void> _confirmSignOut(BuildContext context) async {
  final yes = await _panel<bool>(
    context,
    (panel) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Sign out?', style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s2),
        Text(
          'Your list and where you stopped stay with your account. Downloaded films stay on '
          'this device.',
          style: textStyle(size: TypeSize.fs15, color: Tone.silver, height: 1.4),
        ),
        const SizedBox(height: Space.s6),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.s3,
          runSpacing: Space.s3,
          children: [
            _Button(label: 'Cancel', onTap: () => Navigator.of(panel).pop(false)),
            _Button(label: 'Sign out', primary: true, onTap: () => Navigator.of(panel).pop(true)),
          ],
        ),
      ],
    ),
  );
  if (yes == true) await app.signOut();
}

Future<void> showChangePassword(BuildContext context) async {
  final changed = await _panel<bool>(context, (_) => PasswordForm(change: app.api.changePassword));
  if (changed != true || !context.mounted) return;
  showNote(context, 'Password changed. Your other devices will ask you to sign in again.');
}

// [change] asks the service (the account's changePassword); tests give their own.
class PasswordForm extends StatefulWidget {
  const PasswordForm({super.key, required this.change});

  final Future<Answer> Function(String current, String password) change;

  @override
  State<PasswordForm> createState() => _PasswordFormState();
}

class _PasswordFormState extends State<PasswordForm> {
  final current = TextEditingController();
  final fresh = TextEditingController();
  bool sending = false;
  String problem = '';

  @override
  void initState() {
    super.initState();
    for (final c in [current, fresh]) {
      c.addListener(() => setState(() => problem = ''));
    }
  }

  @override
  void dispose() {
    current.dispose();
    fresh.dispose();
    super.dispose();
  }

  bool get ready => current.text.isNotEmpty && fresh.text.length >= _passwordMin && !sending;

  Future<void> submit() async {
    if (!ready) return;
    setState(() => sending = true);
    final answer = await widget.change(current.text, fresh.text);
    if (!mounted) return;
    if (answer.ok) return Navigator.of(context).pop(true);
    setState(() {
      sending = false;
      problem = answer.http == 404
          ? 'Watcher’s service can’t change passwords yet. Try again after its next update.'
          : answer.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final long = fresh.text.length >= _passwordMin;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Change password', style: textStyle(size: TypeSize.fs21, weight: 600, height: 1.2)),
        const SizedBox(height: Space.s5),
        AccessField(
          label: 'Current password',
          controller: current,
          limit: 200,
          secret: true,
          autofocus: true,
          onSubmit: submit,
        ),
        const SizedBox(height: Space.s4),
        AccessField(
          label: 'New password',
          controller: fresh,
          limit: 200,
          secret: true,
          onSubmit: submit,
        ),
        const SizedBox(height: Space.s2),
        Row(
          children: [
            Icon(
              long ? Icons.check : Icons.circle_outlined,
              size: 16,
              color: long ? Tone.print : Tone.silver,
            ),
            const SizedBox(width: Space.s2),
            Text(
              'At least $_passwordMin characters',
              style: textStyle(size: TypeSize.fs13, color: long ? Tone.print : Tone.silver),
            ),
          ],
        ),
        if (problem.isNotEmpty) ...[
          const SizedBox(height: Space.s3),
          Semantics(
            liveRegion: true,
            child: Text(problem, style: textStyle(size: TypeSize.fs15, height: 1.3)),
          ),
        ],
        const SizedBox(height: Space.s6),
        // On a narrow phone with large text the two drop one under the other.
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.s3,
          runSpacing: Space.s3,
          children: [
            _Button(label: 'Cancel', onTap: () => Navigator.of(context).pop(false)),
            _Button(
              label: sending ? 'Changing…' : 'Change password',
              primary: true,
              onTap: ready ? () => unawaited(submit()) : null,
            ),
          ],
        ),
      ],
    );
  }
}

class _Button extends StatelessWidget {
  const _Button({required this.label, this.onTap, this.primary = false});

  final String label;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: Space.s5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: primary ? Tone.print : (hover ? Tone.controlHover : null),
          borderRadius: BorderRadius.circular(22),
          border: primary ? null : Border.all(color: hover ? Tone.print : Tone.controlEdge),
        ),
        child: Text(
          label,
          style: textStyle(weight: 600, height: 1.2, color: primary ? Tone.onSelected : Tone.print),
        ),
      ),
    ),
  );
}

// A sheet on a phone, a dialog on a computer, as Settings' other choices are.
Future<T?> _panel<T>(BuildContext context, Widget Function(BuildContext) body) {
  final phone = phoneLayout(MediaQuery.sizeOf(context));
  Widget padded(BuildContext c) => Padding(
    padding: EdgeInsets.fromLTRB(
      Space.s5,
      phone ? 0 : Space.s5,
      Space.s5,
      Space.s5 + MediaQuery.viewInsetsOf(c).bottom,
    ),
    child: body(c),
  );
  if (phone) {
    return showModalBottomSheet<T>(
      context: context,
      backgroundColor: Tone.surface2,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(child: SingleChildScrollView(child: padded(sheet))),
    );
  }
  return showDialog<T>(
    context: context,
    barrierColor: Tone.veil,
    builder: (dialog) => Center(
      child: Container(
        width: 440,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(type: MaterialType.transparency, child: padded(dialog)),
      ),
    ),
  );
}
