// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a notification names the channel a message arrived in.
library;

import 'package:slimm_data/data.dart';

/// `chat · Gaming` for a channel in a category, `chat` for a top-level one, so two channels
/// that share a name stay distinguishable in a notification.
String channelNameWithCategory(String name, String? categoryName) =>
    categoryName == null || categoryName.isEmpty
    ? name
    : '$name · $categoryName';

/// `general · thread` for a reply in a thread off `general`, the same label a phone push carries.
String threadNotificationName(String parentName) => '$parentName · thread';

/// [row]'s name for a notification, with its category when it has one.
Future<String> notificationChannelName(MessageStore store, Channel row) async {
  final categoryId = row.categoryId;
  if (categoryId == null) return row.name;
  final categories = await store.allCategories();
  final match = categories.where((c) => c.id == categoryId);
  return channelNameWithCategory(
    row.name,
    match.isEmpty ? null : match.first.name,
  );
}
