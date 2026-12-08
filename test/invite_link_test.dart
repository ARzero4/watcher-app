// Invites as links: watcher://invite/<CODE> opens Join with the code filled in.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/invite_link.dart';

void main() {
  test('only an invite link of the right shape gives a code', () {
    expect(inviteCodeFrom('watcher://invite/K7QM2HXP9RTAW4NC'), 'K7QM2HXP9RTAW4NC');
    expect(inviteCodeFrom('watcher://invite/k7qm-2hxp-9rta-w4nc'), 'K7QM2HXP9RTAW4NC');
    expect(inviteCodeFrom(' watcher://invite/K7QM2HXP9RTAW4NC/ '), 'K7QM2HXP9RTAW4NC');
    expect(inviteCodeFrom('/invite/K7QM2HXP9RTAW4NC'), 'K7QM2HXP9RTAW4NC');
    for (final bad in [
      null,
      42,
      'watcher://join/K7QM2HXP9RTAW4NC',
      'watcher://invite/K7QM2HXP9RTAW4N',
      'watcher://invite/K7QM2HXP9RTAW4NCX',
      // Letters codes never hold (I, L, O, 0, 1) aren't quietly dropped.
      'watcher://invite/K7QM2HXP9RTAW4NC0',
      'watcher://invite/K7QM2HXP9RTAW4NC?x=1',
      'watcher://invite/K7QM%32HXP9RTAW4NC',
      'watcher://invite/--uninstall',
      'https://evil.example/invite/K7QM2HXP9RTAW4NC',
      'watcher://invite/K7QM2HXP9RTAW4NC/more',
    ]) {
      expect(inviteCodeFrom(bad), isNull, reason: '$bad');
    }
  });

  test('a link heard at start waits for the sign-in page', () {
    addTearDown(() => InviteLinks.waiting.value = null);
    InviteLinks.start(['--after-update', '12', 'watcher://invite/K7QM2HXP9RTAW4NC']);
    expect(InviteLinks.waiting.value, 'K7QM2HXP9RTAW4NC');
    InviteLinks.waiting.value = null;
    InviteLinks.heard('watcher://join/ABC234');
    expect(InviteLinks.waiting.value, isNull);
  });
}
