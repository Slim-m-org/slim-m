// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart' show OpaquePanes;

import '../../../widgets/covers_page.dart';
import 'member_pane.dart';

/// The member pane as an end drawer, painted to the edges of the screen: its
/// surface runs behind the clock and the home indicator, only its content
/// stays clear of them.
class MemberPaneDrawer extends StatelessWidget {
  const MemberPaneDrawer({super.key, required this.channelId});

  final String? channelId;

  @override
  Widget build(BuildContext context) => OpaquePanes(
    child: CoversPage(
      child: Drawer(
        // The cutout of a turned phone is added, or it would eat into the names.
        width: AppMemberPane.width + MediaQuery.paddingOf(context).right,
        child: AppMemberPane(channelId: channelId, edgeToEdge: true),
      ),
    ),
  );
}
