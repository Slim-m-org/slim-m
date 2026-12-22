// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sideloaded apk's Update action, shared by the update banner and the
/// About card so the two cannot disagree about it.
library;

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:url_launcher/url_launcher.dart';

import '../providers/providers.dart';
import '../widgets/confirm_dialog.dart';
import 'self_update/android_apk_update.dart';
import 'update_action.dart' show inACall;
import 'update_check.dart';

/// Downloads, verifies and offers the apk to the installer; anything that
/// stops it, an older release with no apk in its manifest included, opens
/// the release page instead so the button always gets somewhere.
Future<void> updateApk(
  BuildContext context,
  WidgetRef ref,
  ClientUpdate update,
) async {
  if (inACall(ref) && !await _confirmDropCall(context)) return;
  if (!context.mounted) return;
  final busy = ref.read(apkUpdateBusyProvider.notifier);
  final run = ref.read(apkUpdateRunnerProvider);
  busy.state = true;
  try {
    final info = await ref.read(appInfoProvider.future);
    if (await run(info.version) == null) await _openRelease(update);
  } catch (error, stack) {
    reportFailure(LogTag.platform, 'update the apk', error, stack);
    await _openRelease(update);
  } finally {
    busy.state = false;
  }
}

Future<bool> _confirmDropCall(BuildContext context) => confirmChoice(
  context,
  title: 'Update during a call?',
  message:
      'Installing the update restarts slim-m and ends your call. '
      'Update now, or wait until the call is over.',
  confirmLabel: 'Update now',
  cancelLabel: 'Not now',
);

/// Best-effort: a device with nothing registered for the url does nothing rather than throwing.
Future<void> _openRelease(ClientUpdate update) async {
  final uri = Uri.tryParse(update.releaseUrl);
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}
