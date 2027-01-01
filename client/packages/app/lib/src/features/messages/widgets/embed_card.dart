// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card a webhook's or a bot's embed renders as. See decision 0030.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../settings/providers/display_preferences.dart';
import '../providers/invite_preview.dart' show openWrittenLink;
import 'accent_frame.dart';
import 'message_inline.dart' show rewriteTimes;
import 'message_text.dart';
import 'proxied_image.dart';
import 'thumbnail_frame.dart';
import '../../../widgets/link_destination.dart';
import '../../../widgets/text_link.dart';

/// What the names in an embed's text are resolved against; see [MessageBody].
class EmbedNames {
  const EmbedNames({
    this.usernames = const {},
    this.roleNames = const {},
    this.customEmoji = const {},
  });

  final Set<String> usernames;
  final Set<String> roleNames;
  final Map<String, String> customEmoji;
}

/// One card per embed, below a message's own text.
class EmbedList extends StatelessWidget {
  const EmbedList({
    super.key,
    required this.embeds,
    this.names = const EmbedNames(),
  });

  final List<api.Embed> embeds;
  final EmbedNames names;

  @override
  Widget build(BuildContext context) {
    if (embeds.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final embed in embeds)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.s4),
            child: EmbedCard(embed: embed, names: names),
          ),
      ],
    );
  }
}

class EmbedCard extends StatelessWidget {
  const EmbedCard({
    super.key,
    required this.embed,
    this.names = const EmbedNames(),
  });

  final api.Embed embed;
  final EmbedNames names;

  @override
  Widget build(BuildContext context) {
    return AccentFrame(
      accent: embed.accent,
      child: _EmbedBody(embed: embed, names: names),
    );
  }
}

class _EmbedBody extends StatelessWidget {
  const _EmbedBody({required this.embed, required this.names});

  final api.Embed embed;
  final EmbedNames names;

  Widget _texts() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (embed.authorName case final authorName?)
        _EmbedAuthorRow(name: authorName, url: embed.authorUrl),
      if (embed.title case final title?)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s4),
          child: _EmbedTitle(title: title, url: embed.url, names: names),
        ),
      if (embed.description case final description?)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s4),
          child: _EmbedText(
            description,
            names: names,
            copiedMentions: embed.copiedMentions,
          ),
        ),
      if (embed.fields.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.s8),
          child: _EmbedFields(fields: embed.fields, names: names),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final texts = _texts();
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (embed.thumbnailToken case final token?)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s12,
              children: [
                Expanded(child: texts),
                ThumbnailFrame(
                  child: ProxiedImage(token: token, tileEdge: kThumbnailTile),
                ),
              ],
            )
          else
            texts,
          if (embed.imageToken case final token?)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: ProxiedImage(token: token),
            ),
          if (embed.footerText != null || embed.timestamp != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: _EmbedFooter(
                text: embed.footerText,
                timestamp: embed.timestamp,
              ),
            ),
        ],
      ),
    );
  }
}

/// Text a bot formats the way it does a message of its own.
class _EmbedText extends StatelessWidget {
  const _EmbedText(
    this.text, {
    required this.names,
    this.style = AppText.body,
    this.copiedMentions = const [],
  });

  final String text;
  final EmbedNames names;
  final TextStyle style;
  final List<api.CopiedMention> copiedMentions;

  @override
  Widget build(BuildContext context) => MessageBody(
    content: text,
    copiedMentions: copiedMentions,
    knownUsernames: names.usernames,
    knownRoleNames: names.roleNames,
    customEmoji: names.customEmoji,
    style: style,
    maskedLinks: true,
    runnable: false,
  );
}

class _EmbedAuthorRow extends ConsumerWidget {
  const _EmbedAuthorRow({required this.name, this.url});

  final String name;
  final String? url;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final row = Text(
      rewriteTimes(name),
      style: AppText.caption.copyWith(
        color: tokens.textSecondary,
        fontWeight: AppWeights.semi,
      ),
    );
    final authorUrl = url;
    if (authorUrl == null) return row;
    return TextLink(
      onOpen: () => openWrittenLink(ref, authorUrl),
      child: Wrap(
        spacing: AppSpacing.s8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          row,
          LinkDestination(url: authorUrl),
        ],
      ),
    );
  }
}

class _EmbedTitle extends ConsumerWidget {
  const _EmbedTitle({required this.title, required this.names, this.url});

  final String title;
  final EmbedNames names;
  final String? url;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.body.copyWith(fontWeight: AppWeights.semi);
    final targetUrl = url;
    if (targetUrl == null) return _EmbedText(title, names: names, style: style);
    // Plain, so that nothing inside it can lead anywhere but to the title's own address.
    final text = Text(
      rewriteTimes(title),
      style: style.copyWith(color: tokens.accent),
    );
    return TextLink(
      onOpen: () => openWrittenLink(ref, targetUrl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          text,
          LinkDestination(url: targetUrl),
        ],
      ),
    );
  }
}

/// The narrowest an inline field gets, and the most of them in a row.
const double _fieldMinWidth = 160;
const int _fieldColumns = 3;

/// Inline fields share the width with those beside them; where only one fits,
/// it has the whole of it, as one that is not inline always does.
class _EmbedFields extends StatelessWidget {
  const _EmbedFields({required this.fields, required this.names});

  final List<api.EmbedField> fields;
  final EmbedNames names;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = AppSpacing.s16;
      final width = constraints.maxWidth;
      final columns = ((width + gap) ~/ (_fieldMinWidth + gap)).clamp(
        1,
        _fieldColumns,
      );
      // Rounded down, or a pixel fraction would push the last one to the next row.
      final share = ((width - gap * (columns - 1)) / columns).floorToDouble();
      return Wrap(
        spacing: gap,
        runSpacing: AppSpacing.s8,
        children: [
          for (final field in fields)
            SizedBox(
              width: field.inline ? share : width,
              child: _EmbedFieldView(field, names),
            ),
        ],
      );
    },
  );
}

class _EmbedFieldView extends StatelessWidget {
  const _EmbedFieldView(this.field, this.names);

  final api.EmbedField field;
  final EmbedNames names;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      MessageLine(
        field.name,
        knownUsernames: names.usernames,
        knownRoleNames: names.roleNames,
        customEmoji: names.customEmoji,
        style: AppText.caption.copyWith(fontWeight: AppWeights.semi),
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
      _EmbedText(
        field.value,
        names: names,
        style: AppText.caption,
        copiedMentions: field.copiedMentions,
      ),
    ],
  );
}

class _EmbedFooter extends ConsumerWidget {
  const _EmbedFooter({this.text, this.timestamp});

  final String? text;
  final int? timestamp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final use24Hour = watchUse24Hour(ref, context);
    final parts = [
      if (text case final text?) rewriteTimes(text, use24Hour: use24Hour),
      if (timestamp case final at?) formatDateTime(at, use24Hour: use24Hour),
    ];
    return Text(
      parts.join(' · '),
      style: AppText.caption.copyWith(color: tokens.textSecondary),
    );
  }
}
