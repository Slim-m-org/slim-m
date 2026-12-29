// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a reply also mentions the author it answers.
///
/// On unless the person turned it off, and the last choice sticks between
/// replies and restarts, as Discord's reply toggle does.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../providers/preference_controller.dart';

const replyMentionKey = 'slimm.composer.reply_mention';

bool loadReplyMention(SharedPreferences prefs) =>
    prefs.getBool(replyMentionKey) ?? true;

class ReplyMentionController extends BoolPreferenceController {
  ReplyMentionController() : super(storageKey: replyMentionKey, fallback: true);
}

final replyMentionProvider = NotifierProvider<ReplyMentionController, bool>(
  ReplyMentionController.new,
);
