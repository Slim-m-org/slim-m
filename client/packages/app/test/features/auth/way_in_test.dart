// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way into a Space never signed in to here: what it says before anybody
/// types, and where a name or password that does not work leads (decision 0175).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/providers/first_contact.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import '../../support/way_in_space.dart';

const _own = 'Each Space needs its own account.';
const _other = "An account from another Space doesn't work here.";

void main() {
  setUpAll(mockAppVersion);

  group('before anybody types', () {
    testWidgets('one line under the title, and creating is as plain as '
        'signing in', (tester) async {
      await openWayIn(tester, WayInSpace());

      final title = tester.getRect(find.text('Sign in or create an account'));
      final line = tester.getRect(find.text(_own));
      expect(line.top, greaterThanOrEqualTo(title.bottom));
      expect(
        line.bottom,
        lessThan(tester.getTopLeft(signInField('Username')).dy),
      );
      final primary = tester.getRect(signInButton('Continue'));
      final second = tester.getRect(signInButton('Create an account'));
      expect(second.width, primary.width);
      expect(second.height, primary.height);
      expect(second.top, greaterThan(primary.bottom));
      expect(signInButton('Create an account instead'), findsNothing);
    });

    testWidgets('somebody who says they have an account is told which one', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace());
      await tapButton(tester, 'Create an account');
      await tapButton(tester, 'I already have an account on Hearth');

      expect(find.text('Sign in to Hearth'), findsOneWidget);
      expect(find.text('Use the account you made here.'), findsOneWidget);
      expect(signInButton('Sign in'), findsOneWidget);
      expect(signInButton('Create an account'), findsOneWidget);
    });

    testWidgets('a Space that has not said its name is "this Space"', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(name: null));
      await tapButton(tester, 'Create an account');
      await tapButton(tester, 'I already have an account on this Space');
      expect(find.text('Sign in'), findsNWidgets(2));
      expect(find.textContaining(RegExp('(on|to) slim-m')), findsNothing);
    });

    testWidgets('a known Space, an unclaimed one and one from the own list '
        'have no line', (tester) async {
      await openWayIn(tester, WayInSpace(), met: false);
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text(_own), findsNothing);
      await tester.pumpWidget(const SizedBox());

      await openWayIn(tester, WayInSpace(claimed: false));
      expect(find.text(_own), findsNothing);
      await tester.pumpWidget(const SizedBox());

      await openWayIn(
        tester,
        WayInSpace(),
        overrides: [offeredUsernameProvider.overrideWith((ref) => 'sam')],
      );
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text(_own), findsNothing);
    });

    testWidgets('a read only Space says it takes nobody new', (tester) async {
      final space = WayInSpace(readOnly: true);
      await openWayIn(tester, space);
      expect(find.text('Sign in to Hearth'), findsOneWidget);
      expect(
        find.text('This Space is not accepting new accounts.'),
        findsOneWidget,
      );
      expect(signInButton('Create an account'), findsNothing);

      await submitAs(tester, 'sam', 'not the password', button: 'Sign in');
      expect(find.text(_other), findsOneWidget);
      expect(signInButton('Reset password'), findsOneWidget);
      expect(signInButton('Create an account'), findsNothing);
    });

    testWidgets('an invite-only Space offers to join with an invite', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(inviteRequired: true));
      await tester.enterText(signInField('Username'), 'riley');
      await tapButton(tester, 'Join with an invite');
      expect(find.text('Invite code'), findsOneWidget);
      expect(signInField('Username'), findsNothing);
    });
  });

  group('a password that did not work', () {
    testWidgets('leads on to an account without carrying the password', (
      tester,
    ) async {
      final space = WayInSpace();
      final container = await openWayIn(tester, space);

      await submitAs(tester, 'sam', 'the old space one');
      expect(find.text('Wrong password for sam.'), findsOneWidget);
      expect(find.text(_other), findsOneWidget);
      expect(signInButton('Forgot password?'), findsNothing);
      expect(signInButton('Create an account'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(_other)).dy,
        lessThan(tester.getTopLeft(signInButton('Continue')).dy),
      );

      await tester.enterText(signInField('Password'), 'another try');
      await pumpFrames(tester);
      expect(find.text('Wrong password for sam.'), findsNothing);
      expect(find.text(_other), findsOneWidget);

      await tapButton(tester, 'Create an account');
      expect(typedIn(tester, 'Password'), isEmpty);
      expect(
        find.text('sam is taken on Hearth. Pick another name.'),
        findsOneWidget,
      );
      expect(cursorIn(tester, 'Username'), isTrue);
      await submitAs(
        tester,
        'riley',
        'a brand new password',
        button: 'Create account',
      );
      expect(space.calls.last, '/auth/register');
      expect(space.sent.last['password'], 'a brand new password');
      expect(container.read(sessionProvider).tokens, isNotNull);
    });

    testWidgets('"Forgot password?" says the likely reason first', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace());
      await tapButton(tester, 'Forgot password?');
      expect(find.text(_other), findsOneWidget);
      expect(find.text('Reset your password'), findsNothing);

      await tapButton(tester, 'Reset password');
      expect(find.text('Reset your password'), findsOneWidget);
    });

    testWidgets('on a known Space it keeps what was typed and resets '
        'directly', (tester) async {
      await openWayIn(tester, WayInSpace(), met: false);
      await submitAs(tester, 'sam', 'nearly right', button: 'Sign in');
      expect(find.text(_other), findsNothing);
      expect(typedIn(tester, 'Password'), 'nearly right');
      await tapButton(tester, 'Forgot password?');
      expect(find.text('Reset your password'), findsOneWidget);
    });

    for (final (what, status) in [
      ('too many tries', 429),
      ('no answer', 503),
    ]) {
      testWidgets('$what opens nothing', (tester) async {
        await openWayIn(tester, WayInSpace()..loginStatus = status);
        await submitAs(tester, 'sam', 'the real password');
        expect(find.text(_other), findsNothing);
      });
    }

    for (final (what, space) in [
      ('an older server', WayInSpace(checksNames: false)),
      ('a rate limited lookup', WayInSpace(lookupLimited: true)),
    ]) {
      testWidgets('on $what it still leads on', (tester) async {
        await openWayIn(tester, space);
        await submitAs(tester, 'sam', 'not the password');
        expect(find.text('Wrong username or password.'), findsOneWidget);
        expect(find.text(_other), findsOneWidget);
      });
    }

    testWidgets('stays on screen above the keyboard of a phone', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(), size: const Size(390, 844));
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      await pumpFrames(tester);
      await submitAs(tester, 'sam', 'not the password');
      await pumpFrames(tester, frames: 40);

      final create = tester.getRect(signInButton('Create an account'));
      final reset = tester.getRect(signInButton('Reset password'));
      expect(tester.getRect(find.text(_other)).top, greaterThanOrEqualTo(0));
      expect(create.bottom, lessThanOrEqualTo(844 - 336));
      expect(reset.bottom, lessThanOrEqualTo(844 - 336));
    });
  });

  group('a name with no account', () {
    testWidgets('opens creating with the name kept and the password gone', (
      tester,
    ) async {
      final space = WayInSpace();
      await openWayIn(tester, space);
      await submitAs(tester, 'riley', 'the old space one');

      expect(find.text('Create your account'), findsOneWidget);
      expect(find.text(_other), findsOneWidget);
      expect(typedIn(tester, 'Username'), 'riley');
      expect(typedIn(tester, 'Password'), isEmpty);
      expect(space.calls, ['/auth/username/check']);
      expect(
        find.text(
          'No account named riley on Hearth. '
          'Check the spelling, or choose a password to create it.',
        ),
        findsOneWidget,
      );
      expect(cursorIn(tester, 'Password'), isTrue);
    });

    testWidgets('on a phone brings no keyboard up', (tester) async {
      await openWayIn(tester, WayInSpace(), size: const Size(390, 844));
      await submitAs(tester, 'riley', 'the old space one');
      expect(typedIn(tester, 'Password'), isEmpty);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('on a known Space keeps the password typed once', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(), met: false);
      await submitAs(tester, 'riley', 'typed once only', button: 'Sign in');
      expect(typedIn(tester, 'Password'), 'typed once only');
      expect(find.textContaining('or create it here.'), findsOneWidget);
    });

    testWidgets('on an invite-only Space the way on asks for the invite', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(inviteRequired: true));
      await submitAs(tester, 'riley', 'whatever it is');
      expect(
        find.text('No account named riley. Check the spelling.'),
        findsOneWidget,
      );
      expect(signInButton('Join with an invite'), findsOneWidget);
      expect(signInButton('Reset password'), findsOneWidget);
    });
  });

  testWidgets('a name taken while creating does not send anybody to sign '
      'in', (tester) async {
    await openWayIn(tester, WayInSpace());
    await tapButton(tester, 'Create an account');
    await submitAs(tester, 'sam', 'only for here', button: 'Create account');
    expect(
      find.text('sam is taken on Hearth. Pick another name.'),
      findsOneWidget,
    );
    expect(find.textContaining('sign in instead'), findsNothing);
    expect(cursorIn(tester, 'Username'), isTrue);
  });

  testWidgets('no invite, no step marker', (tester) async {
    await openWayIn(tester, WayInSpace());
    await tapButton(tester, 'Create an account');
    expect(find.text('who are you'), findsNothing);
  });

  testWidgets('a long name is "this Space" in the title and the quiet link', (
    tester,
  ) async {
    await openWayIn(
      tester,
      WayInSpace(name: 'The Saturday Evening Board Game Society'),
    );
    await tapButton(tester, 'Create an account');
    await tapButton(tester, 'I already have an account on this Space');
    expect(find.text('Sign in to this Space'), findsOneWidget);
  });

  testWidgets('quiet buttons start where the text above them does', (
    tester,
  ) async {
    await openWayIn(tester, WayInSpace(readOnly: true));
    await submitAs(tester, 'sam', 'not the password', button: 'Sign in');
    expect(
      tester.getTopLeft(find.text('Reset password')).dx,
      closeTo(tester.getTopLeft(find.text(_other)).dx, 1.5),
    );
  });

  group('another address typed into the field', () {
    const elsewhere = 'https://elsewhere.example';
    final there = Uri.parse(elsewhere);

    Future<void> typeAddress(WidgetTester tester) async {
      await tester.enterText(signInField('Space address'), elsewhere);
      await pumpFrames(tester, frames: 60);
    }

    Future<InMemoryKeyStore> knownAt(Uri server) async {
      final keys = InMemoryKeyStore();
      await keys.put(signedInMarkFor(server), '1');
      return keys;
    }

    testWidgets('known to new: an unknown name empties the password and one '
        'more press registers nothing', (tester) async {
      final space = WayInSpace();
      await openWayIn(
        tester,
        space,
        met: false,
        typedAddress: true,
        keys: await knownAt(wayInAddress),
      );
      await typeAddress(tester);
      await submitAs(tester, 'riley', 'the old space one');
      expect(typedIn(tester, 'Password'), isEmpty);
      await tapButton(tester, 'Create account');
      expect(space.calls, ['/auth/username/check']);
    });

    testWidgets('known to new: a refused password leads on', (tester) async {
      await openWayIn(
        tester,
        WayInSpace(),
        met: false,
        typedAddress: true,
        keys: await knownAt(wayInAddress),
      );
      await typeAddress(tester);
      expect(find.text(_own), findsOneWidget);
      await submitAs(tester, 'sam', 'the old space one');
      expect(find.text(_other), findsOneWidget);
    });

    testWidgets('known to new: "Forgot password?" says the reason first', (
      tester,
    ) async {
      await openWayIn(
        tester,
        WayInSpace(),
        met: false,
        typedAddress: true,
        keys: await knownAt(wayInAddress),
      );
      await typeAddress(tester);
      await tapButton(tester, 'Forgot password?');
      expect(find.text(_other), findsOneWidget);
      expect(find.text('Reset your password'), findsNothing);
    });

    testWidgets('new to known: it is a Space they return to', (tester) async {
      await openWayIn(
        tester,
        WayInSpace(),
        typedAddress: true,
        keys: await knownAt(there),
      );
      await typeAddress(tester);
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text(_own), findsNothing);
      await submitAs(tester, 'sam', 'nearly right', button: 'Sign in');
      expect(find.text(_other), findsNothing);
      expect(typedIn(tester, 'Password'), 'nearly right');
    });

    testWidgets('after a reset the new password does not go with it', (
      tester,
    ) async {
      await openWayIn(tester, WayInSpace(), typedAddress: true);
      await tapButton(tester, 'Forgot password?');
      await tapButton(tester, 'Reset password');
      await tester.enterText(signInField('Reset code'), 'code');
      await tester.enterText(signInField('New password'), 'a fresh password');
      await tapButton(tester, 'Set new password');
      expect(typedIn(tester, 'Password'), 'a fresh password');
      await typeAddress(tester);
      expect(typedIn(tester, 'Password'), isEmpty);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  testWidgets('after a reset the new password is in the form and the empty '
      'name has the focus', (tester) async {
    await openWayIn(tester, WayInSpace(), keys: InMemoryKeyStore());
    await tapButton(tester, 'Forgot password?');
    await tapButton(tester, 'Reset password');
    await tester.enterText(signInField('Reset code'), 'code');
    await tester.enterText(signInField('New password'), 'a fresh password');
    await tapButton(tester, 'Set new password');

    expect(find.text('Sign in to Hearth'), findsOneWidget);
    expect(typedIn(tester, 'Password'), 'a fresh password');
    expect(find.text(_other), findsNothing);
    final focused = tester.binding.focusManager.primaryFocus!.context!;
    final name = tester.getRect(signInField('Username'));
    final box = focused.findRenderObject()! as RenderBox;
    expect(
      name.contains(box.localToGlobal(box.size.center(Offset.zero))),
      isTrue,
    );
    await tester.pump(const Duration(seconds: 10));
  });
}
