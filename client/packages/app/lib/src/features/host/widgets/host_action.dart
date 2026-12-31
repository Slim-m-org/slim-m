// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One request to the host at a time, and its failure for the widget that
/// asked.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show HostTripFor;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../providers/host.dart';
import '../providers/host_words.dart';

mixin HostActionState<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// The name of the request that is on its way, for the button that sent it.
  String? _running;
  String? _failure;

  bool get isBusy => _running != null;

  bool isRunning(String whatFailed) => _running == whatFailed;

  HostController get host => ref.read(hostProvider.notifier);

  /// Whether [action] worked; [whatFailed] reads "Could not ...".
  Future<bool> ask(String whatFailed, Future<void> Function() action) async {
    if (isBusy) return false;
    setState(() {
      _running = whatFailed;
      _failure = null;
    });
    String? failure;
    try {
      await action();
    } on Object catch (error, stack) {
      failure = hostFailure(whatFailed, error, stack);
    }
    if (!mounted) return failure == null;
    setState(() {
      _running = null;
      _failure = failure;
    });
    return failure == null;
  }

  static const toDiscord = 'open Discord';

  /// Goes to Discord for [purpose], in the browser.
  Future<void> goToDiscord(HostTripFor purpose, {String? text}) {
    final controller = host;
    final launcher = ref.read(externalUrlLauncherProvider);
    return ask(toDiscord, () async {
      final url = await controller.startTrip(purpose, text: text);
      await openExternalHttpUrl(url, launcher: launcher);
    });
  }

  /// The last failure, or nothing.
  Widget failureShown() => switch (_failure) {
    null => const SizedBox.shrink(),
    final failure => Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s12),
      child: AppErrorState(
        message: failure,
        onDismiss: () => setState(() => _failure = null),
      ),
    ),
  };
}
