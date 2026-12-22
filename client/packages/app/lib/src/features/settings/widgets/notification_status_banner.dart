// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The status strip at the top of the Notifications pane: whether this device
/// can be reached at all, in a warning tone when something needs fixing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../push/providers/push_status.dart';

/// Which tone and glyph each push state reads in.
({bool warn, bool bell}) notificationBannerStyle(PushStatus status) {
  return switch (status) {
    PushStatus.registered => (warn: false, bell: true),
    PushStatus.notSignedIn ||
    PushStatus.noTokenYet => (warn: false, bell: false),
    PushStatus.unsupportedPlatform ||
    PushStatus.registrationFailed ||
    PushStatus.serverError ||
    PushStatus.registeredNotificationsBlocked => (warn: true, bell: false),
  };
}

class NotificationStatusBanner extends StatefulWidget {
  const NotificationStatusBanner({
    super.key,
    required this.label,
    required this.warn,
    required this.bell,
    this.onOpenSettings,
  });

  final String label;
  final bool warn;
  final bool bell;

  /// Shows an 'Open settings' button when the fix lives in the system settings; false means it would not open.
  final Future<bool> Function()? onOpenSettings;

  @override
  State<NotificationStatusBanner> createState() =>
      _NotificationStatusBannerState();
}

class _NotificationStatusBannerState extends State<NotificationStatusBanner> {
  bool _refused = false;

  Future<void> _open() async {
    final opened = await widget.onOpenSettings!();
    if (mounted) setState(() => _refused = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final warn = widget.warn;
    final ink = warn ? tokens.warnText : tokens.textSecondary;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: warn ? tokens.warnSoft : tokens.surfaceRaised,
          border: Border.all(
            color: warn
                ? tokens.warnText.withValues(alpha: 0.5)
                : tokens.borderSubtle,
          ),
          borderRadius: BorderRadius.circular(AppRadii.card),
        ),
        child: Row(
          spacing: AppSpacing.s12,
          children: [
            Icon(
              widget.bell
                  ? AppIcons.notificationsOn
                  : AppIcons.notificationsOff,
              size: AppSizes.icon20,
              color: ink,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.s8,
                children: [
                  Text(
                    widget.label,
                    style: AppText.ui.copyWith(
                      color: tokens.textPrimary,
                      fontWeight: warn ? AppWeights.medium : AppWeights.regular,
                    ),
                  ),
                  if (widget.onOpenSettings != null)
                    AppButton(
                      label: 'Open settings',
                      size: AppButtonSize.sm,
                      variant: AppButtonVariant.secondary,
                      onPressed: () => unawaited(_open()),
                    ),
                  if (_refused)
                    Text(
                      'Could not open settings.',
                      style: AppText.caption.copyWith(color: tokens.warnText),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
