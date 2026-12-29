// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose picture and banner a settings row changes: your own, or a bot's by id.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart';
import 'user_profiles.dart';
import '../../../providers/session_scope.dart';

typedef PictureOwner = ({
  String id,
  String displayName,
  int? avatarUpdatedAt,
  int? bannerUpdatedAt,
});

/// Keyed by a bot's id, or null for the signed-in account; null while loading.
final pictureOwnerProvider = Provider.autoDispose
    .family<PictureOwner?, String?>((ref, botId) {
      if (botId == null) {
        final me = ref.watch(meProvider).valueOrNull;
        if (me == null) return null;
        return (
          id: me.id,
          displayName: me.displayName,
          avatarUpdatedAt: me.avatarUpdatedAt,
          bannerUpdatedAt: me.bannerUpdatedAt,
        );
      }
      final bot = ref.watch(userProfileProvider(botId)).valueOrNull;
      if (bot == null) return null;
      return (
        id: bot.id,
        displayName: bot.displayName,
        avatarUpdatedAt: bot.avatarUpdatedAt,
        bannerUpdatedAt: bot.bannerUpdatedAt,
      );
    });

/// One of a bot's two pictures.
typedef BotPicture = ({String botId, bool banner});

/// A failed change that finished after the bot's sheet was closed, until the next attempt.
final botPictureErrorProvider = StateProvider.family<String?, BotPicture>((
  ref,
  picture,
) {
  followSession(ref);
  return null;
});

/// Makes [botId]'s new picture show without waiting for the live event.
void refreshPictureOwner(ProviderContainer container, String? botId) {
  if (botId == null) {
    container.invalidate(meProvider);
  } else {
    container.read(batchProfilesControllerProvider.notifier).forget(botId);
  }
}
