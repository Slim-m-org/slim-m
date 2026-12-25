// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joining: the three ways in.
///
/// Self-hosting is the normal case here, not an advanced option, so choosing a
/// server is the first thing the app asks rather than something buried in
/// settings. The three entry points are the three real situations: you were sent
/// an invite, you run your own server, or you are joining the official one.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../default_server.dart';
import '../../../deep_links.dart';
import '../../../providers/providers.dart';
import '../../../server_address_reduction.dart';
import '../../../server_scheme_policy.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../accounts/widgets/add_server_cancel.dart';
import 'invite_dialog.dart';
import 'invite_link_check.dart';
import 'onboarding_dialogs.dart';
import '../widgets/onboarding_shell.dart';
import '../widgets/server_identity_confirmation.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({required this.onServerChosen, super.key});

  /// Called once a reachable server has been chosen and, if an invite was used,
  /// verified. Carries the invite so the sign-up step can redeem it.
  final void Function(Uri server, String? inviteCode) onServerChosen;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  /// True while a link is being checked: whoever holds one has nothing to choose here.
  bool _opening = false;

  /// True while a link's address waits for a yes, so that two links never stack two questions.
  bool _askingSpace = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;

    // Taken post-frame, and once, so a rebuild does not open it again; watched so a tap while this screen is up opens it too (see deep_links.dart).
    final tapped = ref.watch(tappedInviteProvider) != null;
    if (tapped) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final invite = ref.read(tappedInviteProvider);
        if (invite == null || !context.mounted) return;
        ref.read(tappedInviteProvider.notifier).state = null;
        unawaited(_linkFlow(invite));
      });
    }
    final space = ref.watch(tappedSpaceProvider) != null;
    if (space) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final server = ref.read(tappedSpaceProvider);
        if (server == null || !context.mounted || _askingSpace) return;
        ref.read(tappedSpaceProvider.notifier).state = null;
        unawaited(_spaceFlow(server));
      });
    }
    if (tapped || _opening) return const _OpeningInvite();

    return OnboardingShell(
      step: OnboardingStep.invite,
      version: ref.watch(appInfoProvider).valueOrNull?.version,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Where are you joining?',
            style: AppText.title.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.semi,
            ),
          ),
          const SizedBox(height: AppSpacing.s24),
          // Staggered a beat apart so the three ways in arrive as a sequence.
          AppFadeIn(
            child: _Entry(
              icon: AppIcons.members,
              title: 'Join the official Space',
              // The host, not the whole address: a scheme is not something a
              // person reads, and mono is how every other host here is set.
              description: ref.watch(officialServerProvider).host,
              mono: true,
              onTap: () => _officialFlow(),
            ),
          ),
          const SizedBox(height: AppSpacing.s12),
          AppFadeIn(
            delay: const Duration(milliseconds: 45),
            child: _Entry(
              icon: AppIcons.invite,
              title: 'I have an invite',
              description: 'Someone sent you a code for their Space.',
              onTap: () => _redeemFlow(),
            ),
          ),
          const SizedBox(height: AppSpacing.s12),
          AppFadeIn(
            delay: const Duration(milliseconds: 90),
            child: _Entry(
              icon: AppIcons.settings,
              title: 'Connect to a Space',
              description: 'You run your own, or you have its address.',
              onTap: () => _manualFlow(),
            ),
          ),
          const SizedBox(height: AppSpacing.s12),
          const Center(child: AddServerCancel()),
        ],
      ),
    );
  }

  /// A link goes straight to the form that joins its Space. The dialog opens only for what has to be said or chosen first.
  Future<void> _linkFlow(({Uri server, String code}) invite) async {
    setState(() => _opening = true);
    final opened = await openInviteLink(ref, invite);
    if (!mounted) return;
    if (opened == null) {
      setState(() => _opening = false);
      return _redeemFlow(initial: invite);
    }
    ref.read(pendingTrialChoiceProvider.notifier).state = null;
    ref.read(pendingInviteCommunityProvider.notifier).state = opened.community;
    if (await confirmServerIdentity(context, ref, opened.server)) {
      widget.onServerChosen(opened.server, invite.code);
    } else if (mounted) {
      setState(() => _opening = false);
    }
  }

  /// A link to a Space without a code. Anybody can make one, so its whole address is shown and nothing is sent there before a yes.
  Future<void> _spaceFlow(Uri address) async {
    setState(() => _askingSpace = true);
    final server = reduceServerAddress(address);
    final refused = requireSecureScheme(server);
    final yes = await confirmChoice(
      context,
      title: refused == null
          ? 'Connect to this Space?'
          : 'This address cannot be used',
      message: '$server\n\n${refused ?? connectTrustNote}',
      confirmLabel: refused == null ? 'Continue' : 'Type an address',
    );
    if (!mounted) return;
    // A link that arrived meanwhile is asked about next.
    setState(() => _askingSpace = false);
    if (!yes) return;
    if (refused != null) return _manualFlow();
    final noTrial = ref.read(pendingTrialChoiceProvider.notifier);
    if (await confirmServerIdentity(context, ref, server)) {
      noTrial.state = null;
      widget.onServerChosen(server, null);
    }
  }

  /// The dialog validates and pops before this runs, the same order
  /// [_manualFlow] uses: identity confirmation navigates full-screen, and
  /// that must never happen underneath a still-open dialog.
  Future<void> _redeemFlow({({Uri server, String code})? initial}) async {
    final result = await showInviteDialog(context, initial: initial);
    if (result == null || !mounted) return;

    final (server, code) = result;
    if (await confirmServerIdentity(context, ref, server)) {
      widget.onServerChosen(server, code);
    }
  }

  Future<void> _manualFlow() async {
    final noTrial = ref.read(pendingTrialChoiceProvider.notifier);
    final chosen = await showAppSheet<ManualServerChoice>(
      context,
      builder: (context) => const ManualServerDialog(),
    );
    if (chosen == null || !mounted) return;

    final (:server, :probe) = chosen;
    if (await settleServerIdentity(
      context,
      ref,
      server,
      probe,
      reprobe: () => probeServerIdentity(ref, server),
    )) {
      noTrial.state = null;
      widget.onServerChosen(server, null);
    }
  }

  /// The official address is a resolved at startup, never user input, so
  /// there is nothing to validate here. A later key mismatch still stops the
  /// flow, as it does for every address.
  ///
  /// Sign-in is not told this is a new account: a fresh install is as often a
  /// second device, and guessing made duplicate accounts (decision 0130).
  Future<void> _officialFlow() async {
    final noTrial = ref.read(pendingTrialChoiceProvider.notifier);
    final server = ref.read(officialServerProvider);
    if (await confirmServerIdentity(context, ref, server)) {
      noTrial.state = null;
      widget.onServerChosen(server, null);
    }
  }
}

/// What somebody with a link sees for the moment its Space takes to answer.
class _OpeningInvite extends StatelessWidget {
  const _OpeningInvite();

  @override
  Widget build(BuildContext context) => OnboardingShell(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s16,
      children: [
        const AppSpinner(size: AppSpinnerSize.lg),
        Text(
          'Opening your invite',
          style: AppText.body.copyWith(
            color: Theme.of(context).extension<AppTokens>()!.textSecondary,
          ),
        ),
      ],
    ),
  );
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
    this.mono = false,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback onTap;

  /// True when [description] is a host rather than a sentence.
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      button: true,
      label: '$title. $description',
      child: AppFocusRing(
        radius: AppRadii.card,
        builder: (context, onFocusChange) => InkWell(
          onTap: onTap,
          // AppFocusRing replaces this overlay; see its own doc comment.
          focusColor: Colors.transparent,
          hoverColor: tokens.surfaceRaised,
          onFocusChange: onFocusChange,
          borderRadius: BorderRadius.circular(AppRadii.card),
          child: Container(
            // Comfortably past the 48dp minimum target.
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.all(AppSpacing.s16),
            decoration: BoxDecoration(
              border: Border.all(color: tokens.borderSubtle),
              borderRadius: BorderRadius.circular(AppRadii.card),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The accent's soft tint is where it does most of its work
                // (decision 0004); a bare glyph on the surface read as an icon
                // in a list rather than the face of a choice.
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tokens.accentSoft,
                    borderRadius: BorderRadius.circular(AppRadii.control),
                  ),
                  child: Icon(
                    icon,
                    size: AppSizes.icon20,
                    color: tokens.accent,
                  ),
                ),
                const SizedBox(width: AppSpacing.s16),
                // The card's own label already says both lines.
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: AppText.body.copyWith(
                            color: tokens.textPrimary,
                            fontWeight: AppWeights.semi,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.s4),
                        Text(
                          description,
                          style: (mono ? AppText.code : AppText.caption)
                              .copyWith(color: tokens.textSecondary),
                          // A host breaks only at its end, never mid-word.
                          softWrap: !mono,
                          overflow: mono ? TextOverflow.ellipsis : null,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.s8),
                SizedBox(
                  height: 40,
                  child: Icon(
                    AppIcons.chevronRight,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
