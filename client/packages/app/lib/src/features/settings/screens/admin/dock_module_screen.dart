// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A module's full manifest, drilled into from [DockPane]: `GET
/// /space/dock/modules/{id}`, plus the install/enable/disable/uninstall
/// actions - `docs/decisions/0021-modules-and-the-dock.md`'s lifecycle on one
/// screen.
///
/// Everything a module will add is shown before an admin ever installs it:
/// the permissions it registers into the role editor and the host
/// capabilities it asks for, so approval happens with the whole picture in
/// view rather than after the fact.
///
/// A routed screen rather than a sheet: the Dock is itself a modal, and a
/// sheet opened from it stacked a second scrim and a second panel over the
/// first. This is the same drill-down every other settings screen uses, so
/// the way back is the app bar's own back arrow. Who may use it is a row here,
/// not a further screen.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../channels/providers/channel_permissions.dart'
    show myVisibleChannelsProvider;
import '../../../modules/providers/app_launch.dart';
import '../../../modules/providers/module_panels.dart';
import '../../../modules/providers/code_block_runner.dart';
import '../../../composer/providers/slash_command.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/toasts.dart';
import '../../providers/dock_connector_token.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../routing/routes.dart';
import '../../../../widgets/run_guarded.dart';
import '../settings_screen_scaffold.dart';
import '../../widgets/admin_token_password.dart';
import 'dock_module_view.dart';
import 'dock_host_access_card.dart';
import 'dock_connector_consent.dart';
import 'dock_host_run_ask.dart' show dockApproveAll;
import 'dock_file_install.dart';
import 'dock_install_consent.dart';

class DockModuleScreen extends ConsumerStatefulWidget {
  const DockModuleScreen({super.key, required this.moduleId, this.source});

  final String moduleId;

  /// The community source this module was opened from; null is the official
  /// one.
  final String? source;

  @override
  ConsumerState<DockModuleScreen> createState() => _DockModuleScreenState();
}

class _DockModuleScreenState extends ConsumerState<DockModuleScreen>
    with GuardedActionState<DockModuleScreen> {
  bool _busy = false;

  StateController<String?> get _tokenSlot =>
      ref.read(dockConnectorTokenProvider(widget.moduleId).notifier);

  /// Set by a first install, so the role switches open at once.
  bool _rolesOpen = false;

  /// The switches the admin has flipped, or null to show what is installed.
  Set<String>? _hostApproved;

  /// What the switches show: the admin's edits, else what this space approved,
  /// limited to what [manifest] declares and the host can grant.
  Set<String> _approvedFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
  ) {
    final grantable = grantableHostCapabilities(manifest.capabilities);
    final carried = installed?.approvedHostCapabilities ?? const <String>[];
    final chosen = _hostApproved ?? carried;
    return {
      for (final capability in grantable)
        if (chosen.contains(capability) &&
            (_hostApproved != null ||
                !dockNeedsReapproval(capability, manifest, installed)))
          capability,
    };
  }

  /// The second yes for the local network, null until the admin flips it.
  bool? _localNetwork;

  /// Whether the local network switch is on: only under an approved
  /// `net.fetch` on a manifest that asks, and never inherited by new hosts.
  bool _localFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
    Set<String> approved,
  ) {
    if (!(manifest.network?.local ?? false) ||
        !approved.contains(api.kNetFetchCapability)) {
      return false;
    }
    return _localNetwork ??
        dockLocalNetworkCarries(manifest, installed, approved);
  }

  List<String> _reapprovalsFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
  ) => [
    if (_hostApproved == null && installed != null)
      for (final c in installed.approvedHostCapabilities)
        if (dockNeedsReapproval(c, manifest, installed)) c,
  ];

  /// Approves what this version asks again and installs it, the explicit way out of the notice.
  void _approveAgain(
    api.DockManifest manifest,
    api.InstalledDockModule installed,
  ) {
    final next = {
      ..._approvedFor(manifest, installed),
      ..._reapprovalsFor(manifest, installed),
    };
    setState(() => _hostApproved = next);
    unawaited(_install(manifest, wasInstalled: true));
  }

  void _toggleHostCapability(String capability, bool approved) {
    final installed = ref
        .read(dockCatalogProvider)
        .valueOrNull
        ?.installedFor(widget.moduleId);
    final manifest = ref
        .read(dockManifestFor(widget.moduleId, widget.source))
        .valueOrNull;
    if (manifest == null) return;
    setState(() {
      final next = {..._approvedFor(manifest, installed)};
      approved ? next.add(capability) : next.remove(capability);
      if (capability == api.kNetFetchCapability) _localNetwork = false;
      _hostApproved = next;
    });
  }

  /// Installs, or updates: the same call either way.
  ///
  /// Re-installing at a new version is what an update is here. The server
  /// upserts the row, leaves `enabled` alone, and only drops permission rows
  /// the new manifest no longer declares, so grants for surviving keys survive
  /// with it (`store/modules.rs`). There is deliberately no separate route.
  ///
  /// [wasInstalled] is an argument, not read from the catalog again: only a
  /// first install asks who may use the module. An update has its answer, and
  /// that screen again would read as though last month's switches were lost.
  Future<void> _install(
    api.DockManifest manifest, {
    bool wasInstalled = false,
  }) async {
    if (manifest.isConnector) return _installConnector(manifest, wasInstalled);
    final current = ref
        .read(dockCatalogProvider)
        .valueOrNull
        ?.installedFor(manifest.id);
    var consented = false;
    if (!wasInstalled &&
        grantableHostCapabilities(manifest.capabilities).isNotEmpty) {
      final initial = _approvedFor(manifest, current);
      final choice = await showDockInstallChoice(
        context,
        manifest: manifest,
        verified: dockIsVerified(widget.source),
        approved: initial,
        localNetwork: _localFor(manifest, current, initial),
        withdrawnReason: _withdrawnReason(manifest),
      );
      if (choice == null || !mounted) return;
      consented = true;
      setState(() {
        _hostApproved = choice.approved;
        _localNetwork = choice.localNetwork;
      });
    }
    final approved = _approvedFor(manifest, current);
    if (!consented &&
        !await _consented(manifest, current, approved, wasInstalled)) {
      return;
    }
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: wasInstalled
          ? 'update ${api.notForLog(manifest.name)}'
          : 'install ${api.notForLog(manifest.name)}',
      action: () => ref
          .read(apiProvider)
          .installDockModule(
            moduleId: manifest.id,
            version: manifest.version,
            approvedHostCapabilities: approved.toList()..sort(),
            approveLocalNetwork: manifest.network == null
                ? null
                : _localFor(manifest, current, approved),
            reviewedDigest: manifest.reviewDigest,
            source: widget.source,
          ),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _hostApproved = null;
        _localNetwork = null;
      }
    });
    if (ok) await _afterInstall(manifest, wasInstalled);
  }

  /// A connector asks its own consent and is approved everything it asks for.
  Future<void> _installConnector(
    api.DockManifest manifest,
    bool wasInstalled,
  ) async {
    final agreed = await showDockConnectorConsent(
      context,
      manifest: manifest,
      verified: dockIsVerified(widget.source),
      isUpdate: wasInstalled,
      withdrawnReason: _withdrawnReason(manifest),
    );
    if (!agreed || !mounted) return;
    final tokenSlot = _tokenSlot;
    setState(() => _busy = true);
    String? token;
    final client = ref.read(apiProvider);
    var done = false;
    final phrase = wasInstalled
        ? 'update ${api.notForLog(manifest.name)}'
        : 'install ${api.notForLog(manifest.name)}';
    final guarded = await guard(
      whatFailed: phrase,
      action: () async {
        done = await runWithAdminPassword(
          context,
          needed: holdsAdministrator(manifest.connectorPermissions),
          title: 'Confirm with your password',
          description:
              'A connector with Administrator keeps its power past any password change.',
          submitLabel: wasInstalled ? 'Update' : 'Install',
          whatFailed: phrase,
          run: (password) async {
            token = (await client.installDockModule(
              moduleId: manifest.id,
              version: manifest.version,
              reviewedDigest: manifest.reviewDigest,
              source: widget.source,
              connector: api.ConnectorApproval(
                permissions: manifest.connectorPermissions,
                hostRun: dockApproveAll(manifest.hostRun),
                password: password,
              ),
            )).connectorToken;
          },
        );
      },
    );
    final ok = guarded && done;
    if (token != null) tokenSlot.state = token;
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) await _afterInstall(manifest, wasInstalled);
  }

  Future<void> _newConnectorToken(String name) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Make a new token for $name?',
      message:
          'The old token stops working at once, so the connector is offline '
          'until you give it the new one.',
      confirmLabel: 'New token',
    );
    if (!confirmed || !mounted) return;
    final tokenSlot = _tokenSlot;
    setState(() => _busy = true);
    String? token;
    final client = ref.read(apiProvider);
    final held = ref
        .read(dockCatalogProvider)
        .valueOrNull
        ?.installedFor(widget.moduleId)
        ?.connectorPermissions;
    await guard(
      whatFailed: 'make a new token for ${api.notForLog(name)}',
      action: () => runWithAdminPassword(
        context,
        needed: holdsAdministrator(held),
        title: 'Confirm with your password',
        description:
            'A connector with Administrator keeps its power past any password change.',
        submitLabel: 'New token',
        whatFailed: 'make a new token for ${api.notForLog(name)}',
        run: (password) async => token = await client.reissueConnectorToken(
          widget.moduleId,
          password: password,
        ),
      ),
    );
    if (token != null) tokenSlot.state = token;
    if (!mounted) return;
    setState(() => _busy = false);
  }

  String? _withdrawnReason(api.DockManifest manifest) => dockWithdrawnReason(
    ref.read(dockCatalogProvider).valueOrNull,
    widget.source,
    manifest,
  );

  /// False when the admin declined or left the screen; true when no consent was due.
  Future<bool> _consented(
    api.DockManifest manifest,
    api.InstalledDockModule? current,
    Set<String> approved,
    bool wasInstalled,
  ) async {
    final asked = newConsentCapabilities(manifest, current);
    final verified = dockIsVerified(widget.source);
    final needed = dockNeedsConsent(
      newCapabilities: asked,
      verified: verified,
      firstInstall: !wasInstalled,
      withdrawn: _withdrawnReason(manifest) != null,
    );
    if (!needed) return true;
    final agreed = await showDockInstallConsent(
      context,
      manifest: manifest,
      capabilities: asked,
      verified: verified,
      isUpdate: wasInstalled,
      installed: current,
      localNetwork: _localFor(manifest, current, approved),
      changes: dockConsentChanges(manifest, current),
      withdrawnReason: _withdrawnReason(manifest),
    );
    return agreed && mounted;
  }

  Future<void> _afterInstall(
    api.DockManifest manifest,
    bool wasInstalled,
  ) async {
    ref
        .read(toastsProvider.notifier)
        .show(
          wasInstalled
              ? '${manifest.name} updated to v${manifest.version}'
              : '${manifest.name} installed',
          severity: AppToastSeverity.success,
        );
    ref.invalidate(dockCatalogProvider);
    ref.invalidate(modulePermissionsProvider);
    // A new version can declare different extension points; see this doc.
    ref.invalidate(codeBlockRunnerProvider);
    ref.invalidate(slashCommandProvider);
    ref.invalidate(appLaunchProvider);
    ref.invalidate(modulePanelsProvider);
    if (wasInstalled || !mounted) return;
    // Installed is not usable until somebody is granted it; see the role access card's doc.
    if (manifest.permissions.isNotEmpty) {
      setState(() => _rolesOpen = true);
    } else {
      // Nothing to grant, so there is no later moment to turn it on at.
      await _setEnabled(manifest.name, true);
    }
  }

  Future<void> _setEnabled(String name, bool enabled) async {
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: enabled
          ? 'enable ${api.notForLog(name)}'
          : 'disable ${api.notForLog(name)}',
      action: () => enabled
          ? ref.read(apiProvider).enableDockModule(widget.moduleId)
          : ref.read(apiProvider).disableDockModule(widget.moduleId),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      ref.invalidate(dockCatalogProvider);
      ref.invalidate(codeBlockRunnerProvider);
      ref.invalidate(slashCommandProvider);
      ref.invalidate(appLaunchProvider);
      ref.invalidate(modulePanelsProvider);
    }
  }

  Future<void> _setScheduleChannel(String? channelId) async {
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'choose where ${widget.moduleId} posts',
      action: () => ref
          .read(apiProvider)
          .setDockModuleScheduleChannel(widget.moduleId, channelId),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) ref.invalidate(dockCatalogProvider);
  }

  Future<void> _clearStorage(String name) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Clear what $name stored?',
      message:
          'It forgets everything it saved for this space, including what its '
          'page keeps for members. It stays installed with the same access.',
      confirmLabel: 'Clear data',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'clear what ${api.notForLog(name)} stored',
      action: () =>
          ref.read(apiProvider).clearDockModuleStorage(widget.moduleId),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) ref.invalidate(dockCatalogProvider);
  }

  Future<void> _export(api.DockManifest manifest) async {
    setState(() => _busy = true);
    await exportDockModuleToFile(context, guard, manifest);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _uninstall(String name) async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Uninstall $name?',
      message:
          'Removes it from this space along with every permission it '
          'registered and every role grant of them. This cannot be undone.',
      confirmLabel: 'Uninstall',
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final ok = await guard(
      whatFailed: 'uninstall ${api.notForLog(name)}',
      action: () => ref.read(apiProvider).uninstallDockModule(widget.moduleId),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      _tokenSlot.state = null;
      ref.invalidate(dockCatalogProvider);
      ref.invalidate(modulePermissionsProvider);
      ref.invalidate(codeBlockRunnerProvider);
      ref.invalidate(slashCommandProvider);
      ref.invalidate(appLaunchProvider);
      ref.invalidate(modulePanelsProvider);
      // Back to the list: this module's own screen no longer describes anything installed.
      if (mounted) closeToDock(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manifest = ref.watch(dockManifestFor(widget.moduleId, widget.source));
    final catalog = ref.watch(dockCatalogProvider).valueOrNull;
    final installed = catalog?.installedFor(widget.moduleId);
    final textChannels = [
      for (final c
          in ref.watch(myVisibleChannelsProvider).valueOrNull ??
              const <api.Channel>[])
        if (c.kind == 'text') c,
    ];
    final sourceRepo = widget.source == null
        ? null
        : catalog?.sections
                  .where((s) => s.source.id == widget.source)
                  .firstOrNull
                  ?.source
                  .repo ??
              installed?.sourceRepo;

    return SettingsScreenScaffold(
      title: manifest.valueOrNull?.name ?? 'Module',
      backTooltip: 'Back to Modules',
      backFallback: Routes.adminDock,
      scrollable: false,
      padding: EdgeInsets.zero,
      child: AppAsyncView<api.DockManifest>(
        value: AppAsyncState(data: manifest.valueOrNull, error: manifest.error),
        center: false,
        errorMessage: 'Could not load this module.',
        onRetry: () =>
            ref.invalidate(dockManifestFor(widget.moduleId, widget.source)),
        data: (context, m) => DockManifestView(
          manifest: m,
          sourceRepo: sourceRepo,
          verified: dockIsVerified(widget.source),
          installed: installed,
          withdrawnReason: _withdrawnReason(m),
          approvedHostCapabilities: _approvedFor(m, installed),
          reapprove: _reapprovalsFor(m, installed),
          onApproveAgain: installed == null
              ? null
              : () => _approveAgain(m, installed),
          localNetworkApproved: _localFor(
            m,
            installed,
            _approvedFor(m, installed),
          ),
          onLocalNetworkChanged: (v) => setState(() => _localNetwork = v),
          scheduleChannels: textChannels,
          onScheduleChannel: _setScheduleChannel,
          onClearStorage: () => _clearStorage(m.name),
          rolesOpen: _rolesOpen,
          connectorToken: ref.watch(
            dockConnectorTokenProvider(widget.moduleId),
          ),
          serverUrl: ref.read(serverUrlProvider),
          onDismissConnectorToken: () => _tokenSlot.state = null,
          onNewConnectorToken: () => _newConnectorToken(m.name),
          onDiscardAccess: () => setState(() {
            _hostApproved = null;
            _localNetwork = null;
          }),
          onExport: installed == null ? null : () => _export(m),
          onToggleHostCapability: _toggleHostCapability,
          busy: _busy,
          error: actionError,
          onErrorDismiss: clearActionError,
          onInstall: () => _install(m, wasInstalled: installed != null),
          onSetEnabled: (v) => _setEnabled(m.name, v),
          onUninstall: () => _uninstall(m.name),
        ),
      ),
    );
  }
}

/// Leaves a module's screen for the list it was opened from, falling back to
/// the Dock's own route when there is nothing to pop (a cold deep link).
void closeToDock(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.pop();
  } else {
    GoRouter.of(context).go(Routes.adminDock);
  }
}
