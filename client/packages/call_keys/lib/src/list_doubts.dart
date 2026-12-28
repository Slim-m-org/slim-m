// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

class _Doubt {
  int seconds = 0;
  int counted = 0;
  int lastAt = 0;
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
  static const _remembered = 300;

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
      final doubt = doubts.putIfAbsent(key, _Doubt.new)
        ..seconds += 1
        ..lastAt = now;
      if (doubt.seconds > (worst?.seconds ?? _grace)) worst = doubt;
    }

    here.difference(_named).forEach((card) => add(_unnamed, card));
    if (strange != null) add(_strange, strange);
    isCounting = worst != null;
    // One second counts once, however many people came at the same time.
    worst?.counted += 1;
    var counted = 0;
    for (final doubts in [_unnamed, _strange]) {
      doubts.removeWhere((_, doubt) => now - doubt.lastAt > _remembered);
      counted += doubts.values.fold(0, (sum, doubt) => sum + doubt.counted);
    }
    return isCounting && counted >= _enough;
  }
}
