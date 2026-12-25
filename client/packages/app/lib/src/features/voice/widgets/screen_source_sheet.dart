// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Choosing which screen to share, on the desktops that make the app ask.
/// Built on `device_choice_sheet.dart`, the shape `camera_source_sheet.dart`
/// shares.
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'device_choice_sheet.dart';
import 'share_source_picture.dart';

/// The line under the title; on Linux it says that a window's share carries every app's sound, on Windows what an application share sends, which windows cannot be shared and when sharing slim-m's own ends.
String screenSourceCaption(
  List<ScreenShareSource> sources, {
  TargetPlatform? platform,
}) {
  const base = 'Everyone in the call sees it until you stop.';
  final on = platform ?? defaultTargetPlatform;
  if (on == TargetPlatform.linux && sources.any((s) => s.isWindow)) {
    return '$base With device audio on, they also hear your other apps.';
  }
  if (on != TargetPlatform.windows) return base;
  return [
    base,
    if (sources.any((s) => s.isApplication))
      'An application shares all its windows and only its sound.',
    if (sources.any((s) => s.isWindow))
      'Minimized windows and fullscreen games cannot be shared as a window.',
    if (sources.any((s) => s.isOwnWindow))
      'Sharing the slim-m window ends when you minimize it or close it to the tray.',
  ].join(' ');
}

/// The picker's title, naming only the kinds of source it lists.
String screenSourceTitle(List<ScreenShareSource> sources) {
  final kinds = [
    'screen',
    if (sources.any((s) => s.isApplication)) 'application',
    if (sources.any((s) => s.isWindow)) 'window',
  ];
  if (kinds.length == 1) return 'Share a screen';
  final last = kinds.removeLast();
  return 'Share a ${kinds.join(', ')} or $last';
}

/// The icon that tells a screen, an application and a window apart.
IconData screenSourceIcon(ScreenShareSource source) {
  if (source.isApplication) return AppIcons.shareApplication;
  return source.isWindow ? AppIcons.windowRestore : AppIcons.screenShare;
}

/// Some windows report no title; a blank row cannot be told from its neighbours.
String screenSourceLabel(ScreenShareSource source) {
  if (source.name.trim().isNotEmpty) return source.name;
  if (source.isApplication) return 'Untitled application';
  return source.isWindow ? 'Untitled window' : 'Untitled screen';
}

/// Returns the chosen source, or null if the sheet was dismissed.
///
/// [selectedId] marks whichever source is already in effect - non-null when
/// this reopens to switch source while a share is already running, so the
/// sheet shows what is live rather than looking freshly blank. It only ever
/// preselects a row; every entry, including that one, stays fully choosable.
Future<ScreenShareSource?> showScreenSourceSheet(
  BuildContext context,
  List<ScreenShareSource> sources, {
  String? selectedId,
  Rect? anchorRect,
}) {
  final choice = showDeviceChoice<ScreenShareSource>(
    context,
    title: screenSourceTitle(sources),
    caption: screenSourceCaption(sources),
    icon: AppIcons.screenShare,
    iconOf: screenSourceIcon,
    pictureOf: sharePictureOf,
    items: sources,
    labelOf: screenSourceLabel,
    anchorRect: anchorRect,
    isSelected: selectedId == null ? null : (s) => s.id == selectedId,
  );
  return choice.whenComplete(dropShareSourcePictures);
}
