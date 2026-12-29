// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings > Profile's "Identity" card: picture, display name and username.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'avatar_settings_row.dart';
import 'banner_settings_row.dart';
import 'edit_display_name_sheet.dart';
import 'identity_row.dart';
import 'profile_colour_row.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/copy_with_notice.dart';
import 'profile_look_rows.dart';

class AvatarSettingsSection extends ConsumerWidget {
  const AvatarSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider).valueOrNull;

    return AvatarSettingsRow(
      around: (picture) => SettingsSectionCard(
        title: 'Identity',
        topGap: kDenseSectionTopGap,
        children: [
          picture,
          const BannerSettingsRow(),
          const ProfileColourRow(),
          // A server that cannot keep them sends no tile.
          if (me?.callTile != null) ...const [ProfileRingRow(), CallTileRow()],
          IdentityRow(
            caption: 'Display name',
            title: me?.displayName ?? '',
            trailing: [
              AppButton(
                label: 'Edit',
                semanticLabel: 'Edit display name',
                onPressed: me == null
                    ? null
                    : () => unawaited(
                        showEditDisplayNameSheet(context, me.displayName),
                      ),
              ),
            ],
          ),
          IdentityRow(
            caption: 'Username',
            title: me == null ? '' : '@${me.username}',
            mono: true,
            trailing: [
              AppIconButton(
                icon: AppIcons.copy,
                semanticLabel: 'Copy username',
                tooltip: 'Copy username',
                iconSize: AppSizes.icon16,
                onPressed: me == null
                    ? null
                    : () => unawaited(
                        copyWithNotice(
                          ref.read(toastsProvider.notifier),
                          '@${me.username}',
                          'Username copied.',
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
