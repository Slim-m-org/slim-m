// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a desktop notification shows the message itself or only who sent
/// it. Per device and on by default: the desktop shows its own notifications
/// from messages it already has, unlike a phone's push, which is governed by
/// the account-wide lock screen setting instead.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/preference_controller.dart';

const desktopMessageTextKey = 'slimm.notifications.desktop_message_text';

class DesktopMessageTextController extends BoolPreferenceController {
  DesktopMessageTextController()
    : super(storageKey: desktopMessageTextKey, fallback: true);
}

final desktopMessageTextProvider =
    NotifierProvider<DesktopMessageTextController, bool>(
      DesktopMessageTextController.new,
    );
