// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The account's linked devices: the list, each device's own sign-out, and
/// signing every other device out in one action.
///
/// Split out of `personal_account_sections.dart`, which had no line budget
/// left for the bulk sign-out this file adds.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../providers/providers.dart' show appInfoProvider;
import '../../../providers/live_events.dart';
import '../../../widgets/confirm_dialog.dart';
import 'devices_stale.dart';
import '../../../widgets/run_guarded.dart';
import 'settings_detail_row.dart';
import 'settings_empty.dart';
import 'settings_section_header.dart';
import '../providers/settings_actions.dart';
import '../../../widgets/load_error_block.dart';

const _signOutLabel = 'Sign out';

/// The account's devices, refetched when invalidated.
///
/// A sign-in from another device refetches it, so the device a banner warns
/// about is in the list that banner points to.
final devicesProvider = FutureProvider.autoDispose<List<api.Device>>((ref) {
  final signIns = ref
      .watch(liveEventsProvider)
      .where((event) => event is api.NewDeviceSignIn)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(signIns.cancel);
  return ref.watch(settingsActionsProvider).listDevices();
});

class DevicesSection extends ConsumerStatefulWidget {
  const DevicesSection({super.key});

  @override
  ConsumerState<DevicesSection> createState() => _DevicesSectionState();
}

class _DevicesSectionState extends ConsumerState<DevicesSection> {
  bool _signingOutAll = false;

  /// Names of the devices a bulk sign-out could not reach, or null once
  /// cleared. Kept as names rather than a count: "someone is in my account,
  /// kick everyone else out" deserves to know exactly what is still signed
  /// in, not just that something is.
  String? _bulkError;

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(devicesProvider);

    return SettingsSectionCard(
      title: 'Devices',
      description: 'Everywhere this account is signed in.',
      children: devices.when(
        loading: () => const [
          Padding(
            padding: EdgeInsets.all(AppSpacing.s16),
            child: LinearProgressIndicator(),
          ),
        ],
        error: (e, _) => [
          LoadErrorBlock(
            message: 'Could not load devices.',
            onRetry: () => ref.invalidate(devicesProvider),
          ),
        ],
        data: (list) => list.isEmpty
            ? const [SettingsEmptyLine('No devices signed in.')]
            : _deviceRows(list),
      ),
    );
  }

  List<Widget> _deviceRows(List<api.Device> list) {
    final others = list.where((d) => !d.isCurrent).toList();
    final stale = staleDevices(list, DateTime.now());
    // This device first, so its row never moves.
    final recent = [
      ...list.where((d) => d.isCurrent),
      ...list.where((d) => !d.isCurrent && !stale.contains(d)),
    ];
    return [
      for (final device in recent)
        _DeviceRow(key: ValueKey(device.id), device: device),
      if (stale.isNotEmpty) ...[
        const SettingsGroupLabelRow('Not used recently'),
        for (final device in stale)
          _DeviceRow(key: ValueKey(device.id), device: device, dimmed: true),
        SettingsActionRow(
          message: 'Devices unused for over a week.',
          action: AppButton(
            label: 'Sign out unused',
            variant: AppButtonVariant.danger,
            size: AppButtonSize.sm,
            disabled: _signingOutAll,
            onPressed: () => _confirmRemoveStale(context, stale),
          ),
        ),
      ],
      if (others.isNotEmpty)
        SettingsActionRow(
          message: 'Lost a device? Sign out of everything except this one.',
          action: AppButton(
            label: 'Sign out others',
            variant: AppButtonVariant.danger,
            size: AppButtonSize.sm,
            disabled: _signingOutAll,
            onPressed: () => _confirmSignOutAllOthers(context, others),
          ),
        ),
      if (_bulkError case final error?)
        Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: AppErrorState(
            message: error,
            onDismiss: () => setState(() => _bulkError = null),
          ),
        ),
    ];
  }

  Future<void> _confirmSignOutAllOthers(
    BuildContext context,
    List<api.Device> others,
  ) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Sign out all other devices?',
      message:
          'Every device but this one is logged out right away and has to '
          'sign in again to use this account.',
      confirmLabel: 'Sign out all',
    );
    if (!confirmed || !mounted) return;
    await _signOutDevices(others);
  }

  Future<void> _confirmRemoveStale(
    BuildContext context,
    List<api.Device> stale,
  ) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Sign out devices not used recently?',
      message:
          'They are signed out and have to sign in again to use this account.',
      confirmLabel: _signOutLabel,
    );
    if (!confirmed || !mounted) return;
    await _signOutDevices(stale);
  }

  Future<void> _signOutDevices(List<api.Device> others) async {
    setState(() {
      _signingOutAll = true;
      _bulkError = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    final actions = container.read(settingsActionsProvider);
    final remaining = <String>[];
    for (final device in others) {
      try {
        await actions.removeDevice(device.id);
      } on api.ApiException catch (error, stack) {
        api.reportFailure(api.LogTag.ui, 'sign out a device', error, stack);
        remaining.add(device.name);
      }
    }
    container.invalidate(devicesProvider);
    if (!mounted) return;
    setState(() {
      _signingOutAll = false;
      _bulkError = remaining.isEmpty
          ? null
          : 'Could not sign out ${remaining.join(', ')}. Still signed in.';
    });
  }
}

/// The kind of thing a device is, guessed from the name it registered with
/// ("iPhone", "Linux - fedora", "desktop").
///
/// A guess, deliberately: the name is a free string the client picks at
/// sign-in, and the server stores no platform of its own. Getting it wrong
/// costs a slightly wrong glyph, and getting it right is what makes a list of
/// sessions scannable for the one you do not recognise.
IconData deviceIcon(String name, {String? clientKind}) {
  if (clientKind == 'ios' || clientKind == 'android') {
    return AppIcons.devicePhone;
  }
  final lower = name.toLowerCase();
  const phones = ['ios', 'iphone', 'ipad', 'android', 'phone', 'mobile'];
  const laptops = ['macbook', 'laptop', 'linux', 'fedora', 'ubuntu', 'debian'];
  if (phones.any(lower.contains)) return AppIcons.devicePhone;
  if (laptops.any(lower.contains)) return AppIcons.deviceLaptop;
  return AppIcons.deviceDesktop;
}

/// When a device was last seen, as a phrase rather than "Signed in" - which
/// every row said, about every device, and so told a reader nothing.
String lastUsed(int? lastSeenAt) {
  if (lastSeenAt == null) return 'Signed in';
  final elapsed = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch(lastSeenAt),
  );
  if (elapsed.inMinutes < 1) return 'Active now';
  return 'Last used ${formatRelativeAge(elapsed)}';
}

/// Names a device for the list: `Platform - host` as new builds send it,
/// and the older "iOS (localhost)" shape tidied to the same form.
///
/// A host that says nothing (the loopback name iOS used to report on every
/// iPhone) is dropped, so those rows read "iOS" rather than naming a host.
String devicePlatformLabel(String name) {
  final match = RegExp(r'^(.+) \((.+)\)$').firstMatch(name);
  if (match == null) return name;
  final host = match.group(2)!;
  if (host.toLowerCase().startsWith('localhost')) return match.group(1)!;
  return '${match.group(1)} - $host';
}

/// The mono detail line: client, version, last active and when it signed in,
/// which tells apart two sessions of the same client.
/// Absent (returns null) when the server carries no client kind or version -
/// a session opened before migration 0076, which falls back to [label]'s own
/// plain name and this row's plain, single-line shape.
///
/// [runningVersion] is what this app reports for itself; it replaces the
/// server's copy, which lags an update by up to a token refresh.
String? deviceDetailLine(api.Device device, {String? runningVersion}) {
  final kind = device.clientKind;
  final version = runningVersion ?? device.clientVersion;
  if (kind == null && version == null) return null;
  final client = [
    if (kind != null) kind,
    if (version != null) version,
  ].join(' ');
  final raw = lastUsed(device.lastSeenAt).replaceFirst('Last used ', '');
  final active = raw.replaceRange(0, 1, raw[0].toLowerCase());
  final session = device.signedInAt;
  final signedIn = session == null
      ? 'first signed in ${formatRelativeAgeMs(device.createdAt)}'
      : 'signed in ${formatRelativeAgeMs(session)}';
  // Wraps only between the parts, never inside one, on a narrow screen.
  return [
    client,
    active,
    signedIn,
  ].map((part) => part.replaceAll(' ', '\u00A0')).join('\u00A0· ');
}

/// One signed-in device, with its own "sign out" failure: a revoke that
/// cannot reach the server must say so on the row it was for, not vanish.
///
/// The button is always shown, behind a confirmation that says what it does:
/// signing a device out is rare and consequential enough that the pause the
/// popup adds is the right cost.
class _DeviceRow extends ConsumerStatefulWidget {
  const _DeviceRow({super.key, required this.device, this.dimmed = false});

  final api.Device device;
  final bool dimmed;

  @override
  ConsumerState<_DeviceRow> createState() => _DeviceRowState();
}

class _DeviceRowState extends ConsumerState<_DeviceRow>
    with GuardedActionState<_DeviceRow> {
  bool _busy = false;

  Future<void> _confirmSignOut() async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Sign out ${widget.device.name}?',
      message:
          'That device is logged out right away and has to sign in again '
          'to use this account.',
      confirmLabel: _signOutLabel,
    );
    if (!confirmed || !mounted) return;
    await _signOut();
  }

  Future<void> _signOut() async {
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'sign out that device',
      action: () =>
          ref.read(settingsActionsProvider).removeDevice(widget.device.id),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) ref.invalidate(devicesProvider);
  }

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    final running = device.isCurrent
        ? ref.watch(appInfoProvider).valueOrNull?.version
        : null;
    final detail =
        deviceDetailLine(
          device,
          runningVersion: running == null || running.isEmpty ? null : running,
        ) ??
        (device.isCurrent ? null : lastUsed(device.lastSeenAt));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsDetailRow(
          icon: deviceIcon(device.name, clientKind: device.clientKind),
          title: devicePlatformLabel(device.name),
          badge: device.isCurrent
              ? const AppBadge(
                  variant: AppBadgeVariant.tag,
                  label: 'This device',
                )
              : null,
          detail: detail,
          monoDetail: true,
          dimmed: widget.dimmed,
          trailing: device.isCurrent
              ? null
              : AppButton(
                  label: _signOutLabel,
                  size: AppButtonSize.sm,
                  semanticLabel: 'Sign out ${device.name}',
                  disabled: _busy,
                  onPressed: _confirmSignOut,
                ),
        ),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s8,
            ),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}
