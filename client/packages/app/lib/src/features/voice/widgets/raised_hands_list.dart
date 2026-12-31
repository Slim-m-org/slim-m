// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose hands are up, first raised first, and the chip in the call's header that opens the list.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../api_failure.dart';
import '../../../widgets/anchored_popover_or_sheet.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/raised_hands.dart';
import 'raise_hand_button.dart';

const _title = 'Raised hands';
const _popoverWidth = 300.0;

/// The header's chip, for tests to find.
const raisedHandsChipKey = ValueKey('raised-hands-chip');

/// Hidden while every hand is down.
class RaisedHandsChip extends ConsumerWidget {
  const RaisedHandsChip({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(raisedHandOrderProvider.select((o) => o.count));
    if (count == 0) return const SizedBox.shrink();
    return Builder(
      builder: (anchor) => FocusableTapTarget(
        key: raisedHandsChipKey,
        ringRadius: AppRadii.full,
        semanticLabel: count == 1
            ? '1 raised hand, show who'
            : '$count raised hands, show the order',
        onTap: () => unawaited(showRaisedHands(anchor, channelId)),
        builder: (context, _, hovered) => _ChipFace(count, hovered: hovered),
      ),
    );
  }
}

class _ChipFace extends StatelessWidget {
  const _ChipFace(this.count, {required this.hovered});

  final int count;
  final bool hovered;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.rowPointer - 4),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
      decoration: BoxDecoration(
        color: tokens.accentSoft,
        borderRadius: BorderRadius.circular(AppRadii.full),
        border: Border.all(color: hovered ? tokens.accent : tokens.accentRing),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s4,
        children: [
          Icon(AppIcons.raiseHand, size: AppSizes.icon16, color: tokens.accent),
          Text(
            '$count',
            style: AppText.ui.copyWith(
              color: tokens.accent,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> showRaisedHands(BuildContext anchor, String channelId) =>
    showAnchoredPopoverOrSheet<void>(
      anchor,
      semanticLabel: _title,
      popoverBuilder: (_) => AppMenu(
        width: _popoverWidth,
        children: [
          const AppMenuLabel(_title),
          RaisedHandsList(channelId: channelId),
        ],
      ),
      sheetBuilder: (_) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppSheetHeader(_title),
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.s16),
            child: RaisedHandsList(channelId: channelId, inSheet: true),
          ),
        ],
      ),
    );

/// Closes the surface it sits in once the last hand is down.
class RaisedHandsList extends ConsumerStatefulWidget {
  const RaisedHandsList({
    super.key,
    required this.channelId,
    this.inSheet = false,
  });

  final String channelId;

  /// Under a sheet's title, whose left edge the rows then keep.
  final bool inSheet;

  @override
  ConsumerState<RaisedHandsList> createState() => _RaisedHandsListState();
}

class _RaisedHandsListState extends ConsumerState<RaisedHandsList> {
  String? _failure;

  Future<void> _lower(Future<void> Function(LowerHands hands) call) async {
    setState(() => _failure = null);
    try {
      await call(ref.read(lowerHandsProvider(widget.channelId)));
    } catch (error, stack) {
      final said = reportFailureSentence(
        api.LogTag.voice,
        'lower the hand',
        error,
        stack,
      );
      if (mounted) setState(() => _failure = said);
    }
  }

  @override
  Widget build(BuildContext context) {
    final channelId = widget.channelId;
    ref.listen(raisedHandOrderProvider.select((o) => o.count), (_, count) {
      if (count == 0) unawaited(Navigator.of(context).maybePop());
    });
    final hands = ref.watch(raisedHandsProvider);
    final mayLower = ref.watch(mayLowerHandsProvider(channelId));
    // A row starts 8 in and a menu item 10, against the sheet title's 16.
    final rowInset = widget.inSheet ? AppSpacing.s8 : 0.0;
    final itemInset = widget.inSheet ? 6.0 : 0.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, person) in hands.indexed)
          Padding(
            key: ValueKey(person.identity),
            padding: EdgeInsets.symmetric(horizontal: rowInset),
            child: _HandRow(
              place: index + 1,
              placeAlign: widget.inSheet ? TextAlign.start : TextAlign.center,
              person: person,
              onLower: person.isLocal
                  ? () => toggleOwnHand(ref)
                  : mayLower
                  ? () =>
                        unawaited(_lower((hands) => hands.of(person.identity)))
                  : null,
            ),
          ),
        if (mayLower && hands.length > 1) ...[
          const AppMenuDivider(),
          // Its own node, or it would be read as one button with the menu's title.
          Padding(
            padding: EdgeInsets.symmetric(horizontal: itemInset),
            child: Semantics(
              container: true,
              child: AppMenuItem(
                label: 'Lower all hands',
                onTap: () => unawaited(_lower((hands) => hands.all())),
              ),
            ),
          ),
        ],
        if (_failure case final message?)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppCallout(tone: AppCalloutTone.warn, child: Text(message)),
          ),
      ],
    );
  }
}

class _HandRow extends StatelessWidget {
  const _HandRow({
    required this.place,
    required this.placeAlign,
    required this.person,
    required this.onLower,
  });

  final int place;
  final TextAlign placeAlign;
  final VoiceParticipant person;

  /// Null for somebody else's hand without the right to lower it.
  final VoidCallback? onLower;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final name = person.isLocal ? '${person.name} (you)' : person.name;
    return AppListRow(
      label: name,
      labelColor: tokens.textPrimary,
      semanticLabel: '$place, $name',
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          SizedBox(
            width: AppSpacing.s16,
            child: Text(
              '$place',
              textAlign: placeAlign,
              style: AppText.caption.copyWith(
                color: tokens.textSecondary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          UserAvatar(
            name: person.name,
            userId: person.userId,
            size: AppAvatarSize.s24,
          ),
        ],
      ),
      trailing: onLower == null
          ? null
          : AppButton(
              label: 'Lower',
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.sm,
              semanticLabel: person.isLocal
                  ? 'Lower your hand'
                  : "Lower ${person.name}'s hand",
              onPressed: onLower,
            ),
    );
  }
}
