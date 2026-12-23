// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way from a channel's settings to the audit log, filtered to that channel.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';

class ChannelAuditRow extends StatelessWidget {
  const ChannelAuditRow({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context) => AppListRow(
    key: const ValueKey('channel-audit-row'),
    label: 'Changes to this channel',
    semanticLabel: 'Changes to this channel, opens the audit log',
    trailing: const Icon(AppIcons.chevronRight, size: AppSizes.icon16),
    onTap: () => unawaited(context.push(Routes.adminAuditLogFor(channelId))),
  );
}
