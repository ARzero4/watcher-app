// "Join a room" outside the player (Settings): the room's six-letter code typed in (on a TV with
// the remote's keyboard), and the room's title opened at the room's place. In the player, its
// menu's Watch together page does the same (player_menu.dart).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/tap.dart' show ArrowsLeave, FilterButton;
import '../design/tokens.dart';
import 'streams.dart' show watchHref;
import 'together.dart';

// Opens [href] (the room's title), over a film playing here.
Future<void> showJoinRoom(BuildContext context, {required void Function(String href) open}) =>
    showDialog<void>(
      context: context,
      barrierColor: Tone.veil,
      builder: (_) => _JoinRoom(open: open),
    );

class _JoinRoom extends StatefulWidget {
  const _JoinRoom({required this.open});

  final void Function(String href) open;

  @override
  State<_JoinRoom> createState() => _JoinRoomState();
}

class _JoinRoomState extends State<_JoinRoom> {
  final code = TextEditingController();
  String note = '';
  bool busy = false;

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  Future<void> join() async {
    final typed = roomCodeTyped(code.text);
    if (busy || typed.isEmpty) return;
    if (!roomCodePattern.hasMatch(typed)) {
      return setState(() => note = 'A room’s code is six letters and digits, like ABC 234.');
    }
    setState(() {
      busy = true;
      note = 'Joining…';
    });
    final joined = await Live.shared.join(typed);
    if (!mounted) return;
    final room = joined.room;
    if (room == null) {
      return setState(() {
        busy = false;
        note = joined.error ?? '';
      });
    }
    Navigator.of(context).pop();
    // A player open here follows the room by itself (watch_page.dart, onRoom).
    if (Live.shared.player == null) widget.open(watchHref(room.slug, room.ep));
  }

  @override
  Widget build(BuildContext context) {
    final style = textStyle(size: TypeSize.fs28, weight: 700, height: 1.2);
    return Center(
      child: Container(
        width: 420,
        margin: const EdgeInsets.symmetric(horizontal: Space.s4),
        padding: const EdgeInsets.all(Space.s6),
        decoration: BoxDecoration(
          color: Tone.surface2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Tone.edgeSide),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Join a room', style: textStyle(size: TypeSize.fs21, weight: 600)),
              const SizedBox(height: Space.s3),
              Text(
                'Type the code a friend reads out from their Watch together room. Its film opens '
                'here, at the same place.',
                style: textStyle(color: Tone.silver),
              ),
              const SizedBox(height: Space.s5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: Space.s4, vertical: Space.s3),
                decoration: BoxDecoration(
                  color: Tone.control,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Tone.controlEdge),
                ),
                child: ArrowsLeave(
                  child: TextField(
                    controller: code,
                    autofocus: true,
                    maxLength: 7,
                    textCapitalization: TextCapitalization.characters,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => unawaited(join()),
                    style: style,
                    cursorColor: Tone.print,
                    decoration: InputDecoration(
                      isCollapsed: true,
                      counterText: '',
                      border: InputBorder.none,
                      hintText: 'ABC 234',
                      hintStyle: style.copyWith(color: Tone.silver),
                    ),
                  ),
                ),
              ),
              if (note.isNotEmpty) ...[
                const SizedBox(height: Space.s3),
                Text(
                  note,
                  style: textStyle(size: TypeSize.fs15, color: Tone.silver),
                ),
              ],
              const SizedBox(height: Space.s6),
              Wrap(
                spacing: Space.s2,
                runSpacing: Space.s2,
                children: [
                  FilterButton(label: 'Join', onTap: busy ? null : () => unawaited(join())),
                  FilterButton(label: 'Cancel', onTap: () => Navigator.of(context).pop()),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
