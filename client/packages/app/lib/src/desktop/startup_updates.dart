// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the splash does about updates, per decision 0025: unless the person
/// turned it off in Settings, fetch and install a newer version during the
/// mini splash before the app starts. Nothing is asked here; on is the default.
///
/// Nothing here may fail startup. Every step is timeout-bounded or
/// best-effort, and any error falls through to launching the client that is
/// already installed.
library;

import '../diagnostics/last_run.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:slimm_platform/platform.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import '../providers/auto_update_preference.dart';
import '../providers/providers.dart';
import 'relaunch.dart';
import 'rpm_updater.dart';
import 'self_update/self_update_controller.dart';
import 'self_update/self_update_failure.dart';
import 'self_update/windows_adopt.dart'
    show canAdoptWindowsInstall, installedLauncherFor;
import 'startup_screen.dart';
import 'startup_state.dart';
import 'update_check.dart';
import 'update_package_view.dart';

/// Replaces the running process with a fresh one, so an installed update is
/// the build actually in memory. Injectable; the real one is `relaunch.dart`,
/// whose child waits for this process to be gone before starting.
typedef Relaunch = Future<void> Function();

Future<void> _realRelaunch() async {
  await LastRun.closed();
  await spawnRelaunch();
  exit(0);
}

/// How long the splash may spend checking and installing before it gives up
/// and starts the version already installed.
const startupUpdateDeadline = Duration(minutes: 5);

const startupSkipDelay = Duration(seconds: 3);

/// The seams of [runStartupUpdates], each defaulting to the real thing.
class StartupUpdateDeps {
  const StartupUpdateDeps({
    this.check = checkForClientUpdate,
    this.rpm = const RpmUpdater(),
    this.relaunch = _realRelaunch,
    this.format,
    this.currentVersion,
    this.selfApplies,
    this.adoptable,
    this.deadline = startupUpdateDeadline,
    this.skipAfter = startupSkipDelay,
    this.installedLauncher = _installedLauncher,
  });

  final CheckForClientUpdate check;
  final RpmUpdater rpm;
  final Relaunch relaunch;
  final InstallFormat? format;
  final String? currentVersion;
  final bool? selfApplies;

  /// Whether this is a bare Windows copy that can move into the per-user
  /// layout; defaults to asking the running executable.
  final bool? adoptable;
  final Duration deadline;

  /// How long a privileged install runs before the splash offers to skip it.
  final Duration skipAfter;

  /// The per-user launcher this bare copy should hand over to, if one holds this version or newer.
  final File? Function(String version) installedLauncher;
}

File? _installedLauncher(String version) => Platform.isWindows
    ? installedLauncherFor(
        executable: Platform.resolvedExecutable,
        version: version,
      )
    : null;

/// The splash's whole update pass. [container] carries the providers the
/// splash renders from; [deps] holds the seams for tests.
Future<void> runStartupUpdates(
  ProviderContainer container, [
  StartupUpdateDeps deps = const StartupUpdateDeps(),
]) async {
  final StartupUpdateDeps(
    :check,
    :rpm,
    :relaunch,
    :format,
    :currentVersion,
    :selfApplies,
    :adoptable,
    :deadline,
    :skipAfter,
    :installedLauncher,
  ) = deps;
  if (!isDesktopHost || updateChecksDisabled()) return;
  try {
    final version =
        currentVersion ?? (await PackageInfo.fromPlatform()).version;
    // Switching to the copy an earlier "Move and update" installed is not an update, so it ignores the setting.
    if (installedLauncher(version) case final launcher?) {
      container.read(startupStatusProvider.notifier).state =
          'Opening the installed slim-m';
      relaunchLauncherOverride = launcher.path;
      await relaunch();
      return;
    }
    final prefs = await container.read(preferencesProvider.future);
    if (!loadAutoUpdatePreference(prefs)) return;

    container.read(startupStatusProvider.notifier).state =
        'Checking for updates';
    final update = await check(
      currentVersion: version,
      format: format,
    ).timeout(deadline);
    if (update == null) return;

    if (update.format == InstallFormat.rpm) {
      await _installWithDnf(
        container,
        version,
        update,
        rpm,
        relaunch,
        deadline,
        skipAfter,
      );
      return;
    }
    if (update.format == InstallFormat.tarball &&
        (selfApplies ?? selfApplyTarget() != null)) {
      await _installInPlace(container, version, update, relaunch, deadline);
      return;
    }
    if (update.format == InstallFormat.tarball &&
        (adoptable ?? _runsAsBareWindowsCopy())) {
      await _adoptAndInstall(container, version, update, relaunch, deadline);
      return;
    }
    await _offerManually(container, update);
  } catch (error) {
    AppLog.warning(
      LogTag.platform,
      'Could not check for an update at startup',
      error: error,
    );
  } finally {
    container.read(startupPromptProvider.notifier).state = null;
  }
}

/// The rpm path: dnf does the install behind the system's own polkit prompt,
/// and the new files only become the running build after a relaunch, so this
/// relaunches straight into them.
///
/// It does not ask. This runs on the mini splash, before the client is up, so
/// there is no conversation to interrupt and nothing in flight to lose - the
/// old "Restart now / Later" prompt only ever stood between someone and the
/// app they had just opened, and "Later" left them on a build they had already
/// replaced on disk.
Future<void> _installWithDnf(
  ProviderContainer container,
  String currentVersion,
  ClientUpdate update,
  RpmUpdater rpm,
  Relaunch relaunch,
  Duration deadline,
  Duration skipAfter,
) async {
  container.read(startupStatusProvider.notifier).state =
      'Installing ${update.version}';
  final RpmUpdateResult? result;
  try {
    result = await _applyWithSkip(
      container,
      update,
      rpm,
      currentVersion,
      skipAfter,
    ).timeout(deadline);
  } on TimeoutException {
    container.read(startupPromptProvider.notifier).state = null;
    _startWithoutUpdate(container);
    return;
  }
  container.read(startupPromptProvider.notifier).state = null;
  if (result == null) return;
  if (!result.ok) {
    AppLog.warning(
      LogTag.platform,
      'dnf could not install the update; offering a manual install',
      error: result.detail,
    );
    await _offerManually(container, update);
    return;
  }

  container.read(startupStatusProvider.notifier).state =
      'Restarting into ${update.version}';
  await relaunch();
}

/// Runs dnf, offering Skip once it has taken [skipAfter]; null when skipped.
Future<RpmUpdateResult?> _applyWithSkip(
  ProviderContainer container,
  ClientUpdate update,
  RpmUpdater rpm,
  String currentVersion,
  Duration skipAfter,
) async {
  final skipped = Completer<RpmUpdateResult?>();
  final timer = Timer(skipAfter, () {
    container.read(startupPromptProvider.notifier).state = StartupPrompt(
      title: 'Installing ${update.version}',
      detail: 'Waiting on your package manager.',
      secondaryLabel: 'Skip',
      onSecondary: () => skipped.complete(null),
    );
  });
  try {
    return await Future.any([
      rpm.apply(currentVersion: currentVersion),
      skipped.future,
    ]);
  } finally {
    timer.cancel();
  }
}

void _startWithoutUpdate(ProviderContainer container) {
  AppLog.warning(
    LogTag.platform,
    'The package manager did not finish in time; starting the installed build',
  );
  container
      .read(selfUpdateFailureProvider.notifier)
      .state = const SelfUpdateFailure(
    SelfUpdateFailureKind.downloadFailed,
    'The update was taking too long, so slim-m started without it.',
  );
}

/// The per-user tarball path: install into a new version directory, then
/// relaunch into it. A failure lands in the persistent banner and the client
/// that is already installed starts as usual.
Future<void> _installInPlace(
  ProviderContainer container,
  String currentVersion,
  ClientUpdate update,
  Relaunch relaunch,
  Duration deadline,
) async {
  container.read(startupStatusProvider.notifier).state =
      'Installing ${update.version}';
  final String? installed;
  try {
    installed = await container
        .read(selfUpdateProvider)
        .install(currentVersion: currentVersion)
        .timeout(deadline);
  } on TimeoutException {
    container
        .read(selfUpdateFailureProvider.notifier)
        .state = const SelfUpdateFailure(
      SelfUpdateFailureKind.downloadFailed,
      'The update was taking too long, so slim-m started without it. '
      'It will pick up where it left off next time.',
    );
    return;
  }
  if (installed == null) return;
  container.read(startupStatusProvider.notifier).state =
      'Restarting into $installed';
  await relaunch();
}

bool _runsAsBareWindowsCopy() =>
    Platform.isWindows && canAdoptWindowsInstall(Platform.resolvedExecutable);

/// A bare Windows copy: ask once, since adopting moves the app, then move it
/// into the per-user layout, install from there and relaunch through the
/// launcher. Declining is remembered like any other turned-down version.
Future<void> _adoptAndInstall(
  ProviderContainer container,
  String currentVersion,
  ClientUpdate update,
  Relaunch relaunch,
  Duration deadline,
) async {
  final prefs = await container.read(preferencesProvider.future);
  if (updateWasDismissed(
    dismissed: prefs.getString(dismissedUpdateVersionKey),
    candidate: update.version,
  )) {
    return;
  }
  final answer = Completer<bool>();
  container.read(startupPromptProvider.notifier).state = StartupPrompt(
    title: 'Version ${update.version} is available',
    detail:
        'This copy moves into your account\'s app folder so it can update itself.',
    primaryLabel: 'Move and update',
    onPrimary: () => answer.complete(true),
    secondaryLabel: 'Not now',
    onSecondary: () => answer.complete(false),
  );
  final accepted = await answer.future;
  container.read(startupPromptProvider.notifier).state = null;
  if (!accepted) {
    await prefs.setString(dismissedUpdateVersionKey, update.version);
    return;
  }
  container.read(startupStatusProvider.notifier).state =
      'Installing ${update.version}';
  final String? installed;
  try {
    installed = await container
        .read(selfUpdateProvider)
        .adoptAndInstall(
          currentVersion: currentVersion,
          releaseUrl: update.releaseUrl,
        )
        .timeout(deadline);
  } on TimeoutException {
    container
        .read(selfUpdateFailureProvider.notifier)
        .state = SelfUpdateFailure(
      SelfUpdateFailureKind.downloadFailed,
      'The update was taking too long, so slim-m started without it.',
      releaseUrl: update.releaseUrl,
    );
    return;
  }
  if (installed == null) return;
  container.read(startupStatusProvider.notifier).state =
      'Restarting into $installed';
  await relaunch();
}

/// Every format dnf does not cover, and every dnf run that failed: say the
/// version is there and open the release, which is what decision 0020's
/// notifier already did. A package-managed install is told its package
/// manager is the way and only offered "Check GitHub", since the repo may lag. A version turned down here is not offered again
/// until something newer exists.
Future<void> _offerManually(
  ProviderContainer container,
  ClientUpdate update,
) async {
  final prefs = await container.read(preferencesProvider.future);
  if (updateWasDismissed(
    dismissed: prefs.getString(dismissedUpdateVersionKey),
    candidate: update.version,
  )) {
    return;
  }

  final answer = Completer<bool>();
  container.read(startupPromptProvider.notifier).state = StartupPrompt(
    title: 'Version ${update.version} is available',
    detail: updateActionHint(update.format),
    primaryLabel: isPackageManaged(update.format)
        ? 'Check GitHub'
        : 'Get update',
    onPrimary: () => answer.complete(true),
    secondaryLabel: 'Not now',
    onSecondary: () => answer.complete(false),
  );
  final accepted = await answer.future;
  container.read(startupPromptProvider.notifier).state = null;
  if (!accepted) {
    await prefs.setString(dismissedUpdateVersionKey, update.version);
    return;
  }
  final uri = Uri.tryParse(update.releaseUrl);
  if (uri != null) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
