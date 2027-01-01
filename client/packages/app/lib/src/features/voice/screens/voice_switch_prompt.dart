// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The prompts shown before a join that would end or move another call.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_by_id_provider.dart';
import '../widgets/confirmed_join.dart';

/// Shown instead of an automatic join when the caller is already connected
/// (or connecting) somewhere else: switching has to leave that call, so it
/// asks first rather than silently moving them, the one place a voice
/// channel arrival still needs an explicit decision.
class VoiceSwitchPrompt extends StatelessWidget {
  const VoiceSwitchPrompt({
    super.key,
    required this.onSwitch,
    this.onCancel,
    this.errorMessage,
    this.busy = false,
  });

  final VoidCallback onSwitch;

  /// The switch was pressed and waits on its checks.
  final bool busy;

  /// Why the switch did not go ahead; shown with a retry of [onSwitch].
  final String? errorMessage;

  /// Offers Cancel, for a switch asked from a page that stays useful without it.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => _VoicePrompt(
    title: switchCallTitle,
    message: switchCallMessage,
    confirmLabel: switchCallConfirm,
    onConfirm: onSwitch,
    cancelLabel: onCancel == null ? null : 'Cancel',
    onCancel: onCancel,
    errorMessage: errorMessage,
    busy: busy,
  );
}

/// Shown before a join that would move a call open on another device here.
class VoiceJoinHerePrompt extends ConsumerWidget {
  const VoiceJoinHerePrompt({
    super.key,
    required this.elsewhereChannelId,
    required this.onJoin,
    required this.onCancel,
  });

  final String elsewhereChannelId;
  final VoidCallback onJoin;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(channelByIdProvider(elsewhereChannelId));
    return _VoicePrompt(
      title: joinHereTitle,
      message: joinHereMessage(channel.valueOrNull?.name),
      confirmLabel: joinHereConfirm,
      onConfirm: onJoin,
      cancelLabel: 'Cancel',
      onCancel: onCancel,
    );
  }
}

/// Shown before a normal call that its person has to agree to.
class VoiceAskFirstPrompt extends StatelessWidget {
  const VoiceAskFirstPrompt({
    super.key,
    required this.onJoin,
    required this.onCancel,
    this.errorMessage,
  });

  final VoidCallback onJoin;
  final VoidCallback onCancel;

  /// Why the call agreed to is not joined yet; the button below asks again.
  final String? errorMessage;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.s24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              AppIcons.callNotEncrypted,
              size: AppSizes.icon24,
              color: tokens.textSecondary,
            ),
            const SizedBox(height: AppSpacing.s12),
            Text(
              askFirstTitle,
              textAlign: TextAlign.center,
              style: AppText.heading.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
            const SizedBox(height: AppSpacing.s4),
            Text(
              askFirstMessage,
              textAlign: TextAlign.center,
              style: AppText.ui.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s24),
            if (errorMessage case final message?) ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: AppErrorState(message: message),
              ),
              const SizedBox(height: AppSpacing.s16),
            ],
            // Neither stands out: both answers are fine.
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.ghost,
                  onPressed: onCancel,
                ),
                AppButton(
                  label: askFirstConfirm,
                  variant: AppButtonVariant.secondary,
                  onPressed: onJoin,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _VoicePrompt extends StatelessWidget {
  const _VoicePrompt({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.onConfirm,
    this.cancelLabel,
    this.onCancel,
    this.errorMessage,
    this.busy = false,
  });

  final String title;
  final String message;
  final String confirmLabel;
  final VoidCallback onConfirm;
  final String? cancelLabel;
  final VoidCallback? onCancel;
  final String? errorMessage;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.s24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppBreathingHalo(
                child: Icon(
                  AppIcons.voice,
                  size: AppSizes.icon32,
                  color: tokens.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.s16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppText.heading.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
              const SizedBox(height: AppSpacing.s8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
              const SizedBox(height: AppSpacing.s16),
              if (errorMessage != null) ...[
                AppErrorState(message: errorMessage!, onRetry: onConfirm),
                const SizedBox(height: AppSpacing.s16),
              ],
              FilledButton(
                onPressed: busy ? null : onConfirm,
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accentFill,
                  disabledBackgroundColor: tokens.accentFill,
                  foregroundColor: tokens.accentOn,
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.s16),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Opacity(
                      opacity: busy ? 0 : 1,
                      alwaysIncludeSemantics: true,
                      child: Text(confirmLabel),
                    ),
                    if (busy)
                      AppSpinner(
                        key: const ValueKey('busy'),
                        size: AppSpinnerSize.sm,
                        color: tokens.accentOn,
                      ),
                  ],
                ),
              ),
              if (cancelLabel != null) ...[
                const SizedBox(height: AppSpacing.s8),
                TextButton(onPressed: onCancel, child: Text(cancelLabel!)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
