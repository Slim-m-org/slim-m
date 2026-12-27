// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A run of the same kind of change by one person, folded into a line that opens.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../members/widgets/user_avatar.dart';
import '../../providers/admin_audit_folding.dart';
import '../../providers/admin_audit_wording.dart';
import '../../providers/display_preferences.dart';
import 'audit_log_row.dart';

class AuditLogRun extends ConsumerStatefulWidget {
  const AuditLogRun({
    super.key,
    required this.run,
    required this.names,
    this.onFilterActor,
    this.onFilterTarget,
  });

  final List<api.AdminChange> run;
  final AuditNames names;
  final ValueChanged<String>? onFilterActor;
  final ValueChanged<String>? onFilterTarget;

  @override
  ConsumerState<AuditLogRun> createState() => _AuditLogRunState();
}

class _AuditLogRunState extends ConsumerState<AuditLogRun> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final newest = widget.run.first;
    final actor = auditActorName(ref, newest.actorId);
    final use24Hour = watchUse24Hour(ref, context);
    final age = formatRelativeAgeMs(newest.createdAt, weeks: true);
    final from = formatDateTime(
      widget.run.last.createdAt,
      use24Hour: use24Hour,
    );
    final to = formatDateTime(newest.createdAt, use24Hour: use24Hour);
    final exact = from == to ? to : '$from to $to';
    final sentence = describeAuditRun(widget.run, widget.names);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          container: true,
          button: true,
          expanded: _open,
          label: '$actor $sentence, $exact',
          excludeSemantics: true,
          onTap: () => setState(() => _open = !_open),
          child: Tooltip(
            message: exact,
            child: InkWell(
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.s16,
                  vertical: AppSpacing.s8,
                ),
                child: Row(
                  children: [
                    UserAvatar(
                      name: actor,
                      userId: newest.actorId,
                      size: AppAvatarSize.s36,
                    ),
                    const SizedBox(width: AppSpacing.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: actor,
                                  style: const TextStyle(
                                    fontWeight: AppWeights.semi,
                                  ),
                                ),
                                TextSpan(text: ' $sentence'),
                              ],
                            ),
                            style: AppText.body.copyWith(
                              color: tokens.textPrimary,
                            ),
                          ),
                          Text(
                            _open ? exact : age,
                            style: AppText.caption.copyWith(
                              color: tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.s8),
                    Icon(
                      _open ? AppIcons.chevronUp : AppIcons.chevronDown,
                      size: AppSizes.icon16,
                      color: tokens.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(left: AppSpacing.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final change in widget.run)
                  AuditLogRow(
                    key: ValueKey(change.id),
                    change: change,
                    names: widget.names,
                    onFilterActor: widget.onFilterActor,
                    onFilterTarget: widget.onFilterTarget,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
