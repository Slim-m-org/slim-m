// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The line above a DM's composer when the other people have left the Space.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart' show paneGutterOf;
import '../providers/dm_departure.dart';

class DmDepartureNotice extends StatelessWidget {
  const DmDepartureNotice({super.key, required this.departure});

  final DmDeparture departure;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    bottom: false,
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: paneGutterOf(context),
        vertical: AppSpacing.s8,
      ),
      child: AppCallout(
        tone: AppCalloutTone.info,
        child: Text(departure.notice),
      ),
    ),
  );
}
