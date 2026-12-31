// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose pictures a settings row changes: your own, or a bot's by id.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import 'user_profiles.dart';
import '../../../providers/session_scope.dart';

typedef PictureOwner = ({
  String id,
  String displayName,
  int? avatarUpdatedAt,
  int? bannerUpdatedAt,
  int? callTilePictureUpdatedAt,

  /// A bot's tile picture that its tile does not stand on.
  bool tilePictureUnused,
});

/// Keyed by a bot's id, or null for the signed-in account; null while loading.
final pictureOwnerProvider = Provider.autoDispose.family<PictureOwner?, String?>((
  ref,
  botId,
) {
  if (botId == null) {
    final me = ref.watch(meProvider).valueOrNull;
    if (me == null) return null;
    return (
      id: me.id,
      displayName: me.displayName,
      avatarUpdatedAt: me.avatarUpdatedAt,
      bannerUpdatedAt: me.bannerUpdatedAt,
      callTilePictureUpdatedAt: me.callTilePictureUpdatedAt,
      tilePictureUnused: false,
    );
  }
  final bot = ref.watch(userProfileProvider(botId)).valueOrNull;
  if (bot == null) return null;
  // The profile names a tile picture only while the tile stands on it; the bot list always.
  final listed = ref
      .watch(botsProvider)
      .valueOrNull
      ?.where((b) => b.userId == botId)
      .firstOrNull
      ?.callTilePictureUpdatedAt;
  final shown = bot.callTilePictureUpdatedAt;
  return (
    id: bot.id,
    displayName: bot.displayName,
    avatarUpdatedAt: bot.avatarUpdatedAt,
    bannerUpdatedAt: bot.bannerUpdatedAt,
    callTilePictureUpdatedAt: shown ?? listed,
    tilePictureUnused: shown == null && listed != null,
  );
});

/// The pictures a profile has.
enum ProfilePicture { avatar, banner, callTile }

typedef BotPicture = ({String botId, ProfilePicture which});

/// A failed change that finished after the bot's sheet was closed, until the next attempt.
final botPictureErrorProvider = StateProvider.family<String?, BotPicture>((
  ref,
  picture,
) {
  followSession(ref);
  return null;
});

/// Reads [botId]'s pictures again without waiting for the live event; done once they are in.
Future<void> refreshPictureOwner(
  ProviderContainer container,
  String? botId,
) async {
  if (botId == null) {
    container.invalidate(meProvider);
    await container.read(meProvider.future);
    return;
  }
  final profiles = container.read(batchProfilesControllerProvider.notifier)
    ..forget(botId);
  container.invalidate(botsProvider);
  await (profiles.profile(botId), container.read(botsProvider.future)).wait;
}
