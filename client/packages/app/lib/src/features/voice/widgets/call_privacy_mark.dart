// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The quiet sign that a call is encrypted, beside its count and timer. A press opens what it means.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/call_check_words.dart';
import '../providers/call_privacy.dart';
import 'call_privacy_details.dart';

const callPrivacyMarkKey = Key('call-privacy-mark');

/// Empty in a normal call. The warning is another shape, never only another colour.
class CallPrivacyMark extends ConsumerStatefulWidget {
  const CallPrivacyMark({super.key, required this.channelId});

  final String channelId;

  @override
  ConsumerState<CallPrivacyMark> createState() => _CallPrivacyMarkState();
}

class _CallPrivacyMarkState extends ConsumerState<CallPrivacyMark> {
  bool _highlighted = false;

  @override
  Widget build(BuildContext context) {
    final (shown, warns) = ref.watch(
      channelCallPrivacyProvider(
        widget.channelId,
      ).select((privacy) => (privacy.isEncrypted, privacy.hasListWarning)),
    );
    if (!shown) return const SizedBox.shrink();
    if (ref.watch(showsCheckWordsProvider)) {
      // Counts the still seconds from here, so the words need not wait for them once somebody looks.
      ref.listen(settledCallCardsProvider, (_, _) {});
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    void open() =>
        unawaited(showCallPrivacyDetails(context, channelId: widget.channelId));
    final color = warns
        ? tokens.dangerText
        : _highlighted
        ? tokens.textPrimary
        : tokens.textSecondary;
    return Tooltip(
      message: warns ? callListWarningTitle : callEncryptedTitle,
      excludeFromSemantics: true,
      child: Semantics(
        key: callPrivacyMarkKey,
        container: true,
        label: warns
            ? '$callListWarningTitle, details'
            : '$callEncryptedTitle, details',
        button: true,
        excludeSemantics: true,
        onTap: open,
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowHoverHighlight: (on) => setState(() => _highlighted = on),
          onShowFocusHighlight: (on) => setState(() => _highlighted = on),
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) => open(),
            ),
          },
          child: AppTouchHitArea(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: open,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  // A line under it, as under the ping beside it: a ring's room would push the header's line apart.
                  border: Border(
                    bottom: BorderSide(
                      color: _highlighted ? color : Colors.transparent,
                    ),
                  ),
                ),
                child: Icon(
                  warns ? AppIcons.warning : AppIcons.callEncrypted,
                  size: MediaQuery.textScalerOf(context).scale(_size),
                  color: color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A step over the 11 px facts it stands beside, whose digits it should match by eye.
  static const _size = 13.0;
}
