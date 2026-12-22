// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a canvas channel's chat is docked open, kept per channel.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Closed until opened, and its own per channel: the voice chat flag is one global bool, which would leave chat docked in every canvas channel.
final canvasChannelChatOpenProvider = StateProvider.family<bool, String>(
  (ref, channelId) => false,
);

/// Bumped each time a navigation asks to read this channel's chat, so a second ask while the board is already open still arrives.
final canvasChatArrivalProvider = StateProvider.family<int, String>(
  (ref, channelId) => 0,
);

/// The navigator holding this channel's chat sheet, so no second one is stacked over it; a navigator that was unmounted no longer counts.
final canvasChatSheetOpenProvider =
    StateProvider.family<NavigatorState?, String>((ref, channelId) => null);
