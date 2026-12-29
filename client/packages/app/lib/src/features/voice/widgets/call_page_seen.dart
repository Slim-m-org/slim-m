// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a call page may open its microphone without a press: the person still has it before them.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../providers/app_lifecycle.dart';
import '../../../providers/chrome_cover.dart';
import '../../../providers/overlay_cover.dart';
import '../../../routing/pane_room.dart';
import '../../channels/widgets/channel_rail.dart' show channelIdInPath;
import '../providers/voice_text_tab.dart' show voiceChatPaneVisibleProvider;

/// The page's own route knows only what covers it in the shell's navigator; the rest lies in the root one or above both, where an open drawer counts too.
/// On a computer the window may be behind another; people look elsewhere while they wait there.
bool isCallPageSeen(BuildContext context, WidgetRef ref, String channelId) {
  final router = GoRouter.maybeOf(context);
  if (router != null && !_showsChannel(router, channelId)) return false;
  if (ModalRoute.of(context)?.isCurrent == false) return false;
  if (ref.read(overlayCoverProvider).topPageless != null) return false;
  if (ref.read(appChromeCoversPageProvider)) return false;
  if (ref.read(voiceChatPaneVisibleProvider) &&
      !PaneRoom.sidePaneDocks(context)) {
    return false;
  }
  return !isBackgroundedOnPhone(
    ref.read(appLifecycleProvider),
    mobile: ref.read(mobileLifecycleHostProvider) || _isPhoneBrowser,
  );
}

bool get _isPhoneBrowser =>
    kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

/// A pushed page such as Settings leaves the router's own uri at the channel under it, so the page on top is asked for its address.
bool _showsChannel(GoRouter router, String channelId) {
  final shown = router.routerDelegate.currentConfiguration;
  if (shown.isEmpty) return false;
  final top = shown.last;
  final uri = top is ImperativeRouteMatch ? top.matches.uri : shown.uri;
  return channelIdInPath(uri.path) == channelId;
}
