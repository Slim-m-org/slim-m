// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

class _Doubt {
  /// When it held, second by second.
  final at = <int>{};
  int counted = 0;
}

/// What speaks against one person seeing the same people as this app: somebody here whom they
/// never named, and lists of theirs that this app never had.
///
/// It adds up over interruptions, so that a list which is right for a moment does not wipe it out.
/// Only a list with that person in it does, or one that this app comes to have as well.
class ListDoubts {
  /// How long the next key message may take on a bad network.
  static const _grace = 15;

  /// Seconds beyond the grace, together a minute for one person who should not be there.
  static const _enough = 45;

  /// Together, without any grace, for whoever left before anybody named them, and lists that were
  /// told and never explained.
  static const _enoughOver = 90;
  static const remembered = 300;

  final _named = <String>{};
  final _unnamed = <String, _Doubt>{};
  final _strange = <String, _Doubt>{};

  /// Whether the last second counted.
  bool isCounting = false;

  /// They told a list that has [cards] in it.
  void names(Set<String> cards) {
    _named.addAll(cards);
    cards.forEach(_unnamed.remove);
  }

  /// This app has [list] now, so whoever told it was only faster.
  void explains(String list) => _strange.remove(list);

  /// One more second in which they and this app differ; [strange] is their list if this app did
  /// not have it lately. True when it is enough to say so.
  bool differs(int now, Set<String> here, String? strange) {
    _Doubt? worst;
    void add(Map<String, _Doubt> doubts, String key) {
      final doubt = doubts.putIfAbsent(key, _Doubt.new)..at.add(now);
      if (doubt.at.length > (worst?.at.length ?? _grace)) worst = doubt;
    }

    here.difference(_named).forEach((card) => add(_unnamed, card));
    if (strange != null) add(_strange, strange);
    isCounting = worst != null;
    // One second counts once, however many people came at the same time.
    worst?.counted += 1;
    var counted = 0;
    final over = <int>{};
    for (final doubts in [_unnamed, _strange]) {
      doubts.removeWhere((_, doubt) {
        doubt.at.removeWhere((second) => now - second > remembered);
        return doubt.at.isEmpty;
      });
      for (final doubt in doubts.values) {
        counted += doubt.counted;
        if (doubt.at.last != now) over.addAll(doubt.at);
      }
    }
    return isCounting && counted >= _enough || over.length >= _enoughOver;
  }
}
