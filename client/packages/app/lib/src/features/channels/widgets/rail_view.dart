// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What one build of the rail's category sections resolved once, shared by
/// its row and header builders: the tree, what is folded, and what lights.
library;

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';

import '../../messages/providers/unread_indicator_rules.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/unread_threads.dart';
import 'category_tree.dart';
import 'channel_grouping.dart' show RowHosts;
import 'channel_rail_reorder.dart' show ChannelSection;
import 'rail_thread_rows.dart' show RailThread;

class RailView {
  RailView({
    required this.sections,
    required this.byCategory,
    required this.tree,
    required this.collapsed,
    required this.overrides,
    required this.selectedId,
    this.threads = const {},
    this.openThreadId,
    this.openThread,
  });

  final List<ChannelSection> sections;
  final Map<String?, List<Channel>> byCategory;
  final CategoryTree tree;
  final Set<String> collapsed;
  final ChannelNotificationOverridesState overrides;
  final String? selectedId;

  /// The unread threads of each channel, newest first.
  final Map<String, List<api.UnreadThread>> threads;

  /// The thread open beside the selected channel, and its row once known.
  final String? openThreadId;
  final api.UnreadThread? openThread;

  /// The threads listed under [channel]: the ones that light, and the open one.
  List<RailThread> threadsOf(Channel channel) {
    final open = openThread?.parentChannelId == channel.id ? openThread : null;
    final listed = [...threads[channel.id] ?? const <api.UnreadThread>[]];
    if (open != null && !listed.any((t) => t.id == open.id)) listed.add(open);
    if (listed.isEmpty) return const [];
    final channelOverride = overrides.effectiveFor(channel);
    return [
      for (final thread in listed)
        (
          thread: thread,
          indicator: threadIndicator(
            thread,
            threadOverride: overrides.overrideFor(thread.id),
            channelOverride: channelOverride,
          ),
        ),
    ].where((t) => t.indicator.lit || t.thread.id == openThreadId).toList();
  }

  late final Map<String?, RowHosts> _hosts = {
    for (final MapEntry(:key, :value) in byCategory.entries)
      key: RowHosts(value),
  };

  UnreadIndicator indicatorOf(Channel channel) => unreadIndicatorForChannel(
    channel,
    channelOverride: overrides.effectiveFor(channel),
    isDm: false,
  );

  /// A row a fold still shows: the selected one, or one that lights.
  bool surfaced(Channel channel) =>
      channel.id == selectedId ||
      indicatorOf(channel).lit ||
      threadsOf(channel).isNotEmpty;

  /// Folded by its own header, or by its parent's.
  bool folded(ChannelCategoryRow? category) =>
      category != null &&
      (collapsed.contains(category.id) ||
          collapsed.contains(tree.parentOf(category)?.id));

  /// A folded category's row or a private thread, unless it is one a notification points at.
  bool rowHidden(Channel channel) =>
      (folded(tree.byId[channel.categoryId]) || _isThread(channel)) &&
      !surfaced(channel);

  bool _isThread(Channel channel) =>
      _hosts[channel.categoryId]?.isThread(channel) ?? false;

  /// A sub-category under a folded parent keeps its heading only above a surfaced row.
  bool headerHidden(ChannelCategoryRow category) {
    final parent = tree.parentOf(category);
    if (parent == null || !collapsed.contains(parent.id)) return false;
    return !channelsOf(category).any(surfaced);
  }

  List<Channel> channelsOf(ChannelCategoryRow? category) =>
      byCategory[category?.id] ?? const [];

  /// A temporary room or private thread listed under its own row, one step further in.
  bool nested(Channel channel) =>
      _hosts[channel.categoryId]?.of(channel) != null;

  /// A category's own channels and every one of its sub-categories'.
  List<Channel> channelsBeneath(ChannelCategoryRow category) => [
    ...channelsOf(category),
    for (final sub in tree.childrenOf(category.id)) ...channelsOf(sub),
  ];

  /// What a folded header shows for the rows it hides, sub-categories
  /// included; a mention outranks plain unread. Null while it is open.
  UnreadIndicator? rollupOf(ChannelCategoryRow category) {
    if (!collapsed.contains(category.id)) return null;
    final all = [
      for (final channel in channelsBeneath(category)) ...[
        indicatorOf(channel),
        for (final t in threadsOf(channel)) t.indicator,
      ],
    ];
    return (
      unread: all.any((i) => i.unread),
      mentioned: all.any((i) => i.mentioned),
    );
  }
}

extension RailIndicatorLit on UnreadIndicator {
  bool get lit => unread || mentioned;
}
