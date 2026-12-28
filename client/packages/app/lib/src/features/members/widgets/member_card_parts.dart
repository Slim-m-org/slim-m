// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What your own member card and someone else's are both built from.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import 'member_profile_links.dart';
import 'member_profile_roles.dart';
import 'profile_card_actions.dart';

/// Runs [action] after closing the card, with a container that outlives it.
typedef CardRun =
    void Function(Future<void> Function(ProviderContainer container) action);

/// A hairline between groups, edge to edge unlike [AppMenuDivider].
class MemberCardRule extends StatelessWidget {
  const MemberCardRule({super.key});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Theme.of(context).extension<AppTokens>()!.borderSubtle,
    child: const SizedBox(height: 1, width: double.infinity),
  );
}

/// A run of menu rows, inset so their hover tint clears the card edge.
class MemberCardSection extends StatelessWidget {
  const MemberCardSection(this.children, {super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: AppSpacing.s4),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );
}

/// Rows a button on the card opened below itself: brought into view, since a
/// card that fills the screen opens them past its edge.
class MemberCardOpenedRows extends StatefulWidget {
  const MemberCardOpenedRows(this.acts, {super.key});

  final List<ProfileAct> acts;

  @override
  State<MemberCardOpenedRows> createState() => _MemberCardOpenedRowsState();
}

class _MemberCardOpenedRowsState extends State<MemberCardOpenedRows> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          context,
          duration: AppMotion.reduced(context, AppMotion.base),
          curve: AppMotion.entrance,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) =>
      MemberCardSection([ProfileActRows(widget.acts)]);
}

/// The room around the card's main buttons. On touch their reach takes 2 of it.
EdgeInsets memberCardActionInset(BuildContext context) => EdgeInsets.symmetric(
  horizontal: AppSpacing.s16,
  vertical: AppTouchTargets.of(context) ? 10 : AppSpacing.s12,
);

/// Whether the card is a sheet, where a menu may not float over it.
bool memberCardIsSheet(BuildContext context) =>
    MediaQuery.sizeOf(context).width < kCompactWidth;

/// The linked account and the roles in one run of pills. Touch keeps them
/// apart, since both need a full target.
class MemberCardLinksAndRoles extends ConsumerWidget {
  const MemberCardLinksAndRoles({
    super.key,
    required this.profile,
    required this.canManageRoles,
  });

  final api.UserProfile profile;
  final bool canManageRoles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (AppTouchTargets.of(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MemberProfileLinks(userId: profile.id),
          MemberProfileRoles(profile: profile, canManageRoles: canManageRoles),
        ],
      );
    }
    final discord = watchDiscordLink(ref, profile.id);
    return MemberProfileRoles(
      profile: profile,
      canManageRoles: canManageRoles,
      leading: discord == null ? null : DiscordPill(discord),
    );
  }
}
