// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../discord_link_callback.dart' show LinkService;
import 'settings_detail_row.dart';

/// The mark a service goes by, on its row and on its dialog.
class LinkServiceMark extends StatelessWidget {
  const LinkServiceMark(this.service, {super.key});

  final LinkService service;

  @override
  Widget build(BuildContext context) => switch (service) {
    LinkService.discord => const SettingsBrandTile(BrandService.discord),
    LinkService.slack => const SettingsBrandTile(BrandService.slack),
    LinkService.steam => const SettingsIconTile(AppIcons.playing),
  };
}
