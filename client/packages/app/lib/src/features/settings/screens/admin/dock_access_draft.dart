// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The access switches an admin has flipped on a module's page and not yet sent.
library;

import 'package:slimm_api/api.dart' as api;

import 'dock_host_access_card.dart' show grantableHostCapabilities;
import 'dock_install_consent.dart';

class DockAccessDraft {
  /// The switches the admin has flipped, or null to show what is installed.
  Set<String>? _approved;

  /// The second yes for the local network, null until the admin flips it.
  bool? localNetwork;

  /// What the switches show: the admin's edits, else what this space approved,
  /// limited to what [manifest] declares and the host can grant.
  Set<String> approvedFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
  ) {
    final grantable = grantableHostCapabilities(manifest.capabilities);
    final carried = installed?.approvedHostCapabilities ?? const <String>[];
    final chosen = _approved ?? carried;
    return {
      for (final capability in grantable)
        if (chosen.contains(capability) &&
            (_approved != null ||
                !dockNeedsReapproval(capability, manifest, installed)))
          capability,
    };
  }

  /// Whether the local network switch is on: only under an approved
  /// `net.fetch` on a manifest that asks, and never inherited by new hosts.
  bool localFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
    Set<String> approved,
  ) {
    if (!(manifest.network?.local ?? false) ||
        !approved.contains(api.kNetFetchCapability)) {
      return false;
    }
    return localNetwork ??
        dockLocalNetworkCarries(manifest, installed, approved);
  }

  List<String> reapprovalsFor(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
  ) => [
    if (_approved == null && installed != null)
      for (final c in installed.approvedHostCapabilities)
        if (dockNeedsReapproval(c, manifest, installed)) c,
  ];

  void approveAgain(
    api.DockManifest manifest,
    api.InstalledDockModule installed,
  ) => _approved = {
    ...approvedFor(manifest, installed),
    ...reapprovalsFor(manifest, installed),
  };

  void toggle(
    api.DockManifest manifest,
    api.InstalledDockModule? installed,
    String capability,
    bool on,
  ) {
    final next = {...approvedFor(manifest, installed)};
    on ? next.add(capability) : next.remove(capability);
    if (capability == api.kNetFetchCapability) localNetwork = false;
    _approved = next;
  }

  void choose(Set<String> approved, bool local) {
    _approved = approved;
    localNetwork = local;
  }

  void discard() {
    _approved = null;
    localNetwork = null;
  }
}
