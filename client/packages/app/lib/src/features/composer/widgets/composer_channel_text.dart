// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the composer's `#name` links need from providers.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../channels/providers/linkable_channels.dart';
import 'channel_links.dart';
import 'composer_autocomplete_items.dart';
import 'composer_text_controller.dart';

/// [controller]'s text as it would be sent, or [line] instead of it when a
/// send has its own text. The channel list is read only for a text with a `#`.
String composerWireText(
  WidgetRef ref,
  TextEditingController controller, {
  String? line,
}) {
  final text = line ?? controller.text;
  if (!text.contains('#')) return text;
  return channelWireText(
    text,
    ref.read(linkableChannelsProvider),
    links: line == null && controller is ComposerTextController
        ? controller.channelLinks
        : const [],
    picked: ref.read(channelPickMemoryProvider),
  );
}

void rememberChannelPick(WidgetRef ref, AutocompleteSuggestion suggestion) {
  final channel = suggestion.channel;
  if (channel == null) return;
  ref.read(channelPickMemoryProvider)[channel.name.toLowerCase()] = channel.id;
}
