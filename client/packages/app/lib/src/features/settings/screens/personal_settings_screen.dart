// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Personal settings: what the account holder controls about themselves, open
/// to every signed-in caller. The nav groups panes by what each follows (You,
/// App, Safety, Help), per the addendum in
/// docs/decisions/0013-settings-container-system.md.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show isDesktopHost;

import '../../../routing/routes.dart';
import '../providers/connections_offered.dart';
import '../providers/settings_index.dart' show aboutPane;
import '../providers/totp_status.dart';
import '../widgets/settings_section_header.dart';
import '../../members/widgets/activity_sharing_section.dart';
import '../widgets/app_info_section.dart';
import '../widgets/app_lock_section.dart';
import '../widgets/appearance_settings_section.dart';
import '../widgets/connections_section.dart';
import '../widgets/data_export_card.dart';
import '../widgets/data_export_copy.dart';
import '../widgets/desktop_settings_section.dart';
import '../widgets/display_settings_page.dart';
import '../widgets/performance_settings_section.dart';
import '../../members/widgets/avatar_settings_section.dart';
import '../../members/widgets/copy_profile_section.dart';
import '../widgets/personal_account_sections.dart';
import '../widgets/personal_status_sections.dart';
import '../../members/widgets/profile_fields_section.dart';
import '../../members/widgets/report_status_section.dart';
import '../widgets/picture_credits_page.dart';
import '../widgets/settings_panes.dart';
import '../widgets/settings_profile_preview.dart';
import '../widgets/theme_editor_page.dart';
import '../widgets/themes_page.dart';
import '../widgets/totp_section.dart';
import '../widgets/troubleshooting_pane.dart';
import '../../auth/widgets/change_password_section.dart';
import '../../space_list/widgets/space_list_section.dart';
import '../../voice/providers/call_stats.dart';
import '../../voice/screens/call_stats_pane.dart';
import '../../voice/screens/voice_settings_screen.dart';
import '../providers/settings_index_call_stats.dart' show callStatsPane;
import '../../../action_labels.dart';
import '../providers/settings_index_gates.dart';

class PersonalSettingsScreen extends ConsumerWidget {
  const PersonalSettingsScreen({
    super.key,
    this.initialPaneId,
    this.initialPageId,
    this.onPaneChanged,
    this.onPageChanged,
    this.hasDesktopPane,
    this.focusAbout = false,
  });

  /// Focuses the About field once the profile pane is up.
  final bool focusAbout;

  /// The pane to open on, when something deep-links to one.
  final String? initialPaneId;

  /// See [SettingsPanesScaffold.initialPageId].
  final String? initialPageId;

  /// See [SettingsPanesScaffold.onPaneChanged].
  final ValueChanged<String?>? onPaneChanged;

  /// See [SettingsPanesScaffold.onPageChanged].
  final void Function(String paneId, String? pageId)? onPageChanged;

  /// Null asks the host: the Desktop pane exists where the app runs as a desktop app.
  final bool? hasDesktopPane;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SettingsPanesScaffold(
      searchEntries: ref.watch(personalSearchEntriesProvider),
      initialPaneId: initialPaneId,
      initialPageId: initialPageId,
      onPaneChanged: onPaneChanged,
      onPageChanged: onPageChanged,
      title: 'Settings',
      // Reached with go(), which replaces, so there is no stack to pop.
      backTooltip: 'Back to channels',
      backFallback: Routes.channels,
      footer: const SignOutRow(),
      groups: [
        SettingsPaneGroup(
          label: 'You',
          panes: [
            SettingsPane(
              id: 'profile',
              perSpace: true,
              label: 'Profile',
              icon: AppIcons.account,
              // No presence rows: the rail footer's own status menu already sets both the state and the status text.
              builder: (context) => Column(
                children: [
                  const SettingsProfilePreview(),
                  const AvatarSettingsSection(),
                  ProfileFieldsSection(focusAbout: focusAbout),
                  const CopyProfileSection(),
                  const ActivitySharingSection(),
                ],
              ),
            ),
            if (ref.watch(connectionsOfferedProvider.select((o) => o.any)))
              SettingsPane(
                id: connectionsPane,
                label: 'Connections',
                icon: AppIcons.link,
                builder: (context) => const ConnectionsSection(),
              ),
            SettingsPane(
              id: accountDevicesPane,
              perSpace: true,
              label: 'Account and security',
              icon: AppIcons.shield,
              builder: (context) => const Column(
                children: [
                  _SignInSection(),
                  AppLockSection(),
                  DevicesSection(),
                  SpaceListSection(),
                  AccountSection(),
                ],
              ),
            ),
            if (ref.watch(callStatsAvailableProvider))
              SettingsPane(
                id: callStatsPane,
                perSpace: true,
                label: 'Call stats',
                icon: AppIcons.analytics,
                builder: (context) => const CallStatsPane(),
              ),
          ],
        ),
        SettingsPaneGroup(
          label: 'App',
          panes: [
            SettingsPane(
              id: 'appearance',
              label: 'Appearance',
              icon: AppIcons.appearance,
              builder: (context) => const AppearanceSettingsSection(),
              subPages: {
                'themes': () => [themesSubPage()],
                'display': () => [displaySubPage()],
                'new-theme': () => [themesSubPage(), themeEditorSubPage(null)],
              },
            ),
            if (hasDesktopPane ?? isDesktopHost)
              SettingsPane(
                id: desktopPane,
                label: 'Desktop',
                icon: AppIcons.deviceDesktop,
                builder: (context) => const DesktopSettingsSection(),
              ),
            SettingsPane(
              id: 'notifications',
              perSpace: true,
              label: 'Notifications',
              icon: AppIcons.notificationsOn,
              builder: (context) => const NotificationsSection(),
            ),
            SettingsPane(
              id: 'voice',
              label: 'Voice and screen share',
              icon: AppIcons.voice,
              builder: (context) => const VoiceSettingsBody(),
            ),
            SettingsPane(
              id: 'performance',
              label: ActionLabels.mediaAndCache,
              icon: AppIcons.performance,
              builder: (context) => const PerformanceSettingsSection(),
            ),
          ],
        ),
        SettingsPaneGroup(
          label: 'Safety',
          panes: [
            SettingsPane(
              id: 'blocked',
              perSpace: true,
              label: 'Blocked',
              icon: AppIcons.revoke,
              builder: (context) => const BlockedSection(),
            ),
            SettingsPane(
              id: 'report-status',
              perSpace: true,
              label: 'Report status',
              icon: AppIcons.report,
              builder: (context) => const ReportStatusSection(),
            ),
          ],
        ),
        SettingsPaneGroup(
          label: 'Help',
          panes: [
            SettingsPane(
              id: 'troubleshooting',
              label: 'Troubleshooting',
              icon: AppIcons.troubleshooting,
              builder: (context) => const TroubleshootingPane(),
              headingBuilder: (context, onClose) =>
                  TroubleshootingHeading(onClose: onClose),
            ),
            SettingsPane(
              id: aboutPane,
              label: 'About slim-m',
              icon: AppIcons.info,
              builder: (context) => const Column(
                children: [
                  AppInfoSection(),
                  DataExportCard(copy: DataExportCopy.member),
                ],
              ),
              subPages: {
                'picture-credits': () => [pictureCreditsSubPage()],
              },
            ),
          ],
        ),
      ],
    );
  }
}

/// Password and two-factor together: both are how you prove it is you, and
/// one card of rows reads lighter than a card per single button.
class _SignInSection extends ConsumerWidget {
  const _SignInSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(totpStatusProvider).valueOrNull;
    final hideTotp = status != null && totpSectionHidden(status);
    return SettingsSectionCard(
      title: 'Sign-in',
      description: "How you prove it's you on a new device.",
      children: [
        const ChangePasswordSection(embedded: true),
        if (!hideTotp) const TotpSection(),
      ],
    );
  }
}
