// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The app-lock toggle, under Account & profile: whether opening slim-m
/// needs Face ID, a fingerprint, or the device passcode first.
///
/// Absent entirely off `supportsBiometricLock` (Linux desktop and the web,
/// where nothing answers a `local_auth` call) rather than shown and
/// disabled: a control that can never do anything is worse than no control.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart'
    show BiometricSupport, isWindowsHost, supportsBiometricLock;

import '../../../providers/app_lock_controller.dart'
    show biometricAuthChannelProvider;
import '../../../providers/app_lock_preference.dart';
import 'app_lock_notice_banner_host.dart' show appLockGaveUpMessage;
import 'settings_section_header.dart';
import 'settings_detail_row.dart';

class AppLockSection extends ConsumerStatefulWidget {
  const AppLockSection({super.key, this.supported, this.windows});

  /// Injectable for tests, which otherwise run on whatever host the suite
  /// itself is on (Linux in CI); the real build reads `supportsBiometricLock`.
  final bool? supported;

  /// Injectable for the same reason as [supported]; the real build reads `isWindowsHost`.
  final bool? windows;

  @override
  ConsumerState<AppLockSection> createState() => _AppLockSectionState();
}

class _AppLockSectionState extends ConsumerState<AppLockSection> {
  String? _error;

  String get _noLockMessage => (widget.windows ?? isWindowsHost)
      ? 'Set up a Windows PIN first.'
      : 'Set a screen lock on this device first.';

  Future<void> _toggle(bool next) async {
    final container = ProviderScope.containerOf(context, listen: false);
    if (!next) {
      setState(() => _error = null);
      await container.read(appLockPreferenceProvider.notifier).set(false);
      return;
    }
    final BiometricSupport support;
    try {
      support = await container
          .read(biometricAuthChannelProvider)
          .checkSupport();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'App lock support check failed',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() => _error = 'Could not check this device. Try again.');
      return;
    }
    if (!mounted) return;
    if (support != BiometricSupport.supported) {
      setState(
        () => _error = support == BiometricSupport.unsupported
            ? _noLockMessage
            : 'Could not check this device. Try again.',
      );
      return;
    }
    setState(() => _error = null);
    container.read(appLockNoScreenLockNoticeProvider.notifier).state = false;
    await container.read(appLockPreferenceProvider.notifier).set(true);
  }

  @override
  Widget build(BuildContext context) {
    if (!(widget.supported ?? supportsBiometricLock)) {
      return const SizedBox.shrink();
    }

    final enabled = ref.watch(appLockPreferenceProvider);
    final lostLock = ref.watch(appLockNoScreenLockNoticeProvider);
    final onWindows = widget.windows ?? isWindowsHost;
    final onAndroid =
        !onWindows && defaultTargetPlatform == TargetPlatform.android;
    final label = onWindows
        ? 'Require Windows Hello or PIN'
        : onAndroid
        ? 'Require fingerprint or screen lock'
        : 'Require Face ID or fingerprint';
    return SettingsSectionCard(
      title: 'App lock',
      description: 'Locks slim-m on this device, separate from your password.',
      children: [
        SettingsDetailRow(
          title: label,
          error: _error ?? (lostLock && !enabled ? appLockGaveUpMessage : null),
          onErrorDismiss: () {
            setState(() => _error = null);
            ref.read(appLockNoScreenLockNoticeProvider.notifier).state = false;
          },
          detail: onWindows
              ? 'Uses your Windows PIN if Hello is unavailable.'
              : 'Uses your device passcode if biometrics fail.',
          trailing: AppToggle(
            value: enabled,
            semanticLabel: onWindows
                ? 'Require Windows Hello or a PIN to open slim-m'
                : onAndroid
                ? 'Require a fingerprint or screen lock to open slim-m'
                : 'Require Face ID or a fingerprint to open slim-m',
            onChanged: (next) => unawaited(_toggle(next)),
          ),
        ),
      ],
    );
  }
}
