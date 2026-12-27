// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Connecting to a server and signing in.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart';

import '../../../default_server.dart';
import '../../../providers/providers.dart';
import '../providers/browser_reach.dart';
import '../providers/own_server.dart';
import '../providers/session_ended.dart';
import '../../../providers/web_session.dart';
import '../../../routing/routes.dart';
import '../../../server_address_reduction.dart';
import '../widgets/onboarding_shell.dart';
import '../widgets/server_identity_confirmation.dart';
import '../../../whats_new/providers/whats_new_controller.dart';
import 'sign_in_actions.dart';
import '../providers/claim_token.dart';
import 'sign_in_address_section.dart';
import 'sign_in_claim.dart';
import 'sign_in_connect.dart';
import 'sign_in_failures.dart';
import 'sign_in_fields.dart';
import '../widgets/sign_in_error.dart';
import '../../../invite_link.dart';
import 'sign_in_invited_card.dart';
import 'sign_in_join_steps.dart';
import 'sign_in_probe_controller.dart';
import 'sign_in_server_probe.dart';
import 'sign_in_wording.dart';

/// Sign in or create an account on a chosen server, from one form: the
/// server says whether the username exists, and only a name with no account
/// opens the step that creates one (decision 0130), since a guess made second
/// accounts for people on a new device. An invite is for somebody new, so it is no guess.
///
/// The server address is part of this screen rather than buried in settings,
/// because self-hosting is the normal case: which server you are on is a
/// first-class choice, not an advanced option. The one exception is the
/// compiled-in official server, where that choice was already made by
/// picking "Join the official Space" in onboarding: the field stays
/// collapsed so joining it is username and password, nothing else, and
/// "Use a different Space" leads back to onboarding for any other address.
///
/// Creating an account opens in steps (`sign_in_join_steps.dart`), and every
/// state names where it is about to connect (`sign_in_destination.dart`).
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  /// Prefilled from the server chosen during onboarding, which every entry path
  /// has already written; a hardcoded default here silently overrode that
  /// choice on submit.
  late final TextEditingController _server = TextEditingController(
    text: ref.read(serverUrlProvider).toString(),
  );

  /// Whether the address field is on screen. Collapsed for the compiled-in
  /// official server and for the server this web page came from, where an
  /// address is not a decision anyone joining has to make; a different one is
  /// chosen through onboarding.
  late final bool _addressExpanded =
      !isOfficialServer(
        ref.read(serverUrlProvider),
        ref.read(officialServerProvider),
      ) &&
      !isPageServer(ref.read(serverUrlProvider), ref.read(webPageProvider));
  final _username = TextEditingController();
  final _password = TextEditingController();

  late bool _creatingAccount =
      _invited || ref.read(pendingTrialChoiceProvider) == true;

  /// Set when the person took a full account where a trial was offered.
  late bool _trialDeclined = ref.read(pendingTrialChoiceProvider) == false;

  /// The username the server said has no account, which the create step names.
  String? _noAccountNamed;

  /// Set once the person picks a mode, so a late probe never switches it.
  bool _modeChosen = false;
  bool _busy = false;

  /// The current failure and the field it belongs to; see [signInErrorFor].
  /// A sign-in's own error is marked, so a choice past it signs in.
  ({SignInErrorField field, String message, bool fromSignIn})? _error;

  void _show((SignInErrorField, String)? error, {bool fromSignIn = false}) =>
      _error = error == null
      ? null
      : (field: error.$1, message: error.$2, fromSignIn: fromSignIn);

  /// A wrong username/password pair lands on the password, as does its own error.
  String? _errorFor(SignInErrorField field) =>
      _error?.field == field ||
          (field == SignInErrorField.password &&
              _error?.field == SignInErrorField.credentials)
      ? _error!.message
      : null;

  late final _probe = SignInProbeController(
    SignInProbeHost(
      mounted: () => mounted,
      address: () => _server.text,
      ask: _askServer,
      update: setState,
      onAnswered: (version) {
        if (version?.readOnly ?? false) _creatingAccount = false;
        if (!_modeChosen && opensOnCreating(version, invited: _invited)) {
          _creatingAccount = true;
        }
      },
    ),
  );

  late final _invite = HeldInvite(
    pending: ref.read(pendingInviteProvider),
    server: probeTarget(_server.text),
    allowsTrial: ref.read(pendingTrialChoiceProvider) != null,
  );

  /// Whether the form is the username-only trial one.
  bool get _trial =>
      _creatingAccount &&
      !_trialDeclined &&
      _invite.trialOfferedOn(probeTarget(_server.text), _probe.probed);

  JoinStage get _stage => _invite.stageOn(
    probeTarget(_server.text),
    _probe.probed,
    creating: _creatingAccount,
  );

  @override
  void initState() {
    super.initState();
    // Listened to, as the saved name can arrive after the first frame.
    ref.listenManual(sessionEndedProvider, fireImmediately: true, (_, ended) {
      if (_username.text.isEmpty && !_creatingAccount) {
        _username.text = ended?.username ?? '';
      }
    });
    unawaited(_probe.probe());
  }

  @override
  void dispose() {
    _probe.dispose();
    _server.dispose();
    _invite.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<ServerAnswer> _askServer(String text) => answerForAddress(
    text,
    probeApi: ref.read(probeApiProvider),
    keyStore: ref.read(keyStoreProvider),
    // Only the create form says why a probe failed, so only it asks the browser.
    reach: _creatingAccount
        ? ref.read(browserReachProbeProvider)
        : (_) async => null,
  );

  /// Continue before the address has answered checks it now, without the debounce.
  Future<void> _checkServer() async {
    _probe.cancelDebounce();
    if (_submittableAddress() == null) return;
    _probe.failureAsked = true;
    await _whileBusy(_probe.probe);
  }

  /// Checks the code on the server in the field before any account field opens.
  Future<void> _checkInvite() async {
    // A link typed by hand is only known to be whole now.
    if (_absorbInviteLink()) return;
    final address = _submittableAddress();
    if (address == null) return;
    final target = reduceServerAddress(address);
    await _whileBusy(() async {
      final client = ref.read(probeApiProvider)(target);
      final problem = await _invite.check(client, target);
      if (mounted && problem != null) {
        setState(() => _show((SignInErrorField.invite, problem)));
      }
    });
  }

  /// Runs [work] with the button busy, and always gives the button back.
  Future<void> _whileBusy(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// What the invite field held before the edit being handled.
  String _inviteBefore = '';

  void _onInviteEdited(String text) {
    final typing = isTypingLink(_inviteBefore, text);
    _inviteBefore = text;
    if (!typing) _absorbInviteLink();
    setState(() {
      if (_error?.field == SignInErrorField.invite) _error = null;
    });
  }

  /// A whole invite link fills both fields, as it does in the invite dialog;
  /// the server it names is probed like a typed one. True when that is another
  /// server than the form's, whose check then runs from here.
  bool _absorbInviteLink() {
    final link = parseInviteLink(_invite.controller.text);
    if (link == null) return false;
    _inviteBefore = _invite.controller.text = link.code;
    final linked = probeTarget(link.server.toString());
    if (linked == null || linked == probeTarget(_server.text)) return false;
    _server.text = link.server.toString();
    _invite.linkTo(linked);
    _onServerEdited(_server.text);
    unawaited(_checkLinkedInvite());
    return true;
  }

  /// The link's own Space answers first, then its code is checked there.
  Future<void> _checkLinkedInvite() async {
    await _checkServer();
    if (mounted && _probe.probed != null) await _checkInvite();
  }

  void _onServerEdited(String _) {
    _clearErrorOn({SignInErrorField.server});
    _reprobe();
  }

  /// The old answer is about the old address the moment the field changes,
  /// and the line naming the destination is read off the field itself.
  /// [keepError] holds a failure just shown, as after a sign-in nothing answered.
  void _reprobe({bool keepError = false}) {
    setState(() {
      _probe.forget();
      if (!keepError && _error?.field == SignInErrorField.server) _error = null;
    });
    _probe.probeSoon();
  }

  void _clearErrorOn(Set<SignInErrorField> fields) {
    if (fields.contains(_error?.field)) setState(() => _error = null);
  }

  Future<void> _recoverAccount() async {
    if (_submittableAddress() == null) return;
    final error = await recoverAccount(context, ref, probeTarget(_server.text));
    if (!mounted || error == null) return;
    setState(() {
      _show(error);
    });
  }

  /// Checks what can be checked here, then [connectAndSignIn], explaining any failure.
  Future<void> _submit() async {
    final address = _submittableAddress();
    if (address == null) return;
    final missing = missingCredential(
      username: _username.text,
      password: _password.text,
      passwordless: _trial,
    );
    if (missing != null) return setState(() => _show(missing));
    final username = _username.text.trim();
    var accountFound = false;

    setState(() {
      _busy = true;
      _error = null;
    });
    // Read before the awaits: the session redirect can dispose this screen mid-flight.
    final justRegistered = ref.read(justRegisteredProvider.notifier);
    try {
      final result = await connectAndSignIn(
        context,
        ref,
        address: address,
        credentials: (username: username, password: _password.text),
        creatingAccount: _creatingAccount,
        trial: _trial,
        invite: _invite.codeFor(probeTarget(_server.text)),
        // Tried unless this server is known to predate the question.
        lookUpUsername: _probe.probed?.usernameCheck != false,
        onAccountFound: () => accountFound = true,
      );
      if (result == ConnectResult.noAccount && mounted) {
        _onUnknownName(username);
      }
    } catch (error, stack) {
      reportFailure(LogTag.auth, 'sign in', error, stack);
      // A refused password is an answer about this account, so its welcome stays queued.
      if (error is! UnauthorizedException) justRegistered.state = false;
      if (!mounted) return;
      final explained = await explainSignInAttempt(
        ref,
        error,
        probeTarget(_server.text),
        knownUsername: accountFound ? username : null,
      );
      if (!mounted) return;
      setState(() {
        _show(explained, fromSignIn: true);
      });
      // What the probe said before is no longer known to hold.
      if (error is TransportException) _reprobe(keepError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Without an invite there is no joining an invite-only Space, so a typo stays a typo.
  void _onUnknownName(String username) {
    final closed = switch (_probe.probed) {
      Version(readOnly: true) => true,
      Version(inviteRequired: true, claimed: != false) => !_invited,
      _ => false,
    };
    if (closed) {
      setState(
        () => _show((
          SignInErrorField.username,
          unknownNameOnInviteOnlySpace(username),
        )),
      );
      return;
    }
    _offerToCreate(username);
  }

  /// Opens the create step for [username], which the server has no account for.
  void _offerToCreate(String username) {
    setState(() {
      _creatingAccount = true;
      _noAccountNamed = username;
    });
    // Creating waits on the server, so a failed answer is worth asking again.
    if (_probe.probed == null) unawaited(_checkServer());
  }

  /// An error or notice about the last attempt no longer holds once it changes.
  void _onCredentialsEdited() {
    _clearErrorOn(const {
      SignInErrorField.username,
      SignInErrorField.password,
      SignInErrorField.credentials,
      SignInErrorField.form,
    });
    if (_noAccountNamed != null && _noAccountNamed != _username.text.trim()) {
      setState(() => _noAccountNamed = null);
    }
  }

  void _toggleCreating() {
    setState(() {
      _creatingAccount = !_creatingAccount;
      _noAccountNamed = null;
      _modeChosen = true;
      _error = null;
    });
    if (_creatingAccount && _probe.failure != null) unawaited(_checkServer());
  }

  /// Whether onboarding handed this screen an invite, so someone is joining.
  late final bool _invited = ref.read(pendingInviteProvider) != null;

  /// The typed address when it can be submitted; otherwise shows why not.
  Uri? _submittableAddress() {
    final (address, problem) = submittableAddress(_server.text);
    if (problem != null) {
      setState(() => _show((SignInErrorField.server, problem)));
    }
    return address;
  }

  /// Whether this run met the server for the first time just before this
  /// screen; read once, so a sign-in that pins the key does not retitle it.
  late final bool _firstContact = ref
      .read(firstContactServersProvider)
      .contains(identityHandleFor(ref.read(serverUrlProvider)));

  @override
  Widget build(BuildContext context) {
    final readOnly = _probe.probed?.readOnly ?? false;
    // Somebody who said they have an account is signing in, not choosing.
    final firstContact = _firstContact && !readOnly && !_modeChosen;
    final identityStatus =
        _probe.identityStatus ?? ServerIdentityStatus.unknown;
    final stage = _stage;
    final locked = waitsForOwner(
      _probe.probed,
      probeTarget(_server.text),
      ref.read(webPageProvider),
      ref.read(claimTokenProvider),
    );
    final target = probeTarget(_server.text);
    final community = ref.watch(pendingInviteCommunityProvider);
    final invitedTo = community != null && _invite.acceptedFor(target)
        ? SignInInvitedCard(
            server: target!,
            code: _invite.codeFor(target)!,
            community: community,
          )
        : null;
    final serverError =
        _errorFor(SignInErrorField.server) ??
        (_creatingAccount && _probe.failureAsked ? _probe.failure : null);

    return OnboardingShell(
      // Creating an account is the last of the join steps; signing back in to
      // a server you already trust is one act and gets no stepper.
      step: _creatingAccount && !_invited && _probe.probed?.claimed != false
          ? OnboardingStep.identity
          : null,
      version: ref.watch(appInfoProvider).valueOrNull?.version,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SignInAddressSection(
            title: locked
                ? 'Almost ready'
                : signInTitle(
                    creating: _creatingAccount,
                    firstContact: firstContact,
                  ),
            host: serverHostLabel(_server.text),
            version: _probe.probed,
            // A key saved moments ago by this connect matches nothing from before.
            status:
                firstContact && identityStatus == ServerIdentityStatus.confirmed
                ? ServerIdentityStatus.unknown
                : identityStatus,
            expanded: _addressExpanded && invitedTo == null,
            invitedTo: invitedTo,
            controller: _server,
            focusNode: _probe.focusNode,
            server: probeTarget(_server.text),
            error: serverError,
            onChanged: _onServerEdited,
            onAccepted: () =>
                _error?.field == SignInErrorField.server && _error!.fromSignIn
                ? unawaited(_submit())
                : setState(() => _error = null),
          ),
          if (locked)
            ClaimLockedNotice(
              onUseDifferentSpace: () => context.go(Routes.onboarding),
            )
          else ...[
            SignInFields(
              invite: _invite,
              server: probeTarget(_server.text),
              probed: _probe.probed,
              creatingAccount: _creatingAccount,
              busy: _busy,
              noAccountNamed: _noAccountNamed,
              invited: _invited,
              showsInvite: invitedTo != null,
              onInviteChanged: _onInviteEdited,
              onInviteSubmit: _checkInvite,
              showAccount: stage == JoinStage.account,
              username: _username,
              password: _password,
              trial: _trial,
              usernameInvalid: _error?.field == SignInErrorField.credentials,
              errorFor: _errorFor,
              onSubmit: _submit,
              onEdited: _onCredentialsEdited,
              onRecoverAccount: () => unawaited(_recoverAccount()),
            ),
            SignInActions(
              canCreate: !readOnly,
              label: switch (stage) {
                JoinStage.account when _trial => 'Try it now',
                JoinStage.account => signInAction(
                  creating: _creatingAccount,
                  firstContact: firstContact,
                ),
                _ => 'Continue',
              },
              busy: _busy,
              onPressed: switch (stage) {
                JoinStage.server => _checkServer,
                JoinStage.invite => _checkInvite,
                JoinStage.account => _submit,
              },
              creatingAccount: _creatingAccount,
              onToggleCreating: _toggleCreating,
              onUseDifferentSpace: () => context.go(Routes.onboarding),
              onFullAccount: _trial
                  ? () => setState(() => _trialDeclined = true)
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}
