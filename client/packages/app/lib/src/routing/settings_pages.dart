// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two routes that show a nav beside a pane, with the open pane and any
/// page inside it carried in the location so a reload or a pasted link lands
/// on it.
library;

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../features/settings/screens/personal_settings_screen.dart';
import '../features/settings/screens/space_settings_screen.dart';
import '../link_query.dart';
import 'modal_page.dart';
import 'routes.dart';
import 'space_panes.dart';

/// `replace` rather than `go`: it keeps the page, so picking a pane neither
/// replays the transition nor drops the shell the modal sits over.
Page<void> personalSettingsPage(
  BuildContext context,
  GoRouterState state,
) => modalPage(
  context,
  PersonalSettingsScreen(
    initialPaneId: queryParam(state.uri, settingsPaneQuery),
    initialPageId: queryParam(state.uri, settingsPageQuery),
    focusAbout: queryParam(state.uri, settingsFocusQuery) == settingsFocusAbout,
    onPaneChanged: (id) => context.replace(
      id == null ? Routes.personalSettings : Routes.personalSettingsPane(id),
    ),
    onPageChanged: (pane, page) => context.replace(
      page == null
          ? Routes.personalSettingsPane(pane)
          : Routes.personalSettingsPage(pane, page),
    ),
  ),
);

Page<void> spaceSettingsPage(BuildContext context, GoRouterState state) {
  final (pane, page) = resolveSpacePane(
    queryParam(state.uri, settingsPaneQuery),
    queryParam(state.uri, settingsPageQuery),
  );
  return modalPage(
    context,
    SpaceSettingsScreen(
      initialPaneId: pane,
      initialPageId: page,
      onPaneChanged: (id) => context.replace(
        id == null ? Routes.spaceSettings : Routes.spaceSettingsPane(id),
      ),
      onPageChanged: (pane, page) =>
          context.replace(Routes.spaceSettingsPane(pane, page: page)),
    ),
    maxWidth: kSpaceSettingsModalMaxWidth,
    maxHeight: kSpaceSettingsModalMaxHeight,
  );
}
