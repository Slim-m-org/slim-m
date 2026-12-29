// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one connector install, used by a module's page and by Update all
/// (decisions 0067, 0090 and 0134). Both send what the admin was shown: every
/// permission the manifest asks for and, for a host-run one, its whole sandbox.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart' as api;

import '../../widgets/admin_token_password.dart';
import 'dock_host_run_ask.dart' show dockApproveAll;

/// One typed password, kept for every connector of an Update all run.
class DockAdminPassword {
  String? value;

  /// Set once the prompt is closed, so the same run does not ask again.
  bool dismissed = false;

  /// What the last connector's install failed with behind the prompt, when the
  /// password was not the reason.
  (Object, StackTrace)? failure;
}

/// Installs [manifest]'s connector, asking for the admin's password when its
/// token holds Administrator. A new token the server answers with lands in
/// [tokenSlot]. Null when the password prompt was dismissed.
Future<api.InstalledDockModule?> installDockConnector(
  BuildContext context, {
  required api.SlimmApi client,
  required api.DockManifest manifest,
  required String? source,
  required bool isUpdate,
  required DockAdminPassword password,
  required void Function(String token) onToken,
}) async {
  final needed = holdsAdministrator(manifest.connectorPermissions);
  password.failure = null;
  api.InstalledDockModule? installed;
  Future<void> send(String? typed) async {
    installed = await client.installDockModule(
      moduleId: manifest.id,
      version: manifest.version,
      reviewedDigest: manifest.reviewDigest,
      source: source,
      connector: api.ConnectorApproval(
        permissions: manifest.connectorPermissions,
        hostRun: dockApproveAll(manifest.hostRun),
        password: typed,
      ),
    );
    if (installed?.connectorToken case final token?) onToken(token);
    password.value = typed ?? password.value;
  }

  if (needed && password.value != null) {
    await send(password.value);
    return installed;
  }
  if (needed && password.dismissed) return null;
  final done = await runWithAdminPassword(
    context,
    needed: needed,
    title: 'Confirm with your password',
    description:
        'A connector with Administrator keeps its power past any password change.',
    submitLabel: isUpdate ? 'Update' : 'Install',
    whatFailed: isUpdate
        ? 'update ${api.notForLog(manifest.name)}'
        : 'install ${api.notForLog(manifest.name)}',
    run: (typed) async {
      try {
        await send(typed);
        password.failure = null;
      } on api.ForbiddenException {
        password.failure = null;
        rethrow;
      } on api.ApiException catch (error, stack) {
        password.failure = (error, stack);
        // The server checks the password before it looks for its connector runner.
        if (error is api.UnavailableException) password.value = typed;
        rethrow;
      }
    },
  );
  if (!done && password.failure == null) password.dismissed = true;
  return installed;
}

/// Whether [manifest] asks for anything [held] was not approved for: a new
/// permission, or a host-run sandbox that reaches or uses more than before.
Future<bool> dockConnectorAsksForMore(
  api.SlimmApi client,
  api.DockManifest manifest,
  api.InstalledDockModule held,
) async {
  final approved = held.connectorPermissions ?? 0;
  if ((manifest.connectorPermissions ?? 0) & ~approved != 0) return true;
  final offered = manifest.hostRun;
  if (offered == null) return false;
  try {
    final running = await client.getConnectorHostRun(held.id);
    return _sandboxGrew(running.ask, offered);
  } on api.NotFoundException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'The host does not run this connector yet, so the update asks first',
      error,
      stack,
    );
    return true;
  }
}

/// Unset limits are compared at the supervisor's defaults (decision 0134).
bool _sandboxGrew(api.HostRunAsk held, api.HostRunAsk offered) =>
    offered.egress.any((host) => !held.egress.contains(host)) ||
    (offered.egressPrivate && !held.egressPrivate) ||
    (offered.volume && !held.volume) ||
    (offered.memoryMib ?? 128) > (held.memoryMib ?? 128) ||
    (offered.cpus ?? 0.5) > (held.cpus ?? 0.5) ||
    (offered.pids ?? 64) > (held.pids ?? 64) ||
    (offered.volume && (offered.volumeMib ?? 256) > (held.volumeMib ?? 256));
