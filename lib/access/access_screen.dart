// The screen before anything else. Sign in is the main one, for a friend coming back: two boxes
// and a button. Join (with an invite) and Reset (with a reset code) are reached from it and lead
// back to it, each in two steps: the code first, checked as soon as it's typed, then the account.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/portrait.dart';
import '../shell/wordmark.dart';
import 'access_client.dart';
import 'code_field.dart';

enum Mode { signIn, join, reset }

// The service's own rules (server/src/accounts.js), shown as they're met.
final _username = RegExp(r'^[a-z0-9_-]{3,24}$');
const _passwordMin = 10;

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
  // Join and Reset: 1 is the code, 2 the account.
  int step = 1;
  bool sending = false;
  // What went wrong, said where it applies: under the code, the username or the password, or
  // (signing in) above the button.
  String codeProblem = '', nameProblem = '', passwordProblem = '';
  late String problem = widget.notice ?? '';
  // The code's check: '' until all 16 characters are in, then 'checking', 'valid', 'used',
  // 'expired', 'unknown' or 'failed'.
  String codeState = '';
  int codeDays = 0;
  String _checked = '';

  @override
  void initState() {
    super.initState();
    for (final field in [name, password]) {
      field.addListener(() => setState(() {}));
    }
    code.addListener(_codeChanged);
    // Development only: pictures of the other screens.
    if (shots.isNotEmpty) {
      final wanted = portraitAccessMode;
      if (wanted.startsWith('join')) mode = Mode.join;
      if (wanted.startsWith('reset')) mode = Mode.reset;
      if (wanted.endsWith('2')) {
        step = 2;
        _checked = 'K7QM2HXP9RTAW4NC';
        code.text = _checked;
        codeState = 'valid';
        codeDays = 12;
      }
    }
  }

  @override
  void dispose() {
    code.dispose();
    name.dispose();
    password.dispose();
    super.dispose();
  }

  bool get nameOk => _username.hasMatch(name.text.trim().toLowerCase());
  bool get passwordOk => password.text.length >= _passwordMin;

  bool get ready => switch (mode) {
    Mode.signIn => name.text.trim().isNotEmpty && password.text.isNotEmpty,
    // A check that couldn't be made (offline, too many tries) can be made again from Continue.
    _ =>
      step == 1
          ? codeState == 'valid' ||
                codeState == 'unchecked' ||
                (codeState == 'failed' && code.text.length == codeLength)
          : nameOk && passwordOk,
  };

  void go(Mode next) => setState(() {
    mode = next;
    step = 1;
    problem = codeProblem = nameProblem = passwordProblem = '';
    password.clear();
    _checked = '';
    code.clear();
    codeState = '';
  });

  // Checked with the service as soon as all 16 characters are in.
  void _codeChanged() {
    final text = code.text;
    if (text.length < codeLength) {
      _checked = '';
      setState(() {
        codeProblem = '';
        codeState = '';
      });
      return;
    }
    if (text == _checked) return;
    _checked = text;
    setState(() {
      codeProblem = '';
      codeState = 'checking';
    });
    unawaited(() async {
      final answer = await widget.api.checkCode(text, reset: mode == Mode.reset);
      if (!mounted || code.text != text) return;
      setState(() {
        if (answer.http == 404) {
          // A service from before the check: the code is checked when the account is made.
          codeState = 'unchecked';
        } else if (!answer.ok) {
          codeState = 'failed';
          codeProblem = answer.message;
        } else {
          codeState = answer.data['state'] as String? ?? 'unknown';
          codeDays = (answer.data['days'] as num?)?.toInt() ?? 0;
        }
      });
    }());
  }

  String get codeNote => switch (codeState) {
    'checking' => 'Checking…',
    'unchecked' => 'It’s checked when you create the account.',
    'valid' => 'Valid for $codeDays more day${codeDays == 1 ? '' : 's'}',
    'used' => 'This code has been used. Ask for a new one.',
    'expired' => 'This code has run out. Ask for a new one.',
    'unknown' =>
      mode == Mode.reset
          ? 'That isn’t a reset code. Check it, or ask for a new one.'
          : 'That isn’t an invite code. Check it, or ask for a new one.',
    _ => '',
  };

  Future<void> submit() async {
    if (!ready || sending) return;
    if (mode != Mode.signIn && step == 1 && codeState == 'failed') {
      _checked = '';
      return _codeChanged();
    }
    if (mode != Mode.signIn && step == 1) {
      setState(() => step = 2);
      return;
    }
    setState(() {
      sending = true;
      problem = codeProblem = nameProblem = passwordProblem = '';
    });
    final api = widget.api;
    final who = name.text.trim();
    Answer? answer;
    try {
      answer = await switch (mode) {
        Mode.signIn => api.signIn(who, password.text),
        Mode.join => api.signUp(code.text, who, password.text),
        Mode.reset => api.reset(who, code.text, password.text),
      };
      if (!mounted) return;
      if (answer.ok) return widget.onSignedIn();
    } on Object {
      // Never a button that stays dead: whatever went wrong, the form can be sent again.
    }
    if (!mounted) return;
    final message = answer?.message ?? 'Something went wrong. Try again.';
    setState(() {
      sending = false;
      switch (answer?.code) {
        // The code went bad meanwhile: back to it, saying why.
        case 'BAD_INVITE' || 'BAD_CODE':
          step = 1;
          codeState = 'failed';
          codeProblem = message;
        case 'USERNAME_TAKEN' || 'BAD_USERNAME':
          nameProblem = message;
        case 'BAD_PASSWORD':
          passwordProblem = message;
        default:
          problem = message;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final phone = width <= phoneWidth;
    final side = edge(width);
    final flow = mode != Mode.signIn;
    final (title, lede) = switch ((mode, step)) {
      (Mode.signIn, _) => ('Welcome back.', ''),
      (Mode.join, 1) => ('You’re invited.', 'Enter the code from the person who invited you.'),
      (Mode.join, _) => ('Choose your account.', ''),
      (Mode.reset, 1) => (
        'Reset your password.',
        'Enter the reset code from the person who invited you.',
      ),
      (Mode.reset, _) => ('Choose a new password.', ''),
    };
    final action = switch ((mode, step)) {
      (Mode.signIn, _) => 'Sign in',
      (_, 1) => 'Continue',
      (Mode.join, _) => 'Create account',
      (Mode.reset, _) => 'Reset password',
    };
    // Centred in the window, and scrolls when the window is too short for the form.
    return LayoutBuilder(
      builder: (_, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 480),
              padding: EdgeInsets.fromLTRB(side, Space.s16, side, Space.s24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wordmark(size: TypeSize.fs42, pointer: widget.pointer, onTap: () {}),
                  SizedBox(height: flow ? Space.s8 : Space.s10),
                  if (flow) ...[
                    _Steps(
                      names: mode == Mode.join ? ('Invite', 'Account') : ('Code', 'Password'),
                      step: step,
                    ),
                    const SizedBox(height: Space.s6),
                  ],
                  Text(
                    title,
                    style: TextStyle(
                      fontFamily: Face.display,
                      fontSize: phone ? 52 : 72,
                      fontVariations: const [FontVariation.weight(700)],
                      height: 0.95,
                      color: Tone.print,
                    ),
                  ),
                  if (lede.isNotEmpty) ...[
                    const SizedBox(height: Space.s3),
                    Text(lede, style: textStyle(color: Tone.silver)),
                  ],
                  const SizedBox(height: Space.s8),
                  ...switch ((mode, step)) {
                    (Mode.signIn, _) => signInFields(),
                    (_, 1) => codeStep(),
                    _ => accountStep(),
                  },
                  if (problem.isNotEmpty) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(problem, style: textStyle(size: TypeSize.fs15)),
                    ),
                    const SizedBox(height: Space.s4),
                  ],
                  _Done(
                    label: sending ? 'One moment…' : action,
                    onTap: sending || !ready ? null : submit,
                    wide: true,
                  ),
                  const SizedBox(height: Space.s5),
                  if (mode == Mode.signIn) ...[
                    Container(height: 1, color: Tone.rule),
                    const SizedBox(height: Space.s5),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: Space.s4,
                      runSpacing: Space.s3,
                      children: [
                        Text('New here?', style: textStyle(color: Tone.silver)),
                        _Outline(label: 'I have an invite', onTap: () => go(Mode.join)),
                      ],
                    ),
                  ] else
                    _Quiet(
                      label: step == 2 ? 'Back' : 'Back to sign in',
                      onTap: step == 2 ? () => setState(() => step = 1) : () => go(Mode.signIn),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> signInFields() => [
    AccessField(label: 'Username', controller: name, limit: 24, onSubmit: submit),
    const SizedBox(height: Space.s4),
    AccessField(
      label: 'Password',
      controller: password,
      limit: 200,
      secret: true,
      onSubmit: submit,
    ),
    const SizedBox(height: Space.s2),
    _Quiet(label: 'Forgot your password?', onTap: () => go(Mode.reset)),
    const SizedBox(height: Space.s6),
  ];

  List<Widget> codeStep() {
    final good = codeState == 'valid';
    final note = codeProblem.isNotEmpty ? codeProblem : codeNote;
    return [
      CodeField(
        controller: code,
        label: mode == Mode.join ? 'Invite code' : 'Reset code',
        autofocus: true,
        onSubmit: submit,
      ),
      const SizedBox(height: Space.s3),
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 24),
        child: Semantics(
          liveRegion: true,
          child: Row(
            children: [
              if (good) ...[
                const Icon(Icons.check, size: 18, color: Tone.print),
                const SizedBox(width: Space.s2),
              ],
              Flexible(
                child: Text(
                  note,
                  style: textStyle(
                    size: TypeSize.fs15,
                    color: good || codeProblem.isNotEmpty || codeState == 'checking'
                        ? Tone.print
                        : Tone.silver,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: Space.s6),
    ];
  }

  List<Widget> accountStep() {
    final typed = password.text.length;
    return [
      // The code it goes with, and the way back to it.
      Tap(
        onTap: () => setState(() => step = 1),
        label: 'Change the code',
        builder: (_, hover) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check, size: 18, color: Tone.print),
            const SizedBox(width: Space.s2),
            Flexible(
              child: Text(
                '${mode == Mode.join ? 'Invite' : 'Reset code'} ${showCode(code.text)}',
                style: textStyle(size: TypeSize.fs15, color: hover ? Tone.print : Tone.silver),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: Space.s5),
      AccessField(
        label: 'Username',
        controller: name,
        limit: 24,
        onSubmit: submit,
        autofocus: true,
      ),
      const SizedBox(height: Space.s2),
      _Rule(
        met: mode == Mode.join && nameOk,
        text: nameProblem.isNotEmpty
            ? nameProblem
            : mode == Mode.join
            ? '3 to 24 small letters, numbers, - and _'
            : 'The username you sign in with',
        problem: nameProblem.isNotEmpty,
      ),
      const SizedBox(height: Space.s4),
      AccessField(
        label: mode == Mode.join ? 'Password' : 'New password',
        controller: password,
        limit: 200,
        secret: true,
        onSubmit: submit,
      ),
      const SizedBox(height: Space.s2),
      // A line that fills towards the shortest a password may be.
      ClipRRect(
        borderRadius: BorderRadius.circular(1),
        child: SizedBox(
          height: 3,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(color: Tone.rule),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: (typed / _passwordMin).clamp(0.0, 1.0),
                child: Container(color: passwordOk ? Tone.print : Tone.silver),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: Space.s2),
      _Rule(
        met: passwordOk,
        text: passwordProblem.isNotEmpty
            ? passwordProblem
            : passwordOk
            ? 'Long enough'
            : '$typed of at least $_passwordMin characters',
        problem: passwordProblem.isNotEmpty,
      ),
      const SizedBox(height: Space.s5),
      if (mode == Mode.join) ...[
        Text(
          'Your account works on one PC and one phone.',
          style: textStyle(size: TypeSize.fs15, color: Tone.silver),
        ),
        const SizedBox(height: Space.s5),
      ],
    ];
  }
}

// The two steps of Join and Reset, on a thin line: the one being done, and those done, filled.
class _Steps extends StatelessWidget {
  const _Steps({required this.names, required this.step});

  final (String, String) names;
  final int step;

  @override
  Widget build(BuildContext context) {
    Widget mark(int n, String name) {
      final on = step >= n;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: on ? Tone.print : Tone.screen,
              border: Border.all(color: on ? Tone.print : Tone.controlEdge, width: 1.5),
            ),
          ),
          const SizedBox(width: Space.s2),
          Text(
            name,
            style: textStyle(
              size: TypeSize.fs13,
              weight: 600,
              color: step == n ? Tone.print : Tone.silver,
            ),
          ),
        ],
      );
    }

    return Semantics(
      label: 'Step $step of 2',
      child: ExcludeSemantics(
        child: Row(
          children: [
            mark(1, names.$1),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.s3),
                child: Container(height: 1, color: step >= 2 ? Tone.print : Tone.rule),
              ),
            ),
            mark(2, names.$2),
          ],
        ),
      ),
    );
  }
}

// A rule for a box, ticked once met; or what the service said was wrong with it.
class _Rule extends StatelessWidget {
  const _Rule({required this.met, required this.text, this.problem = false});

  final bool met, problem;
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: problem,
    child: Row(
      children: [
        if (met && !problem) ...[
          const Icon(Icons.check, size: 16, color: Tone.print),
          const SizedBox(width: Space.s2),
        ],
        Flexible(
          child: Text(
            text,
            style: textStyle(size: TypeSize.fs13, color: problem || met ? Tone.print : Tone.silver),
          ),
        ),
      ],
    ),
  );
}

// A second way in, as a button with an edge rather than a link.
class _Outline extends StatelessWidget {
  const _Outline({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tap(
    onTap: onTap,
    label: label,
    builder: (_, hover) => Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: Space.s5),
      decoration: BoxDecoration(
        color: hover ? Tone.controlHover : null,
        border: Border.all(color: hover ? Tone.print : Tone.controlEdge),
        borderRadius: BorderRadius.circular(2),
      ),
      child: Center(widthFactor: 1, child: Text(label, style: textStyle(weight: 600, height: 1.2))),
    ),
  );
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
    this.autofocus = false,
  });

  final String label, quiet;
  final TextEditingController controller;
  final int limit;
  final bool secret, autofocus;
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
                child: ArrowsLeave(
                  child: TextField(
                    controller: widget.controller,
                    focusNode: focus,
                    autofocus: widget.autofocus,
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
    child: KeyTap(
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.5 : 1,
          child: Container(
            height: 48,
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
    child: KeyTap(
      onTap: onTap,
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
    ),
  );
}

// A step with progress, shown after sign-in while the catalogue arrives: the same big line as
// the screens before it.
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
    final width = MediaQuery.sizeOf(context).width;
    final side = edge(width);
    // Only waiting, the logo alone in the middle (with the progress line, while there is one).
    final quiet = title.isEmpty && text.isEmpty && action == null;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Column(
          crossAxisAlignment: quiet ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              label: quiet ? 'Watcher is starting' : null,
              child: Wordmark(size: TypeSize.fs42, pointer: pointer, onTap: () {}),
            ),
            if (title.isNotEmpty) ...[
              const SizedBox(height: Space.s10),
              Text(
                title,
                style: TextStyle(
                  fontFamily: Face.display,
                  fontSize: width <= phoneWidth ? 52 : 72,
                  fontVariations: const [FontVariation.weight(700)],
                  height: 0.95,
                  color: Tone.print,
                ),
              ),
            ],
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
                width: quiet ? 200 : null,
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
