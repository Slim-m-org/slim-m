// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Unsent composer text, saved against the channel it was typed in and restored
/// against whichever channel is open now, whether or not the widget survived.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';

const _heldSeparator = '\u0001held\u0001';

/// The draft row of a held send: its token, and the browser tab that holds it.
class _HeldRow {
  const _HeldRow(this.token, this.tabId);

  static _HeldRow? parse(String key) {
    if (!key.contains(_heldSeparator)) return null;
    final tab = key.lastIndexOf(_tabSeparator);
    return tab < 0
        ? _HeldRow(key, null)
        : _HeldRow(
            key.substring(0, tab),
            key.substring(tab + _tabSeparator.length),
          );
  }

  static const _tabSeparator = '\u0001tab\u0001';

  final String token;

  /// Null where one process is the whole session.
  final String? tabId;

  String get key => tabId == null ? token : '$token$_tabSeparator$tabId';
}

/// Holds every channel's unsent composer text, in memory and on disk.
///
/// The map is authoritative once loaded, because a composer opening a channel
/// needs an answer in the same frame; the disk write is fire-and-forget so no
/// keystroke waits on it. A reply target is deliberately not kept, since
/// `ChannelScreen` clears it on a channel switch, and staged attachments never
/// reach disk because the server sweeps an unsent upload after a day.
class ChannelDraftsController {
  ChannelDraftsController(this._ref) : _session = _ref.read(sessionProvider) {
    _account = _session.tokens?.userId;
    _coldStart = _account == null;
    _sub = _session.changes.listen(_onSessionChanged);
    unawaited(restored);
  }

  final Ref _ref;
  final api.SessionStore _session;
  final Map<String, String> _drafts = {};

  /// The channels holding unsent words, for the rail to keep them listed.
  final drafted = ValueNotifier<Set<String>>(const {});

  void _publishDrafted() {
    final next = {
      for (final entry in _drafts.entries)
        if (entry.value.trim().isNotEmpty) entry.key,
    };
    if (!setEquals(next, drafted.value)) drafted.value = next;
  }

  final Map<String, List<_OpenComposer>> _composers = {};
  final Map<String, ({String channelId, String text})> _held = {};
  late final StreamSubscription<api.TokenPair?> _sub;
  String? _account;

  /// Whether nobody has been signed in yet since this was made.
  late bool _coldStart;

  /// Counts the changes of who is signed in, so a restore that began under one person stops for the next.
  int _turn = 0;

  /// Completes once the on-disk drafts have been merged in; a composer that
  /// opened first fills itself from this.
  ///
  /// A restore that failed is tried again by the next composer to ask: the
  /// database can open on a retry, and an empty field over a saved draft would
  /// have it overwritten. Signed out there is nothing to restore: the rows on
  /// disk may be anybody's until a sign-in has settled whose they are.
  Future<void> get restored => _restoring ??= _restoreFor(_turn);
  Future<void>? _restoring;

  Future<void> _restoreFor(int turn) async {
    final done = _account != null && await _restore(turn);
    // The getter has to have stored this before it can be dropped again.
    await null;
    if (turn != _turn) return restored;
    if (!done) _restoring = null;
  }

  /// Fills only channels the map has nothing for, never replacing it wholesale.
  /// Somebody typing during the restore is stating a newer intent than the row
  /// being read, so `putIfAbsent` is the whole of that rule.
  ///
  /// A held row of another open tab may be a send still under way there, so it
  /// stays on disk until a start with no other tab.
  Future<bool> _restore(int turn) async {
    final account = _account;
    try {
      final store = await _ref.read(storeProvider.future);
      final tabs = _ref.read(crossTabProvider);
      final tabId = await tabs.tabId;
      final otherTabs = await tabs.anotherTabIsOpen();
      // Read last, so a send held or released during the answers above is seen as it now is.
      final saved = await store.drafts(owner: account);
      if (turn != _turn) return false;
      final leftovers = <MapEntry<String, String>>[];
      for (final entry in saved.entries) {
        final held = _HeldRow.parse(entry.key);
        if (held != null) {
          final mayBeLive = otherTabs && (tabId == null || held.tabId != tabId);
          if (!mayBeLive && !_held.containsKey(held.token)) {
            leftovers.add(entry);
          }
        } else {
          _drafts.putIfAbsent(entry.key, () => entry.value);
        }
      }
      // After every plain row, because the disk order is not the typing order.
      for (final entry in leftovers) {
        _mergeLeftover(
          entry.key.split(_heldSeparator).first,
          entry.key,
          entry.value,
        );
      }
      _publishDrafted();
      return true;
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.data,
        'Could not restore saved message drafts',
        error,
        stack,
      );
      // Quiet on purpose: see this class's doc on the fire-and-forget write.
      return false;
    }
  }

  /// Text of a send that never queued before the app stopped goes back ahead of the channel's draft.
  void _mergeLeftover(String channelId, String key, String text) {
    if (_account == null) return;
    final current = _drafts[channelId] ?? '';
    save(channelId, current.trim().isEmpty ? text : '$text\n$current');
    unawaited(_persist(key, ''));
  }

  /// Keeps [text] taken by a send that waits for uploads, until [releaseHeld] says it was queued.
  String hold(String channelId, String text) {
    final token = '$channelId$_heldSeparator${api.newUuidV7()}';
    _held[token] = (channelId: channelId, text: text);
    if (_account != null) unawaited(_persistHeld(token, text));
    return token;
  }

  void releaseHeld(String token) {
    if (_held.remove(token) == null || _account == null) return;
    unawaited(_persistHeld(token, ''));
  }

  Future<void> _persistHeld(String token, String text) async {
    final turn = _turn;
    final tabId = await _ref.read(crossTabProvider).tabId;
    if (turn != _turn) return;
    await _persist(_HeldRow(token, tabId).key, text);
  }

  /// Registers the composer now showing [channelId]; returns how to unregister it.
  /// [onSent] hears a command that finished after its own composer closed.
  /// [onUserChanged] hears that somebody else, or nobody, is signed in now; what
  /// was typed goes with the person who typed it, unless [typedByThem] says it is
  /// a start that only now read who is signed in.
  void Function() listenForGiveBack(
    String channelId,
    void Function(String text) takeBack, {
    void Function(String text)? onSent,
    void Function({required bool typedByThem})? onUserChanged,
  }) {
    final open = (
      takeBack: takeBack,
      onSent: onSent,
      onUserChanged: onUserChanged,
    );
    _composers.putIfAbsent(channelId, () => []).add(open);
    return () => _composers[channelId]?.remove(open);
  }

  /// A command typed as [text] in [channelId] has run: no saved draft or open field keeps it to run again.
  void dropSent(String channelId, String text) {
    if (draftFor(channelId) == text) clear(channelId);
    for (final open in List.of(_composers[channelId] ?? const [])) {
      open.onSent?.call(text);
    }
  }

  /// Hands [text] of a send that will not happen to the open composer of [channelId], else to its draft.
  void giveBack(String channelId, String text) {
    if (text.isEmpty) return;
    final open = _composers[channelId];
    if (open != null && open.isNotEmpty) {
      open.last.takeBack(text);
      return;
    }
    final current = draftFor(channelId);
    save(channelId, current.trim().isEmpty ? text : '$text\n$current');
  }

  /// Whatever was last saved for [channelId], or an empty string if there is
  /// nothing to restore.
  String draftFor(String channelId) => _drafts[channelId] ?? '';

  /// Saves [text] as [channelId]'s draft, or forgets it once it is empty: an
  /// empty draft and no draft have to read the same way, or every channel a
  /// member ever opens and leaves empty grows the map forever.
  void save(String channelId, String text) {
    if (_account == null) return;
    if (text.isEmpty) {
      // An empty field over a draft not read back yet is not the wish to drop it.
      if (_drafts.remove(channelId) == null) return;
    } else {
      _drafts[channelId] = text;
    }
    _publishDrafted();
    unawaited(_persist(channelId, text));
  }

  /// Forgets [channelId]'s draft outright, called once its text has been
  /// sent rather than left to [save] with an empty string a rebuild later.
  void clear(String channelId) {
    if (_account == null) return;
    _drafts.remove(channelId);
    _publishDrafted();
    unawaited(_persist(channelId, ''));
  }

  /// Mirrors one channel's draft to disk. Never awaited by a caller; see the
  /// class doc for why a keystroke does not wait on a write.
  Future<void> _persist(String channelId, String text) async {
    final account = _account;
    try {
      final store = await _ref.read(storeProvider.future);
      // The wait can outlast the sign-in the text was typed under, here or in the tab that shares the store.
      if (_session.tokens?.userId != account) return;
      await store.saveDraft(
        channelId,
        text,
        now: DateTime.now().millisecondsSinceEpoch,
        owner: account,
      );
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.data,
        'Could not save a message draft',
        error,
        stack,
      );
      // See _restore.
    }
  }

  /// Sign-out, or a different account signing in on this process, empties
  /// every draft and every open composer: the same account-boundary rule
  /// `BlocksController` already follows, because Riverpod's container outlives a
  /// sign-out and the next account on this device must never read the last one's
  /// unfinished words. An open composer counts, since it saves what it shows when
  /// it closes, by then under the next account.
  /// The rows themselves go with the rest of the local cache in
  /// `MessageStore.clear()`, which sign-out already calls; this drops the map so
  /// the in-memory copy cannot outlive them.
  void _onSessionChanged(api.TokenPair? tokens) {
    if (tokens?.userId == _account) return;
    // The first account is a cold start reading the key store, not a switch.
    final coldStart = _coldStart;
    _coldStart = false;
    _account = tokens?.userId;
    _turn++;
    _restoring = null;
    _drafts.clear();
    _publishDrafted();
    unawaited(restored);
    for (final open in [for (final list in _composers.values) ...list]) {
      open.onUserChanged?.call(typedByThem: coldStart);
    }
  }

  // [drafted] stays usable: a composer saves its words while the tree is torn down.
  void dispose() => unawaited(_sub.cancel());
}

/// Deliberately not `autoDispose`: a draft has to survive for as long as the
/// session does, independent of whether any particular `ChannelScreen` is
/// currently mounted to read or write one.
final channelDraftsProvider = Provider<ChannelDraftsController>((ref) {
  final controller = ChannelDraftsController(ref);
  ref.onDispose(controller.dispose);
  return controller;
});

/// [ChannelDraftsController.drafted] as a provider.
final draftedChannelIdsProvider = Provider<Set<String>>((ref) {
  final drafted = ref.watch(channelDraftsProvider).drafted;
  drafted.addListener(ref.invalidateSelf);
  ref.onDispose(() => drafted.removeListener(ref.invalidateSelf));
  return drafted.value;
});

typedef _OpenComposer = ({
  void Function(String text) takeBack,
  void Function(String text)? onSent,
  void Function({required bool typedByThem})? onUserChanged,
});
