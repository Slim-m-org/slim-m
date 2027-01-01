// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The reply bar's part about Discord: whether the reply also goes there, or
/// the way to link the account it takes. Each is as high as the bar already is.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import '../../settings/widgets/link_modal.dart';
import '../providers/discord_reply.dart';

class DiscordReplySwitch extends StatelessWidget {
  const DiscordReplySwitch({
    super.key,
    required this.offer,
    required this.value,
    required this.onChanged,
    this.isTight = false,
  });

  final DiscordReplyOffer offer;
  final bool value;
  final ValueChanged<bool> onChanged;

  /// Fewer words on a narrow bar; a screen reader hears all of them.
  final bool isTight;

  @override
  Widget build(BuildContext context) => switch (offer) {
    DiscordReplyOffer.nothing => const SizedBox.shrink(),
    DiscordReplyOffer.toSend => _Switch(
      value: value,
      onChanged: onChanged,
      isTight: isTight,
    ),
    DiscordReplyOffer.toLink => DiscordReplyAction(
      'Link Discord to reply there',
      shown: isTight ? 'Link Discord' : null,
      onPressed: () =>
          unawaited(showLinkModal(context, LinkService.discord, start: true)),
    ),
  };
}

class _Switch extends StatelessWidget {
  const _Switch({
    required this.value,
    required this.onChanged,
    required this.isTight,
  });

  static const _label = 'Send to Discord';

  final bool value;
  final ValueChanged<bool> onChanged;
  final bool isTight;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // The switch beside it says all of this to a screen reader.
        Flexible(
          child: ExcludeSemantics(
            child: AppTouchHitArea(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(!value),
                child: Text(
                  isTight ? 'Discord' : _label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: value ? tokens.textPrimary : tokens.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.s4),
        AppToggle(value: value, onChanged: onChanged, semanticLabel: _label),
      ],
    );
  }
}

/// A verb in the running line, no higher than what stands beside it.
class DiscordReplyAction extends StatelessWidget {
  const DiscordReplyAction(
    this.label, {
    super.key,
    this.shown,
    required this.onPressed,
  });

  final String label;

  /// What is written where [label] does not fit.
  final String? shown;

  /// Null while it is on its way.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return FocusableTapTarget(
      semanticLabel: label,
      enabled: onPressed != null,
      ringRadius: AppRadii.control,
      onTap: onPressed,
      builder: (context, _, _) => ExcludeSemantics(
        child: Text(
          shown ?? label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.caption.copyWith(
            color: onPressed == null ? tokens.textSecondary : tokens.accent,
            fontWeight: AppWeights.semi,
          ),
        ),
      ),
    );
  }
}
