// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pages and tabs of Space settings as a link names them, and where the
/// ones that moved went.
///
/// A link names a tab and never its page as well, so the two cannot disagree.
/// Ids outlive names: a page that is renamed keeps its id.
library;

import 'package:go_router/go_router.dart';

import 'routes.dart';

/// Values of `?pane=` for `Routes.spaceSettingsPane`. A page of several tabs
/// has the id of its first one.
abstract final class SpacePane {
  static const look = 'customize';
  static const emoji = 'emoji';
  static const sounds = 'soundboard';
  static const files = 'retention';
  static const calls = 'space-voice';
  static const modules = 'dock';
  static const bots = 'bots';
  static const webhooks = 'webhooks';

  static const joining = 'joining';
  static const invites = 'invites';
  static const welcome = 'welcome';
  static const members = 'members';
  static const removed = 'removed-members';
  static const signingIn = 'signing-in';
  static const roles = 'roles';
  static const channels = 'channel-permissions';
  static const reports = 'reports';
  static const reportHistory = 'report-history';

  static const storage = 'storage';
  static const health = 'server-health';
  static const importExport = 'import-export';
  static const hosting = 'hosting';
  static const auditLog = 'audit-log';
  static const analytics = 'analytics';
}

/// Values of `?page=` inside a [SpacePane].
abstract final class SpaceSubPage {
  static const defaultTheme = 'default-theme';
  static const logs = 'logs';
  static const technical = 'technical';
  static const import = 'import';
}

/// Where a pane id of an earlier version is now.
const _movedPanes = <String, (String, String?)>{
  'performance': (SpacePane.files, null),
  'last-online': (SpacePane.members, null),
  'account-recovery': (SpacePane.signingIn, null),
  'server-metrics': (SpacePane.health, null),
  'debug-logs': (SpacePane.health, SpaceSubPage.logs),
  'move-server': (SpacePane.importExport, SpaceSubPage.import),
  'export': (SpacePane.importExport, null),
};

/// The pane and page a `?pane=` and `?page=` name today.
(String?, String?) resolveSpacePane(String? pane, String? page) {
  final moved = _movedPanes[pane];
  return moved == null ? (pane, page) : (moved.$1, page ?? moved.$2);
}

/// `/settings/...` paths that were a screen each, and the pane id each had.
const _oldPaths = <String, String>{
  'reports': SpacePane.reports,
  'joining': SpacePane.joining,
  'removed-members': SpacePane.removed,
  'last-online': 'last-online',
  'account-recovery': 'account-recovery',
  'customize': SpacePane.look,
  'move-server': 'move-server',
  'roles': SpacePane.roles,
  'permissions': SpacePane.channels,
  'emoji': SpacePane.emoji,
  'soundboard': SpacePane.sounds,
  'space-voice': SpacePane.calls,
  'performance': 'performance',
  'storage': SpacePane.storage,
  'export': 'export',
  'analytics': SpacePane.analytics,
  'server-metrics': 'server-metrics',
  'debug-logs': 'debug-logs',
  'dock': SpacePane.modules,
  'bots': SpacePane.bots,
  'webhooks': SpacePane.webhooks,
};

/// Keeps saved links and older servers' links to those screens working.
List<GoRoute> oldSpaceRoutes() => [
  for (final MapEntry(key: path, value: old) in _oldPaths.entries)
    GoRoute(
      path: '/settings/$path',
      redirect: (_, _) {
        final (pane, page) = resolveSpacePane(old, null);
        return Routes.spaceSettingsPane(pane!, page: page);
      },
    ),
];
