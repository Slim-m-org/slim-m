// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space the list brought to this device: signed out, and not asked for
/// anything before somebody taps it (decision 0174).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/confirm_dialog.dart';
import '../../accounts/providers/account_host.dart';
import '../../accounts/widgets/account_server_label.dart';
import '../providers/space_list_keeper.dart';
import '../providers/space_list_providers.dart';
import '../providers/space_list_records.dart';
import 'remove_space_question.dart';

class OfferedSpaceRow extends StatelessWidget {
  const OfferedSpaceRow({
    super.key,
    required this.space,
    required this.keeper,
    required this.host,
    required this.onDone,
    this.removedElsewhere = false,
  });

  final ListedSpace space;
  final SpaceListKeeper keeper;
  final AccountHost host;

  /// Another device removed it, which is why this one is signed out.
  final bool removedElsewhere;

  /// Closes the menu this row is in.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => AppListRow(
    label: space.name,
    // In full, on lines of its own: the end of an address is what tells a look-alike apart.
    wraps: true,
    detail: _AddressAndState(
      address: space.shownAddress,
      state: removedElsewhere ? 'Signed out by another device' : 'Signed out',
    ),
    leading: SpaceLetterTile(name: space.name, size: AppSizes.icon20),
    trailingExtra: AppIconButton(
      icon: AppIcons.signOut,
      semanticLabel: 'Remove ${space.name}',
      size: AppIconButtonSize.sm,
      onPressed: () {
        // The menu's own context goes with it; the navigator outlives it for the question.
        final navigator = Navigator.of(context);
        onDone();
        unawaited(_remove(navigator.context));
      },
    ),
    onTap: () {
      onDone();
      unawaited(openOfferedSpace(host, space));
    },
  );

  Future<void> _remove(BuildContext context) async {
    final bool? everywhere;
    if (keeper.saved.on && !removedElsewhere) {
      everywhere = await askWhereToRemove(
        context,
        name: space.name,
        signedIn: false,
      );
    } else {
      everywhere =
          await confirmDangerousAction(
            context,
            title: 'Remove ${space.name}?',
            message:
                'It is removed from this device. Your account there remains.',
            confirmLabel: 'Remove',
          )
          ? false
          : null;
    }
    if (everywhere == null) return;
    await removeListedSpace(host, space.origin, everywhere: everywhere);
  }
}

class _AddressAndState extends StatelessWidget {
  const _AddressAndState({required this.address, required this.state});

  final String address;
  final String state;

  @override
  Widget build(BuildContext context) => Text(
    '$address\n$state',
    style: AppText.caption.copyWith(
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
  );
}

/// Under the offered Spaces, while a key is made or a change has not reached the other devices.
class SpaceListState extends StatelessWidget {
  const SpaceListState(this.keeper, {super.key});

  final SpaceListKeeper keeper;

  @override
  Widget build(BuildContext context) {
    final said = keeper.working
        ? 'Opening your list of Spaces...'
        : unwrittenSentence(keeper);
    if (said == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s12,
        vertical: AppSpacing.s8,
      ),
      child: Text(
        said,
        style: AppText.caption.copyWith(
          color: Theme.of(context).extension<AppTokens>()!.textSecondary,
        ),
      ),
    );
  }
}
