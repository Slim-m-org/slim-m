// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The consent step before a module is installed or updated
/// (docs/decisions/0067-module-install-consent.md): what it can do in plain
/// words, then an explicit yes. A module from an unreviewed source needs the
/// admin to tick that they understand; a verified one is a lighter list and
/// the Install press is the yes.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart' show DockCatalog;
import 'dock_consent_sheet.dart';
import 'dock_host_access_card.dart';
import 'dock_schedule_card.dart' show dockEveryWords;

export 'dock_consent_sheet.dart' show DockAccessChoice, dockInstallConfirmKey;
export 'dock_verified_badge.dart' show DockVerifiedBadge;

/// Official-registry modules are verified; every community source is not.
bool dockIsVerified(String? source) => source == null || source == 'official';

/// The capabilities [manifest] asks for that the install being replaced did
/// not, with a first install asking for all of them.
List<String> newConsentCapabilities(
  api.DockManifest manifest,
  api.InstalledDockModule? installed,
) {
  final had = installed?.approvedCapabilities ?? const <String>[];
  return [
    for (final capability in grantableHostCapabilities(manifest.capabilities))
      if (!had.contains(capability) ||
          _widened(capability, manifest, installed))
        capability,
  ];
}

/// Whether an update takes back an approved power the admin has not seen:
/// every host power after a new build, new hosts for `net.fetch`, a changed
/// schedule, a new `events` subscription, a wider `data.store`, or a hook that
/// is new or reads more. Mirrors the server's rules in `http/dock/capabilities.rs`.
bool dockNeedsReapproval(
  String capability,
  api.DockManifest manifest,
  api.InstalledDockModule? installed,
) {
  if (installed == null) return false;
  final newBuild = installed.artifactSha256 != manifest.artifact.sha256;
  return switch (capability) {
    'message.post' || 'log.read' => newBuild,
    'interceptors' ||
    'permission.hook' => newBuild || !installed.coversHooksOf(manifest),
    api.kNetFetchCapability =>
      newBuild ||
          !dockSameHosts(
            installed.networkHosts,
            manifest.network?.hosts ?? const [],
          ),
    'schedule' =>
      newBuild || dockScheduleChanges(manifest, installed).isNotEmpty,
    'events' =>
      newBuild || dockNewSubscriptions(manifest, installed).isNotEmpty,
    'data.store' => newBuild || dockDataWidened(manifest, installed),
    // The record keeps neither the module's words nor its page, so a new version is the only sign they changed.
    'call.audio' ||
    dockWebAppCapability => newBuild || installed.version != manifest.version,
    _ => false,
  };
}

/// `message.post` is left to the access card's own "approved again" switch.
bool _widened(
  String capability,
  api.DockManifest manifest,
  api.InstalledDockModule? installed,
) =>
    capability != 'message.post' &&
    installed != null &&
    installed.approvedHostCapabilities.contains(capability) &&
    dockNeedsReapproval(capability, manifest, installed);

/// Event kinds [manifest] subscribes to that the installed build did not.
List<String> dockNewSubscriptions(
  api.DockManifest manifest,
  api.InstalledDockModule installed,
) => [
  for (final kind in manifest.subscriptions)
    if (!installed.subscriptions.contains(kind)) kind,
];

/// Whether [manifest] asks for more data room than the installed build had.
bool dockDataWidened(
  api.DockManifest manifest,
  api.InstalledDockModule installed,
) {
  final wanted = manifest.dataSchema;
  if (wanted == null) return false;
  final had = installed.dataSchema;
  return had == null || !had.covers(wanted);
}

/// Plain sentences for what an update changes about a module's reach or
/// timer, so the consent sheet can say "now every 5 minutes, was weekly".
List<String> dockConsentChanges(
  api.DockManifest manifest,
  api.InstalledDockModule? installed,
) {
  if (installed == null) return const [];
  final hosts = manifest.network?.hosts ?? const <String>[];
  final approved = installed.approvedHostCapabilities;
  final newSubscriptions = dockNewSubscriptions(manifest, installed);
  return [
    if (approved.contains(api.kNetFetchCapability) &&
        !dockSameHosts(installed.networkHosts, hosts))
      'Now reaches ${hosts.join(', ')}, was ${installed.networkHosts.join(', ')}.',
    if (approved.contains('schedule'))
      ...dockScheduleChanges(manifest, installed),
    if (approved.contains('events') && newSubscriptions.isNotEmpty)
      'Now listens for ${newSubscriptions.join(', ')}.',
    if (approved.contains('data.store') && dockDataWidened(manifest, installed))
      'Now asks for more room in its data store.',
  ];
}

/// The sentences for schedule entries that are new or run at another interval.
List<String> dockScheduleChanges(
  api.DockManifest manifest,
  api.InstalledDockModule installed,
) => [
  for (final next in manifest.schedules)
    switch (installed.schedules
        .where((s) => s.command == next.command)
        .firstOrNull) {
      null => 'Now runs ${next.command} ${dockEveryWords(next.everyMinutes)}.',
      final was when was.everyMinutes != next.everyMinutes =>
        '${next.command} now runs ${dockEveryWords(next.everyMinutes)}, '
            'was ${dockEveryWords(was.everyMinutes)}.',
      _ => null,
    },
].nonNulls.toList(growable: false);

/// Whether two host lists name the same hosts, in any order.
bool dockSameHosts(List<String> a, List<String> b) =>
    a.length == b.length && a.toSet().containsAll(b);

/// Whether the private-network yes [installed] holds still stands for [manifest].
bool dockLocalNetworkCarries(
  api.DockManifest manifest,
  api.InstalledDockModule? installed,
  Set<String> approved,
) =>
    (manifest.network?.local ?? false) &&
    approved.contains(api.kNetFetchCapability) &&
    installed != null &&
    installed.localNetworkApproved &&
    dockSameHosts(installed.networkHosts, manifest.network!.hosts);

/// Whether pressing Install should stop at the consent step first.
bool dockNeedsConsent({
  required List<String> newCapabilities,
  required bool verified,
  required bool firstInstall,
  bool withdrawn = false,
}) => newCapabilities.isNotEmpty || (firstInstall && !verified) || withdrawn;

/// The one consent sheet, as a yes or no: resolves true once the admin agrees.
///
/// [installed] is what is being replaced, so the sheet can say "from X to Y"
/// and mark which access is new. [title] and [intro] replace the headline and
/// the line above the list; [confirmLabel] and [cancelLabel] rename the buttons.
Future<bool> showDockInstallConsent(
  BuildContext context, {
  required api.DockManifest manifest,
  required List<String> capabilities,
  required bool verified,
  required bool isUpdate,
  api.InstalledDockModule? installed,
  bool localNetwork = false,
  List<String> changes = const [],
  String? withdrawnReason,
  String? title,
  String? intro,
  String? confirmLabel,
  String? cancelLabel,
}) async {
  final choice = await showAppSheet<DockAccessChoice>(
    context,
    scrolls: true,
    builder: (context) => DockConsentSheet(
      manifest: manifest,
      capabilities: capabilities,
      verified: verified,
      isUpdate: isUpdate,
      installed: installed,
      approved: capabilities.toSet(),
      localNetwork: localNetwork,
      title: title,
      intro: intro,
      changes: changes,
      withdrawnReason: withdrawnReason,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
    ),
  );
  return choice != null;
}

/// The same sheet with a switch per access, for a first install; null when cancelled.
Future<DockAccessChoice?> showDockInstallChoice(
  BuildContext context, {
  required api.DockManifest manifest,
  required bool verified,
  required Set<String> approved,
  required bool localNetwork,
  String? withdrawnReason,
}) => showAppSheet<DockAccessChoice>(
  context,
  scrolls: true,
  builder: (context) => DockConsentSheet(
    manifest: manifest,
    capabilities: grantableHostCapabilities(manifest.capabilities),
    verified: verified,
    isUpdate: false,
    approved: approved,
    localNetwork: localNetwork,
    choose: true,
    withdrawnReason: withdrawnReason,
  ),
);

/// Why the registry withdrew [manifest]'s version in the list [source] shows, or null when it did not.
String? dockWithdrawnReason(
  DockCatalog? catalog,
  String? source,
  api.DockManifest manifest,
) {
  if (catalog == null) return null;
  final listed = source == null
      ? catalog.entries
      : [
          for (final s in catalog.sections)
            if (s.source.id == source) ...s.entries,
        ];
  final entry = listed.where((e) => e.id == manifest.id).firstOrNull;
  if (entry == null || !entry.withdrawn.contains(manifest.version)) return null;
  return entry.withdrawnReason ?? 'No reason was given.';
}
