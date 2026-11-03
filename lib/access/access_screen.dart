// The screen before anything else: sign in, join with an invite, or reset a password. It keeps
// the site's access page look (src/access/access.css).
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/wordmark.dart';
import 'access_client.dart';

enum Mode { signIn, join, reset }

const _titles = {
  Mode.signIn: 'Sign in to Watcher',
  Mode.join: 'Join Watcher',
  Mode.reset: 'Reset your password',
};
const _ledes = {
  Mode.signIn: 'Your account works on one PC and one phone.',
  Mode.join: 'Enter your invite code, then choose a username and password.',
  Mode.reset: 'Ask the person who invited you for a reset code.',
};
const _actions = {
  Mode.signIn: 'Sign in',
  Mode.join: 'Create account',
  Mode.reset: 'Reset password',
};

class AccessScreen extends StatefulWidget {
  const AccessScreen({
    super.key,
    required this.api,
    required this.pointer,
    required this.onSignedIn,
    this.notice,
  });

  final Api api;
  final ValueListenable<Offset?> pointer;
  final VoidCallback onSignedIn;
  // Why this screen came back, such as a device being unlinked.
  final String? notice;

  @override
  State<AccessScreen> createState() => _AccessScreenState();
}

class _AccessScreenState extends State<AccessScreen> {
  final code = TextEditingController();
  final name = TextEditingController();
  final password = TextEditingController();
  Mode mode = Mode.signIn;
  late String problem = widget.notice ?? '';
  bool sending = false;

  @override
  void initState() {
    super.initState();
    for (final field in [code, name, password]) {
      field.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    code.dispose();
    name.dispose();
    password.dispose();
    super.dispose();
  }

  bool get ready =>
      name.text.trim().isNotEmpty &&
      password.text.isNotEmpty &&
      (mode == Mode.signIn || code.text.trim().isNotEmpty);

  void go(Mode next) => setState(() {
    mode = next;
    problem = '';
    password.clear();
    code.clear();
  });

  Future<void> submit() async {
    if (!ready || sending) return;
    setState(() {
      sending = true;
      problem = '';
    });
    final api = widget.api;
    final who = name.text.trim();
    String message;
    try {
      final answer = await switch (mode) {
        Mode.signIn => api.signIn(who, password.text),
        Mode.join => api.signUp(code.text.trim(), who, password.text),
        Mode.reset => api.reset(who, code.text.trim(), password.text),
      };
      if (!mounted) return;
      if (answer.ok) return widget.onSignedIn();
      message = answer.message;
    } on Object {
      // Never a button that stays dead: whatever went wrong, the form can be sent again.
      message = 'Something went wrong. Try again.';
    }
    if (!mounted) return;
    setState(() {
      sending = false;
      problem = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final side = edge(width);
    // Centred in the window, and scrolls when the window is too short for the form.
    return LayoutBuilder(
      builder: (_, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: EdgeInsets.fromLTRB(side, Space.s16, side, Space.s24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wordmark(size: TypeSize.fs42, pointer: widget.pointer, onTap: () {}),
                  const SizedBox(height: Space.s5 + Space.s6),
                  Text(
                    _titles[mode]!,
                    style: textStyle(
                      size: 32,
                      weight: 700,
                      height: 1.1,
                    ).copyWith(letterSpacing: -0.48),
                  ),
                  const SizedBox(height: Space.s5),
                  Text(_ledes[mode]!, style: textStyle(color: Tone.silver)),
                  const SizedBox(height: Space.s5 + Space.s2),
                  if (mode == Mode.join) ...[
                    AccessField(
                      label: 'Invite code',
                      controller: code,
                      limit: 32,
                      onSubmit: submit,
                    ),
                    const SizedBox(height: Space.s4),
                  ],
                  AccessField(label: 'Username', controller: name, limit: 24, onSubmit: submit),
                  const SizedBox(height: Space.s4),
                  if (mode == Mode.reset) ...[
                    AccessField(label: 'Reset code', controller: code, limit: 32, onSubmit: submit),
                    const SizedBox(height: Space.s4),
                  ],
                  AccessField(
                    label: mode == Mode.signIn ? 'Password' : 'New password',
                    quiet: mode == Mode.signIn ? '' : ' (at least 10 characters)',
                    controller: password,
                    limit: 200,
                    secret: true,
                    onSubmit: submit,
                  ),
                  const SizedBox(height: Space.s4),
                  if (problem.isNotEmpty) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(problem, style: textStyle(size: TypeSize.fs15)),
                    ),
                    const SizedBox(height: Space.s4),
                  ],
                  _Done(
                    label: sending ? 'One moment…' : _actions[mode]!,
                    onTap: sending || !ready ? null : submit,
                    // Across the screen on a phone, under the thumb.
                    wide: width <= phoneWidth,
                  ),
                  const SizedBox(height: Space.s5),
                  if (mode != Mode.signIn)
                    _Quiet(label: 'Back to sign in', onTap: () => go(Mode.signIn))
                  else ...[
                    _Quiet(label: 'I have an invite code', onTap: () => go(Mode.join)),
                    _Quiet(label: 'Forgot your password?', onTap: () => go(Mode.reset)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AccessField extends StatefulWidget {
  const AccessField({
    super.key,
    required this.label,
    required this.controller,
    required this.limit,
    required this.onSubmit,
    this.quiet = '',
    this.secret = false,
  });

  final String label, quiet;
  final TextEditingController controller;
  final int limit;
  final bool secret;
  final VoidCallback onSubmit;

  @override
  State<AccessField> createState() => _AccessFieldState();
}

class _AccessFieldState extends State<AccessField> {
  final focus = FocusNode();
  bool shown = false;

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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text.rich(
        TextSpan(
          text: widget.label,
          style: textStyle(size: TypeSize.fs15, weight: 600),
          children: [
            TextSpan(
              text: widget.quiet,
              style: textStyle(size: TypeSize.fs15, color: Tone.silver),
            ),
          ],
        ),
      ),
      const SizedBox(height: Space.s2),
      Container(
        padding: const EdgeInsets.all(Space.s3),
        decoration: BoxDecoration(
          color: Tone.control,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: focus.hasFocus ? Tone.print : Tone.controlEdge),
        ),
        child: Row(
          children: [
            Expanded(
              child: Material(
                type: MaterialType.transparency,
                child: TextField(
                  controller: widget.controller,
                  focusNode: focus,
                  maxLength: widget.limit,
                  obscureText: widget.secret && !shown,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: (_) => widget.onSubmit(),
                  style: textStyle(),
                  cursorColor: Tone.print,
                  cursorWidth: 1,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    counterText: '',
                    labelText: null,
                    semanticCounterText: '',
                    hintText: null,
                    constraints: const BoxConstraints(),
                  ),
                ),
              ),
            ),
            if (widget.secret) ...[
              const SizedBox(width: Space.s2),
              Tap(
                label: shown ? 'Hide password' : 'Show password',
                onTap: () => setState(() => shown = !shown),
                builder: (_, hover) => CustomPaint(
                  size: const Size.square(20),
                  painter: _Eye(open: shown, color: hover ? Tone.print : Tone.silver),
                ),
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

// lucide's Eye, with a stroke through it while the password is hidden.
class _Eye extends CustomPainter {
  _Eye({required this.open, required this.color});

  final bool open;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24;
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 * k
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(2 * k, 12 * k)
        ..quadraticBezierTo(12 * k, 1 * k, 22 * k, 12 * k)
        ..quadraticBezierTo(12 * k, 23 * k, 2 * k, 12 * k)
        ..close(),
      pen,
    );
    canvas.drawCircle(Offset(12 * k, 12 * k), 3 * k, pen);
    if (!open) canvas.drawLine(Offset(3 * k, 3 * k), Offset(21 * k, 21 * k), pen);
  }

  @override
  bool shouldRepaint(_Eye old) => old.open != open || old.color != color;
}

class _Done extends StatelessWidget {
  const _Done({required this.label, required this.onTap, this.wide = false});

  final String label;
  final VoidCallback? onTap;
  final bool wide;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
    child: GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.5 : 1,
        child: Container(
          height: 44,
          width: wide ? double.infinity : null,
          padding: const EdgeInsets.symmetric(horizontal: Space.s6),
          decoration: BoxDecoration(color: Tone.print, borderRadius: BorderRadius.circular(2)),
          child: Center(
            widthFactor: 1,
            child: Text(label, style: textStyle(weight: 600, color: Tone.screen, height: 1.2)),
          ),
        ),
      ),
    ),
  );
}

class _Quiet extends StatelessWidget {
  const _Quiet({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.s1),
        child: Text(
          label,
          style: textStyle(
            size: TypeSize.fs15,
            weight: 500,
          ).copyWith(decoration: TextDecoration.underline, decorationColor: Tone.ruleStrong),
        ),
      ),
    ),
  );
}

// A step with progress, shown after sign-in while the catalogue arrives.
class WaitScreen extends StatelessWidget {
  const WaitScreen({
    super.key,
    required this.pointer,
    required this.title,
    required this.text,
    this.progress,
    this.action,
    this.onAction,
  });

  final ValueListenable<Offset?> pointer;
  final String title, text;
  final double? progress;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final side = edge(MediaQuery.sizeOf(context).width);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wordmark(size: TypeSize.fs42, pointer: pointer, onTap: () {}),
            const SizedBox(height: Space.s5 + Space.s6),
            Text(
              title,
              style: textStyle(size: 32, weight: 700, height: 1.1).copyWith(letterSpacing: -0.48),
            ),
            if (text.isNotEmpty) ...[
              const SizedBox(height: Space.s5),
              Semantics(
                liveRegion: true,
                child: Text(text, style: textStyle(color: Tone.silver)),
              ),
            ],
            if (progress != null) ...[
              const SizedBox(height: Space.s5),
              Container(
                height: 2,
                color: Tone.rule,
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: progress!.clamp(0, 1),
                  child: Container(color: Tone.print),
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: Space.s5),
              _Done(label: action!, onTap: onAction),
            ],
          ],
        ),
      ),
    );
  }
}
