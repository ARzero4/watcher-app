// The screen before anything else. Sign in is the main one, for a friend coming back: two boxes
// and a button. Join (with an invite) and Reset (with a reset code) are reached from it and lead
// back to it, each in two steps: the code first, checked as soon as it's typed, then the account.
// Password managers fill and save the boxes; Enter goes from one box to the next, then sends;
// Back (Escape, a remote's Back, a controller's B) goes back a step.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../android/host.dart';
import '../design/stars.dart';
import '../design/tap.dart';
import '../design/tokens.dart';
import '../shell/portrait.dart';
import '../shell/wordmark.dart';
import 'access_client.dart';
import 'code_field.dart';
import 'last_username.dart';

enum Mode { signIn, join, reset }

// The service's own rules (server/src/accounts.js), shown as they're met.
final _username = RegExp(r'^[a-z0-9_-]{3,24}$');
const _passwordMin = 10;

// What a refused or failed sign-in says, plainly: offline as such, too many tries with how long
// to wait, and a full device slot with the device holding it when the service names it.
String accessMessage(Answer answer, {bool offline = false}) {
  if (answer.http == 0) {
    return offline
        ? 'This device is offline. Connect to the internet and try again.'
        : 'Can’t reach Watcher. Check your connection and try again.';
  }
  if (answer.http == 429 || answer.code == 'TOO_MANY') {
    final wait = answer.retryAfter;
    if (wait == null) return 'Too many tries. Try again in a few minutes.';
    final minutes = (wait.inSeconds / 60).ceil().clamp(1, 24 * 60);
    return 'Too many tries. Try again in $minutes minute${minutes == 1 ? '' : 's'}.';
  }
  // A proxy's own refusal (nginx's limit), or the service starting up.
  if (answer.http == 503 && answer.code == null) {
    return 'Watcher is busy just now. Try again in a minute.';
  }
  final device = answer.device;
  if (answer.code == 'DEVICE_LIMIT' && device != null) {
    return 'This account is linked to $device. Ask the admin to unlink it, then sign in here.';
  }
  return answer.message;
}

// Whether this device has no network at all (rather than Watcher being out of reach): no
// address but its own on any of its connections.
Future<bool> deviceOffline() async {
  try {
    final all = await NetworkInterface.list(includeLoopback: false, includeLinkLocal: false);
    return all.every((i) => i.addresses.isEmpty);
  } on Object {
    return false;
  }
}

class AccessScreen extends StatefulWidget {
  const AccessScreen({
    super.key,
    required this.api,
    required this.pointer,
    required this.onSignedIn,
    this.notice,
    this.remembered,
    this.offline = deviceOffline,
    this.clipboardHasText,
  });

  final Api api;
  final ValueListenable<Offset?> pointer;
  final VoidCallback onSignedIn;
  // Why this screen came back, such as a device being unlinked.
  final String? notice;
  // The username last signed in with here, filled in again.
  final LastUsername? remembered;
  final Future<bool> Function() offline;
  // Stands in for the system's clipboard in tests.
  final Future<bool> Function()? clipboardHasText;

  @override
  State<AccessScreen> createState() => _AccessScreenState();
}

class _AccessScreenState extends State<AccessScreen> {
  final code = TextEditingController();
  final name = TextEditingController();
  final password = TextEditingController();
  final nameFocus = FocusNode(), passwordFocus = FocusNode();
  Mode mode = Mode.signIn;
  // On a touch screen with text copied: a button pastes the code from it.
  bool canPaste = false;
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
    // Signed out, or the sign-in ran out: the name is there, and only the password is asked.
    if (widget.remembered?.read() case final last?) name.text = last;
    unawaited(_lookForPaste());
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
    nameFocus.dispose();
    passwordFocus.dispose();
    super.dispose();
  }

  bool get _touch => handheld || touchDevice.value;

  // Asked of the clipboard without reading it (reading shows a notice on newer Androids); the
  // text is read only when the button is pressed.
  Future<void> _lookForPaste() async {
    if (!_touch && widget.clipboardHasText == null) return;
    bool has;
    try {
      has = await (widget.clipboardHasText ?? Clipboard.hasStrings)();
    } on Object {
      has = false;
    }
    if (mounted && has != canPaste) setState(() => canPaste = has);
  }

  Future<void> pasteCode() async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } on Object {
      text = null;
    }
    if (!mounted) return;
    final found = text == null
        ? null
        : findCode(text) ?? (cleanCode(text).length == codeLength ? cleanCode(text) : null);
    if (found == null) {
      setState(() => codeProblem = 'There’s no code on the clipboard. Copy it, then try again.');
      return;
    }
    code.text = found;
  }

  // Back a step: from an account's boxes to the code, from the code to signing in.
  bool back() {
    if (mode == Mode.signIn || sending) return false;
    if (step == 2) {
      setState(() => step = 1);
    } else {
      go(Mode.signIn);
    }
    return true;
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
    if (next == Mode.signIn) unawaited(_lookForPaste());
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
          codeProblem = accessMessage(answer);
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
      if (answer.ok) {
        // The password manager is offered the name and password to keep, and the name is kept
        // here for the next sign-in.
        TextInput.finishAutofillContext();
        widget.remembered?.write(who);
        return widget.onSignedIn();
      }
    } on Object {
      // Never a button that stays dead: whatever went wrong, the form can be sent again.
    }
    if (!mounted) return;
    final offline = answer?.http == 0 && await widget.offline();
    if (!mounted) return;
    final message = answer == null
        ? 'Something went wrong. Try again.'
        : accessMessage(answer, offline: offline);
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
    // A computer's window: the wordmark among a few stars on the left, the form on the right.
    final columns = signInColumns(MediaQuery.sizeOf(context));
    // Centred in the window (or its right-hand column), and scrolls when the window is too
    // short for the form (or a phone's keyboard takes the bottom of it: the box being typed in
    // is kept in sight above it).
    final form = LayoutBuilder(
      builder: (_, box) => SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          // A phone's has a few stars in the black above and below it.
          child: StarField(
            density: columns ? 0 : 1,
            child: Container(
              constraints: BoxConstraints(maxWidth: columns ? signInFormWidth + 2 * side : 480),
              // Clear of the window's buttons above, and of the bottom edge below.
              padding: columns
                  ? EdgeInsets.symmetric(horizontal: side, vertical: Space.s12)
                  : EdgeInsets.fromLTRB(side, Space.s16, side, Space.s24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!columns) ...[
                    Wordmark(size: TypeSize.fs42, pointer: widget.pointer, onTap: () {}),
                    SizedBox(height: flow ? Space.s8 : Space.s10),
                  ],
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
    // Back: Escape, a remote's Back or a controller's B a step back; Android's Back too, through
    // the route. On signing in, nothing to go back to: Android's Back puts Watcher in the
    // background, as Home does, rather than closing it and ending its downloads.
    return PopScope(
      canPop: mode == Mode.signIn && !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !back() && Platform.isAndroid) unawaited(AndroidHost.toBack());
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          final isBack =
              key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.gameButtonB;
          return isBack && back() ? KeyEventResult.handled : KeyEventResult.ignored;
        },
        child: AutofillGroup(
          child: !columns
              ? form
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _Art(pointer: widget.pointer)),
                    SizedBox(width: signInFormWidth + 2 * side + edge(width), child: form),
                  ],
                ),
        ),
      ),
    );
  }

  // Enter in the name goes on to the password (or sends, with both filled in).
  void _nameDone() {
    if (password.text.isEmpty) {
      passwordFocus.requestFocus();
    } else {
      unawaited(submit());
    }
  }

  List<Widget> signInFields() => [
    AccessField(
      label: 'Username',
      controller: name,
      focusNode: nameFocus,
      limit: 24,
      onSubmit: _nameDone,
      autofillHints: const [AutofillHints.username],
      action: TextInputAction.next,
      // A name filled in from last time: the password is what's asked.
      autofocus: !_touch && name.text.isEmpty,
    ),
    const SizedBox(height: Space.s4),
    AccessField(
      label: 'Password',
      controller: password,
      focusNode: passwordFocus,
      limit: 200,
      secret: true,
      onSubmit: submit,
      autofillHints: const [AutofillHints.password],
      autofocus: !_touch && name.text.isNotEmpty,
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
      // On a touch screen, a code copied from a message goes in with one press.
      if (canPaste && code.text.length < codeLength) ...[
        const SizedBox(height: Space.s3),
        _Outline(label: 'Paste code', onTap: () => unawaited(pasteCode())),
      ],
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
        focusNode: nameFocus,
        limit: 24,
        onSubmit: () => passwordFocus.requestFocus(),
        autofocus: true,
        autofillHints: [
          if (mode == Mode.join) AutofillHints.newUsername else AutofillHints.username,
        ],
        action: TextInputAction.next,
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
        focusNode: passwordFocus,
        limit: 200,
        secret: true,
        onSubmit: submit,
        autofillHints: const [AutofillHints.newPassword],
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

// Sign-in's two columns, on a computer's window wide enough for them; a phone, a tablet, a TV
// and a narrow window keep the one column.
const signInFormWidth = 420.0;
bool signInColumns(Size size) => !onTv && !handheld && size.width >= 1000;

// The left of a computer's sign-in: the wordmark, large, among a few far-off stars, none of them
// behind it.
class _Art extends StatelessWidget {
  const _Art({required this.pointer});

  final ValueListenable<Offset?> pointer;

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: StarField(
      clearance: Space.s12,
      child: Wordmark(size: TypeSize.fs64 + Space.s8, pointer: pointer, onTap: () {}),
    ),
  );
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

// A form's box, the same for a name, a password (with its eye) and a note.
const accessFieldHeight = 52.0;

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
    this.focusNode,
    this.autofillHints,
    this.action = TextInputAction.done,
  });

  final String label, quiet;
  final TextEditingController controller;
  final int limit;
  final bool secret, autofocus;
  final VoidCallback onSubmit;
  final FocusNode? focusNode;
  // What a password manager may fill in here, and save from here.
  final Iterable<String>? autofillHints;
  // The keyboard's Enter key: Next in a box with one after it, Done in the last.
  final TextInputAction action;

  @override
  State<AccessField> createState() => _AccessFieldState();
}

// A computer's Caps Lock, said under a password box while it's on: phones and TVs show the
// keyboard's own state.
bool get capsLockShown => onComputer;

class _AccessFieldState extends State<AccessField> {
  FocusNode? _own;
  FocusNode get focus => widget.focusNode ?? (_own ??= FocusNode());
  bool shown = false;
  bool caps = false;

  @override
  void initState() {
    super.initState();
    focus.addListener(_focused);
    if (widget.secret && capsLockShown) {
      HardwareKeyboard.instance.addHandler(_keys);
      caps = _capsOn;
    }
  }

  void _focused() => setState(() => caps = _capsOn);

  bool get _capsOn =>
      HardwareKeyboard.instance.lockModesEnabled.contains(KeyboardLockMode.capsLock);

  bool _keys(KeyEvent _) {
    final now = _capsOn;
    if (now != caps && mounted) setState(() => caps = now);
    return false;
  }

  @override
  void dispose() {
    focus.removeListener(_focused);
    if (widget.secret && capsLockShown) HardwareKeyboard.instance.removeHandler(_keys);
    _own?.dispose();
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
      // One height for every box, a password's with its eye too: the eye's finger-sized target
      // sits inside the box's own height rather than adding to it.
      Container(
        constraints: const BoxConstraints(minHeight: accessFieldHeight),
        alignment: Alignment.centerLeft,
        padding: EdgeInsets.symmetric(horizontal: onTv && focus.hasFocus ? Space.s3 - 1 : Space.s3),
        decoration: BoxDecoration(
          color: Tone.control,
          borderRadius: BorderRadius.circular(4),
          // A TV's focus is seen from across the room: a thicker edge.
          border: Border.all(
            color: focus.hasFocus ? Tone.print : Tone.controlEdge,
            width: onTv && focus.hasFocus ? 2 : 1,
          ),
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
                    autofillHints: widget.autofillHints,
                    textInputAction: widget.action,
                    keyboardType: widget.secret
                        ? TextInputType.visiblePassword
                        : TextInputType.text,
                    // Room below the box for the link and the button under it, above a phone's keyboard.
                    scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 170),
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
                builder: (_, hover) => SizedBox(
                  width: 32,
                  height: 44,
                  child: Center(
                    child: CustomPaint(
                      size: const Size.square(20),
                      painter: _Eye(open: shown, color: hover ? Tone.print : Tone.silver),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      if (widget.secret && capsLockShown && caps && focus.hasFocus) ...[
        const SizedBox(height: Space.s2),
        Semantics(
          liveRegion: true,
          child: Text('Caps Lock is on', style: textStyle(size: TypeSize.fs13)),
        ),
      ],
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

  Widget get link => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.s1),
    child: Text(
      label,
      style: textStyle(
        size: TypeSize.fs15,
        weight: 500,
      ).copyWith(decoration: TextDecoration.underline, decorationColor: Tone.ruleStrong),
    ),
  );

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: KeyTap(
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        // The whole target takes a finger's press, not only the words.
        behavior: HitTestBehavior.opaque,
        // A line of words is too small a target for a finger: 48 points round it on a phone.
        child: bigTargets ? MinTarget(child: link) : link,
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
