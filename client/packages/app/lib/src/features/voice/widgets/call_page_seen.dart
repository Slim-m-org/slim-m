// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a call page may open its microphone without a press: the person still has it before them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../providers/app_lifecycle.dart';
import '../../../providers/chrome_cover.dart';
import '../../../providers/overlay_cover.dart';
import '../../../routing/pane_room.dart';
import '../../../routing/router_position.dart';
import '../providers/voice_text_tab.dart' show voiceChatPaneVisibleProvider;

/// The page's own route knows only what covers it in the shell's navigator; the rest lies in the root one or above both, where an open drawer counts too.
/// A join that was [pressed] for is taken back only by going elsewhere or a full view over the page: a sheet, a dialog, a menu, the page's own chat, the open list or somebody else's ring does not.
/// On a computer the window may be behind another; people look elsewhere while they wait there.
bool isCallPageSeen(
  BuildContext context,
  WidgetRef ref,
  String channelId, {
  bool pressed = false,
}) {
  final router = GoRouter.maybeOf(context);
  if (router != null && channelOnTop(router) != channelId) return false;
  if (ref.read(phonePutAwayProvider)) return false;
  final overlays = ref.read(overlayCoverProvider);
  if (pressed) {
    return !_isUnderPage(context) &&
        !overlays.hasPagelessView &&
        !ref.read(appShutProvider);
  }
  if (ModalRoute.of(context)?.isCurrent == false) return false;
  if (overlays.topPageless != null) return false;
  if (ref.read(appChromeCoversPageProvider)) return false;
  return !ref.read(voiceChatPaneVisibleProvider) ||
      PaneRoom.sidePaneDocks(context);
}

/// Whether the page's own navigator has something on top of it that is no sheet, dialog or menu.
bool _isUnderPage(BuildContext context) {
  final page = ModalRoute.of(context);
  if (page?.isCurrent != false) return false;
  // A page over this one moves this one aside, which still shows with a sheet over that page.
  if (page?.secondaryAnimation?.isDismissed == false) return true;
  Route<dynamic>? top;
  // Answering true at once pops nothing; it is how a navigator tells its top route.
  Navigator.of(context).popUntil((route) {
    top = route;
    return true;
  });
  return top is! PopupRoute;
}
