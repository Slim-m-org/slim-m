// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "How others see you": the profile card's own banner, header, about and
/// roles, drawn for you as anyone else would see them.
///
/// Name, handle, colour and join date come from [meProvider] and the unsaved
/// pronouns and about text from [profileDraftProvider], so it follows edits as
/// they are typed. Only the roles need [userProfileProvider]: `Me` carries none.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../members/providers/profile_draft.dart';
import '../../../providers/providers.dart';
import '../../members/providers/user_profiles.dart';
import '../../members/widgets/profile_card_preview.dart';

class SettingsProfilePreview extends ConsumerWidget {
  const SettingsProfilePreview({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider).valueOrNull;
    if (me == null) return const SizedBox.shrink();
    final draft = ref.watch(profileDraftProvider);
    final held = ref.watch(userProfileProvider(me.id)).valueOrNull;
    final pronouns = (draft.pronouns ?? me.pronouns ?? '').trim();
    final about = (draft.about ?? me.about ?? '').trim();
    final profile = api.UserProfile(
      id: me.id,
      username: me.username,
      displayName: me.displayName,
      createdAt: me.createdAt,
      avatarUpdatedAt: me.avatarUpdatedAt,
      bannerUpdatedAt: me.bannerUpdatedAt,
      roles: held?.roles ?? const [],
      roleIds: held?.roleIds ?? const [],
      roleColors: held?.roleColors ?? const [],
      roleColorsRgb: held?.roleColorsRgb ?? const [],
      statusText: me.statusText,
      pronouns: pronouns.isEmpty ? null : pronouns,
      about: about,
      profileColor: me.profileColor,
      profileColorRgb: me.profileColorRgb,
      profileRing: me.profileRing,
    );

    return ProfileCardPreview(
      profile: profile,
      description: 'Updates as you edit below.',
    );
  }
}
