// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which of the two compact profile cards is drawn.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

enum ProfileCardLayout {
  /// The name under the picture, and every action as a labelled tile.
  tiles(bannerAspect: 3),

  /// The name beside the picture, and the actions behind one More button.
  menu(bannerAspect: 4.5);

  const ProfileCardLayout({required this.bannerAspect});

  /// Width over height of the banner.
  final double bannerAspect;
}

final profileCardLayoutProvider = Provider<ProfileCardLayout>(
  (ref) => ProfileCardLayout.tiles,
);
