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
import '../../accounts/widgets/add_server_cancel.dart';
import '../../members/providers/profile_copy_controller.dart';
import '../../space_list/providers/space_list_providers.dart';
import '../providers/browser_reach.dart';
import '../providers/own_server.dart';
import '../providers/session_ended.dart';
import '../../../providers/web_session.dart';
import '../../../routing/breakpoints.dart';
import '../../../routing/routes.dart';
import '../widgets/onboarding_shell.dart';
import '../widgets/server_identity_confirmation.dart';
import '../../../whats_new/providers/whats_new_controller.dart';
import 'sign_in_actions.dart';
import 'sign_in_address_memory.dart';
import '../providers/claim_token.dart';
import 'sign_in_address_section.dart';
import 'sign_in_claim.dart';
import 'sign_in_connect.dart';
import 'sign_in_cursor.dart';
import 'sign_in_failures.dart';
import 'sign_in_fault.dart';
import 'sign_in_fields.dart';
import '../widgets/sign_in_error.dart';
import '../widgets/sign_in_way_on.dart';
import 'sign_in_invite_steps.dart';
import 'sign_in_invited_card.dart';
import 'sign_in_join_as.dart';
import 'sign_in_join_steps.dart';
import 'sign_in_mode.dart';
import 'sign_in_probe_controller.dart';
import 'sign_in_server_probe.dart';
import 'sign_in_turns.dart';

/// Sign in or create an account on a chosen server, from one form: the
/// server says whether the username exists, and only a name with no account
/// opens the step that creates one (decision 0130).
///
/// The address is on screen except for the official Space, chosen already in
/// onboarding. Creating opens in steps (`sign_in_join_steps.dart`), and every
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

  /// Set for a Space tapped on the person's own list, where they have an account.
  late final String? _offered = ref.read(offeredUsernameProvider);
  final _password = TextEditingController();

  bool _busy = false;

  final _fault = SignInFault();

  late final _memory = SignInAddressMemory(
    address: ref.read(serverUrlProvider),
    keyStore: ref.read(keyStoreProvider),
    noted: (handle) => ref.read(firstContactServersProvider).contains(handle),
  );

  late final SignInMode _mode = SignInMode(
    SignInModeHost(
      probed: () => _probe.probed,
      spaceName: _spaceName,
      invited: _invited,
      emptyPassword: _password.clear,
    ),
    trialChosen: ref.read(pendingTrialChoiceProvider) == true,
    trialDeclined: ref.read(pendingTrialChoiceProvider) == false,
    offered: _offered != null,
    // Read once, so a sign-in that pins the key does not retitle it.
    met: _memory.met(ref.read(serverUrlProvider)),
  );

  late final _cursor = SignInCursor(
    () => LayoutClass.of(context) != LayoutClass.compact,
  );

  late final SignInTurns _turns = SignInTurns(
    SignInTurnsHost(
      mounted: () => mounted,
      update: setState,
      address: () => _server.text,
      username: _username,
      password: _password,
      sources: () => ref.read(profileSourcesProvider),
      onAccountStep: () => !_trial && _stage == JoinStage.account,
      probed: () => _probe.probed != null,
      probeFailed: () => _probe.failure != null,
      checkServer: _checkServer,
      recover: _recoverAccount,
    ),
    mode: _mode,
    fault: _fault,
    join: _join,
    memory: _memory,
    cursor: _cursor,
  );

  late final _join = JoinAs(
    username: _username,
    readProfile: (source) => ref.read(sourceProfileProvider(source).future),
    mounted: () => mounted,
  );

  String? _spaceName() {
    final target = probeTarget(_server.text);
    return _probe.probed?.spaceName ??
        (_invite.acceptedFor(target)
            ? ref.read(pendingInviteCommunityProvider)?.name
            : null);
  }

  late final _inviteSteps = SignInInviteSteps(
    SignInInviteHost(
      mounted: () => mounted,
      invite: _invite,
      server: _server,
      submittableAddress: _submittableAddress,
      whileBusy: _whileBusy,
      probeApi: (target) => ref.read(probeApiProvider)(target),
      checked: (problem) => setState(() {
        if (problem != null) _fault.show((SignInErrorField.invite, problem));
        _turns.settleJoin();
      }),
      serverRetyped: () => _onServerEdited(_server.text),
      checkServer: _checkServer,
      answered: () => _probe.probed != null,
      edited: () => setState(() {
        if (_fault.field == SignInErrorField.invite) _fault.clear();
      }),
    ),
  );

  late final SignInProbeController _probe = SignInProbeController(
    SignInProbeHost(
      mounted: () => mounted,
      address: () => _server.text,
      ask: _askServer,
      update: setState,
      onAnswered: (version) {
        _mode.answered(version);
        _turns.settleJoin();
        unawaited(_turns.readMet());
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
      _mode.creating &&
      !_mode.declinedTrial &&
      _invite.trialOfferedOn(probeTarget(_server.text), _probe.probed);

  JoinStage get _stage => _invite.stageOn(
    probeTarget(_server.text),
    _probe.probed,
    creating: _mode.creating,
  );

  @override
  void initState() {
    super.initState();
    _username.text = _offered ?? '';
    // Listened to, as the saved name can arrive after the first frame.
    ref.listenManual(sessionEndedProvider, fireImmediately: true, (_, ended) {
      if (_username.text.isEmpty && !_mode.creating) {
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
    _cursor.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<ServerAnswer> _askServer(String text) => answerForAddress(
    text,
    probeApi: ref.read(probeApiProvider),
    keyStore: ref.read(keyStoreProvider),
    // Only the create form says why a probe failed, so only it asks the browser.
    reach: _mode.creating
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

  /// Runs [work] with the button busy, and always gives the button back.
  Future<void> _whileBusy(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _fault.clear();
    });
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
      _mode.addressChanged();
      _memory.addressIsNow(probeTarget(_server.text), _password);
      if (!keepError && _fault.field == SignInErrorField.server) _fault.clear();
    });
    _probe.probeSoon();
  }

  void _clearErrorOn(Set<SignInErrorField> fields) {
    if (fields.contains(_fault.field)) setState(() => _fault.clear());
  }

  Future<void> _recoverAccount() async {
    if (_submittableAddress() == null) return;
    final target = probeTarget(_server.text);
    final (:password, :error) = await recoverAccount(
      context,
      ref,
      target,
      space: _mode.space,
      ownerResetUrl: _probe.probed?.ownerResetUrl,
    );
    if (!mounted) return;
    setState(() {
      if (error != null) _fault.show(error);
      if (password != null) _turns.passwordReset(password, target);
    });
    if (password != null && _username.text.isEmpty) {
      _cursor.username.requestFocus();
    }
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
    if (missing != null) return setState(() => _fault.show(missing));
    final username = _username.text.trim();
    var accountFound = false;

    setState(() {
      _busy = true;
      _fault.clear();
    });
    // Read before the awaits: the session redirect can dispose this screen mid-flight.
    final justRegistered = ref.read(justRegisteredProvider.notifier);
    try {
      final result = await connectAndSignIn(
        context,
        ref,
        address: address,
        credentials: (username: username, password: _password.text),
        creatingAccount: _mode.creating,
        trial: _trial,
        invite: _invite.codeFor(probeTarget(_server.text)),
        // Tried unless this server is known to predate the question.
        lookUpUsername: _probe.probed?.usernameCheck != false,
        onAccountFound: () => accountFound = true,
        profileFrom: _trial ? null : _join.from,
      );
      if (result == ConnectResult.noAccount && mounted) {
        _turns.unknownName(username);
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
      _turns.failed(
        error,
        explained,
        username: username,
        accountFound: accountFound,
      );
      // What the probe said before is no longer known to hold.
      if (error is TransportException) _reprobe(keepError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// An error or notice about the last attempt no longer holds once it changes.
  void _onCredentialsEdited() {
    _clearErrorOn(const {
      SignInErrorField.username,
      SignInErrorField.password,
      SignInErrorField.credentials,
      SignInErrorField.form,
    });
    setState(() => _mode.edited(_username.text.trim()));
  }

  /// Whether onboarding handed this screen an invite, so someone is joining.
  late final bool _invited = ref.read(pendingInviteProvider) != null;

  /// The typed address when it can be submitted; otherwise shows why not.
  Uri? _submittableAddress() {
    final (address, problem) = submittableAddress(_server.text);
    if (problem != null) {
      setState(() => _fault.show((SignInErrorField.server, problem)));
    }
    return address;
  }

  @override
  Widget build(BuildContext context) {
    final firstContact = _mode.firstContact;
    final target = probeTarget(_server.text);
    final needsInvite =
        invitesOnly(_probe.probed) && !_invite.acceptedFor(target);
    final sources = ref.watch(profileSourcesProvider);
    ({String label, VoidCallback onPressed}) newAccount(VoidCallback then) =>
        secondButtonFor(
          needsInvite: needsInvite,
          sources: sources,
          join: _join,
          toggle: then,
        );
    final second = _mode.offersSecondButton ? newAccount(_turns.toggle) : null;
    final wayOn = newAccount(_turns.createFromWayOn);
    final identityStatus =
        _probe.identityStatus ?? ServerIdentityStatus.unknown;
    final stage = _stage;
    final locked = waitsForOwner(
      _probe.probed,
      probeTarget(_server.text),
      ref.read(webPageProvider),
      ref.read(claimTokenProvider),
    );
    final community = ref.watch(pendingInviteCommunityProvider);
    final invitedTo = SignInInvitedCard.maybe(_invite, target, community);
    final serverError =
        _fault.on(SignInErrorField.server) ??
        (_mode.creating && _probe.failureAsked ? _probe.failure : null);

    return OnboardingShell(
      // Creating an account is the last of the join steps; signing back in to
      // a server you already trust is one act and gets no stepper.
      step:
          _mode.creating &&
              !_invited &&
              _invite.acceptedFor(target) &&
              _probe.probed?.claimed != false
          ? OnboardingStep.identity
          : null,
      version: ref.watch(appInfoProvider).valueOrNull?.version,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SignInAddressSection(
            key: _cursor.top,
            line: locked ? null : _mode.line(trial: _trial),
            title: locked ? 'Almost ready' : _mode.title,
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
                _fault.field == SignInErrorField.server && _fault.fromSignIn
                ? unawaited(_submit())
                : setState(() => _fault.clear()),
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
              creatingAccount: _mode.creating,
              busy: _busy,
              noAccountNamed: _mode.unknownName,
              space: _mode.space,
              cursor: _cursor,
              choosePassword: _mode.firstContact,
              wayOn: _mode.wayOn
                  ? SignInWayOn(
                      createLabel: _mode.readOnly ? null : wayOn.label,
                      busy: _busy,
                      onCreate: wayOn.onPressed,
                      onReset: () => unawaited(_recoverAccount()),
                    )
                  : null,
              invited: _invited,
              showsInvite: invitedTo != null,
              onInviteChanged: _inviteSteps.onEdited,
              onInviteSubmit: _inviteSteps.check,
              showAccount: stage == JoinStage.account,
              username: _username,
              password: _password,
              trial: _trial,
              usernameInvalid: _fault.field == SignInErrorField.credentials,
              errorFor: _fault.on,
              onSubmit: _submit,
              onEdited: _onCredentialsEdited,
              onRecoverAccount: _turns.forgotPassword,
              profileFrom: _join.from,
              onProfileFrom: (source) => setState(() => _join.pick(source)),
            ),
            SignInActions(
              canCreate: !_mode.readOnly,
              toggleLabel: _mode.toggleLabel,
              showsToggle: _mode.toggleLabel != null,
              secondLabel: second?.label,
              onSecond: second?.onPressed,
              label: _mode.buttonLabel(
                stage,
                trial: _trial,
                joinAs: _join.name,
              ),
              busy: _busy,
              onPressed: switch (stage) {
                JoinStage.server => _checkServer,
                JoinStage.invite => _inviteSteps.check,
                JoinStage.account => _submit,
              },
              creatingAccount: _mode.creating,
              onToggleCreating: _turns.toggle,
              onUseDifferentSpace: () => context.go(Routes.onboarding),
              onFullAccount: _trial
                  ? () => setState(() {
                      _mode.declinedTrial = true;
                      _turns.settleJoin();
                    })
                  : null,
            ),
            if (_offered != null) AddServerCancel(disabled: _busy),
          ],
        ],
      ),
    );
  }
}
