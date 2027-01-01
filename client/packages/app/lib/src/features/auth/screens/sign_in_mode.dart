// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which mode the one sign-in form is in, and what it calls itself there
/// (decisions 0130 and 0175).
library;

import 'package:slimm_api/api.dart';

import '../widgets/sign_in_error.dart';
import 'sign_in_join_steps.dart';
import 'sign_in_wording.dart';

/// The screen's side of [SignInMode]: what it reads and never holds.
class SignInModeHost {
  const SignInModeHost({
    required this.probed,
    required this.spaceName,
    required this.invited,
    required this.emptyPassword,
  });

  final Version? Function() probed;

  /// The Space's own name, from the server or else the invite, when either said it.
  final String? Function() spaceName;

  /// Whether an invite brought them, so they open on creating.
  final bool invited;
  final void Function() emptyPassword;
}

/// Callers make changes inside the screen's `setState`.
class SignInMode {
  SignInMode(
    this._host, {
    required bool trialChosen,
    required bool trialDeclined,
    required bool offered,
    required this.met,
  }) : _offered = offered,
       creating = _host.invited || trialChosen,
       declinedTrial = trialDeclined,
       chosen = offered;

  final SignInModeHost _host;

  /// Set for a Space tapped on the person's own list, where they have an account.
  final bool _offered;

  /// Whether the address was met and never signed in to on this install.
  bool met;

  bool creating;

  /// Set when the person took a full account where a trial was offered.
  bool declinedTrial;

  /// Set once the person picks a mode, so a late probe never switches it.
  bool chosen;

  /// The username the server said has no account, which the create step names.
  String? unknownName;

  /// The username the server said has an account, when its password was refused.
  String? takenName;

  /// Whether the way on to a new account stands where "Forgot password?" was.
  bool wayOn = false;

  bool _fromUnknownName = false;

  bool get readOnly => _host.probed()?.readOnly ?? false;

  /// An unclaimed Space has nobody who could be returning to it.
  bool get firstContact => met && !_offered && _host.probed()?.claimed != false;

  /// Without an invite there is no joining an invite-only or read only Space, so a typo stays a typo.
  bool get closedToNewNames => switch (_host.probed()) {
    Version(readOnly: true) => true,
    Version(inviteRequired: true, claimed: != false) => !_host.invited,
    _ => false,
  };

  String get space => _host.spaceName() ?? unnamedSpace;

  /// A long name would make the quiet link the largest block on the form.
  String get _shortName => space.length > 24 ? unnamedSpace : space;

  String get title {
    if (creating) return 'Create your account';
    if (!firstContact) return 'Welcome back';
    if (!readOnly && !chosen) return 'Sign in or create an account';
    return _host.spaceName() == null ? 'Sign in' : 'Sign in to $_shortName';
  }

  /// The one line under the title that says an account belongs to this Space.
  String? line({required bool trial}) {
    if (trial || !firstContact) return null;
    if (readOnly) return 'This Space is not accepting new accounts.';
    if (creating) {
      return _fromUnknownName ? otherSpaceAccountLine : ownAccountLine;
    }
    return chosen ? 'Use the account you made here.' : ownAccountLine;
  }

  /// What the one button that moves the form on says at [stage].
  String buttonLabel(JoinStage stage, {required bool trial, String? joinAs}) {
    if (stage != JoinStage.account) return 'Continue';
    if (trial) return 'Try it now';
    if (creating) return joinAs == null ? 'Create account' : 'Join as $joinAs';
    return firstContact && !chosen && !readOnly ? 'Continue' : 'Sign in';
  }

  /// Whether creating an account gets its own full-width button.
  bool get offersSecondButton =>
      firstContact && !creating && !readOnly && !wayOn;

  /// The quiet switch between the two modes, or null where there is none.
  String? get toggleLabel {
    if (readOnly) return null;
    if (creating) {
      return firstContact
          ? 'I already have an account on $_shortName'
          : 'I already have an account';
    }
    return firstContact ? null : 'Create an account instead';
  }

  void answered(Version? version) {
    if (version?.readOnly ?? false) creating = false;
    if (!chosen && opensOnCreating(version, invited: _host.invited)) {
      creating = true;
    }
  }

  void toggle() {
    if (creating) {
      creating = false;
    } else {
      create();
    }
    unknownName = null;
    _fromUnknownName = false;
    chosen = true;
  }

  /// A password typed to sign in is never carried into a new account here: at
  /// first contact it is likely another Space's.
  void create() {
    if (!creating && firstContact) _host.emptyPassword();
    creating = true;
    wayOn = false;
  }

  /// Opens the create step for [username], which the server has no account for.
  void createUnknown(String username) {
    _fromUnknownName = firstContact;
    create();
    unknownName = username;
  }

  /// A refused sign-in, or a forgotten password, where the person may never have had an account.
  void offerWayOn({String? takenName}) {
    this.takenName = takenName;
    if (firstContact && !creating) wayOn = true;
  }

  /// The way on's own "Create an account", which says so when [typed] is somebody's name.
  (SignInErrorField, String)? createFromWayOn(String typed) {
    final taken = takenName == typed;
    create();
    return taken
        ? (SignInErrorField.username, takenNameOn(typed, space))
        : null;
  }

  /// A password was just reset, so this is somebody with an account here.
  void recovered() {
    creating = false;
    chosen = true;
    wayOn = false;
    unknownName = null;
  }

  void addressChanged() {
    wayOn = false;
    takenName = null;
    _fromUnknownName = false;
  }

  void edited(String username) {
    if (unknownName != username) unknownName = null;
  }
}
