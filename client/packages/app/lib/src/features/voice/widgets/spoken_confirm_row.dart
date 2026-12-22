// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One person a spoken name could mean, drawn from the names the server heard
/// and never the live ones, so the card shows who the speaker was offered.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../members/providers/user_profiles.dart';
import '../../members/widgets/member_moderation_gates.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/spoken_confirm.dart';
import '../providers/voice_flags.dart';

/// Why [profile] cannot be acted on, or null when the row can be chosen.
///
/// An unloaded profile leaves the row enabled: the route answers either way.
String? spokenRowBlock(
  MemberModerationGates gates, {
  required api.UserProfile profile,
  required api.VoiceCommandAction action,
  required bool connected,
}) {
  if (action == api.VoiceCommandAction.timeOut) {
    if (timeoutActive(profile.timedOutUntil)) return 'Already timed out';
    return gates.canTimeOut ? null : 'You cannot act on them';
  }
  if (!connected) return gates.outranked ? 'You cannot act on them' : null;
  if (!gates.inCallTogether) return 'Not in this call now';
  return gates.canEject ? null : 'You cannot act on them';
}

class SpokenConfirmRow extends ConsumerWidget {
  const SpokenConfirmRow({
    super.key,
    required this.person,
    required this.action,
    required this.chosen,
    required this.onChoose,
  });

  final api.VoiceCommandCandidate person;
  final api.VoiceCommandAction action;
  final bool chosen;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final profile = ref.watch(userProfileProvider(person.userId)).valueOrNull;
    final connected = ref.watch(
      voiceFlagsProvider.select(
        (f) => f.state == VoiceSessionState.connected && !f.reconnecting,
      ),
    );
    final reason = profile == null
        ? null
        : spokenRowBlock(
            memberModerationGates(ref, profile: profile),
            profile: profile,
            action: action,
            connected: connected,
          );
    if (chosen && reason != null) {
      final controller = ref.read(spokenConfirmProvider.notifier);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => controller.clearChoice(),
      );
    }
    final was = person.was;
    final label = [
      '${person.displayName}, @${person.username}',
      if (was != null) 'was $was',
      if (reason != null) reason,
    ].join(', ');
    return MergeSemantics(
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        checked: chosen,
        label: label,
        child: FocusableTapTarget(
          enabled: reason == null,
          onTap: onChoose,
          isButton: false,
          selected: chosen,
          builder: (context, focused, hovered) => ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minHeight: AppSizes.rowTouch),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.s8,
                vertical: AppSpacing.s4,
              ),
              decoration: BoxDecoration(
                color: chosen
                    ? tokens.accentSoft
                    : hovered && reason == null
                    ? tokens.surfaceSunken
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadii.control),
              ),
              child: Row(
                children: [
                  Opacity(
                    opacity: reason == null ? 1 : 0.5,
                    child: UserAvatar(
                      name: person.displayName,
                      userId: person.userId,
                      size: AppAvatarSize.s32,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          person.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.ui.copyWith(
                            color: reason == null
                                ? tokens.textPrimary
                                : tokens.textSecondary,
                            fontWeight: AppWeights.semi,
                          ),
                        ),
                        Text(
                          '@${person.username}',
                          style: AppText.caption.copyWith(
                            color: tokens.textSecondary,
                          ),
                        ),
                        if (person.was case final was?)
                          Text(
                            'Was $was',
                            style: AppText.caption.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        if (reason != null)
                          Text(
                            reason,
                            style: AppText.caption.copyWith(
                              color: tokens.warnText,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (chosen) Icon(AppIcons.check, color: tokens.accent),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
