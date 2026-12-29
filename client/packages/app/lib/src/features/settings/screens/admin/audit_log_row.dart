// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One audit-log row: who, what they changed, and when. The names filter the log, and a tap
/// on the row shows the exact time where there is no pointer to hover.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/providers/person_name.dart';
import '../../../../format.dart';
import '../../../members/providers/user_profiles.dart';
import '../../../members/widgets/user_avatar.dart';
import '../../providers/admin_audit_names.dart';
import '../../providers/admin_audit_wording.dart';
import '../../providers/display_preferences.dart';

/// The actor's name as the row says it.
String auditActorName(WidgetRef ref, String? actorId) {
  final profiles = ref.watch(batchProfilesControllerProvider);
  final name = personName(actorId, (
    present: profiles.containsKey(actorId),
    profile: profiles[actorId],
  ), unanswered: 'Loading...');
  // The list's own name for them stands only while there is an account to name.
  return profiles[actorId] == null
      ? name
      : ref.watch(adminAuditNamesProvider).users[actorId] ?? name;
}

class AuditLogRow extends ConsumerStatefulWidget {
  const AuditLogRow({
    super.key,
    required this.change,
    required this.names,
    this.onFilterActor,
    this.onFilterTarget,
  });

  final api.AdminChange change;
  final AuditNames names;

  /// Null where the server cannot filter, which leaves the names as plain text.
  final ValueChanged<String>? onFilterActor;
  final ValueChanged<String>? onFilterTarget;

  @override
  ConsumerState<AuditLogRow> createState() => _AuditLogRowState();
}

class _AuditLogRowState extends ConsumerState<AuditLogRow> {
  late final _actorTap = TapGestureRecognizer()..onTap = _filterActor;
  late final _targetTap = TapGestureRecognizer()..onTap = _filterTarget;
  bool _exactShown = false;

  void _filterActor() =>
      widget.onFilterActor?.call(widget.change.actorId ?? '');

  void _filterTarget() =>
      widget.onFilterTarget?.call(widget.change.targetId ?? '');

  @override
  void dispose() {
    _actorTap.dispose();
    _targetTap.dispose();
    super.dispose();
  }

  List<InlineSpan> _sentence(AppTokens tokens) {
    final change = widget.change;
    final sentence = ' ${describeAdminChange(change, widget.names)}';
    final channel = namedChannel(change, widget.names);
    final at = channel == null ? -1 : sentence.lastIndexOf(channel);
    if (widget.onFilterTarget == null || change.targetId == null || at < 0) {
      return [TextSpan(text: sentence)];
    }
    return [
      TextSpan(text: sentence.substring(0, at)),
      TextSpan(
        text: channel,
        style: TextStyle(color: tokens.accent),
        recognizer: _targetTap,
        mouseCursor: SystemMouseCursors.click,
      ),
      TextSpan(text: sentence.substring(at + channel!.length)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final change = widget.change;
    final actorId = change.actorId;
    final actor = auditActorName(ref, actorId);
    final linksActor = widget.onFilterActor != null && actorId != null;
    final use24Hour = watchUse24Hour(ref, context);
    final exact = formatDateTime(change.createdAt, use24Hour: use24Hour);
    final age = formatRelativeAgeMs(change.createdAt, weeks: true);
    final sentence = _sentence(tokens);
    // Links split the text into nodes of their own, leaving the row's node without the words.
    final split = linksActor || sentence.length > 1;
    final row = Tooltip(
      message: exact,
      excludeFromSemantics: true,
      child: InkWell(
        onTap: () => setState(() => _exactShown = !_exactShown),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s16,
            vertical: AppSpacing.s8,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              UserAvatar(name: actor, userId: actorId, size: AppAvatarSize.s36),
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
                            style: const TextStyle(fontWeight: AppWeights.semi),
                            recognizer: linksActor ? _actorTap : null,
                            mouseCursor: linksActor
                                ? SystemMouseCursors.click
                                : null,
                          ),
                          ...sentence,
                        ],
                      ),
                      style: AppText.body.copyWith(color: tokens.textPrimary),
                    ),
                    Text(
                      _exactShown ? '$age, $exact' : age,
                      semanticsLabel: '$age, $exact',
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!split) return row;
    return Semantics(
      container: true,
      label: '$actor ${describeAdminChange(change, widget.names)}',
      child: row,
    );
  }
}
