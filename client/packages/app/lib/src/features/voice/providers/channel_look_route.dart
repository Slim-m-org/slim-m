// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The route for moving onto a channel without committing to its call.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';

import '../../../routing/routes.dart';
import 'voice_flags.dart';

/// The route to land on [channel] by keyboard: a voice channel is looked over, with Join one press away, never joined.
/// A voice channel this account is already in opens plain, since there is nothing left to join.
String channelLookRoute(Channel channel, ProviderContainer container) {
  if (channel.kind != 'voice') return Routes.channel(channel.id);
  final inCall = container.read(voiceFlagsProvider).inCallStageFor(channel.id);
  return Routes.channel(channel.id, openDetails: !inCall);
}
