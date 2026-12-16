// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a viewer's hide and watch of one person mean: a hide is remembered
/// and beats the automatic switch, a watch lasts for this call only.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/share_choices.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';

class _Store implements HiddenStreamStore {
  List<String> saved = [];
  bool ready = true;

  @override
  List<String>? load() => ready ? [...saved] : null;

  @override
  void save(List<String> hidden) => saved = [...hidden];
}

void main() {
  late _Store store;
  late List<Set<String>> applied;
  var auto = true;

  StreamWatchController make({bool screenShare = true}) =>
      StreamWatchController(
        applied.add,
        screenShare: screenShare,
        store: store,
        autoWatch: () => auto,
      );

  setUp(() {
    store = _Store();
    applied = [];
    auto = true;
  });

  test('a hide survives the share ending, the call ending and a restart', () {
    final c = make()..stop('a');
    c.prune({'a'});
    c.prune({});
    expect(c.state.stopped, {'a'});
    c.clear();
    expect(c.state.stopped, {'a'});
    expect(store.saved, ['a']);

    final restarted = make();
    expect(restarted.state.stopped, {'a'});
    restarted.prune({'a'});
    expect(applied.last, {'screen:a'});
  });

  test('a hide beats the switch being on', () {
    store.saved = ['a'];
    final c = make()..prune({'a', 'b'});
    expect(c.state.stopped, {'a'});
  });

  test('a watch clears the saved hide and is not saved itself', () {
    final c = make()
      ..stop('a')
      ..watch('a');
    expect(c.state.stopped, isEmpty);
    expect(store.saved, isEmpty);
    expect(make().state.stopped, isEmpty);
  });

  test(
    'a watch lasts for the call, through the person stopping and starting',
    () {
      auto = false;
      final c = make()
        ..prune({'a'})
        ..watch('a');
      expect(c.state.stopped, isEmpty);
      c.prune({});
      c.prune({'a'});
      expect(c.state.stopped, isEmpty);
      expect(store.saved, isEmpty);
    },
  );

  test('the next call starts from the switch again', () {
    auto = false;
    final c = make()
      ..prune({'a'})
      ..watch('a');
    c.clear();
    c.prune({'a'});
    expect(c.state.stopped, {'a'});
    expect(applied.last, {'screen:a'});
  });

  test('a hide after a watch in the same call is remembered again', () {
    final c = make()
      ..stop('a')
      ..watch('a')
      ..stop('a');
    expect(c.state.stopped, {'a'});
    expect(store.saved, ['a']);
  });

  test('a legacy remembered watch is ignored and dropped on load', () async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.share_watch_choices.one': ['x=1', 'y=0'],
    });
    final prefs = await SharedPreferences.getInstance();
    final store = PrefsHiddenSharesStore(() => prefs, 'one');
    expect(store.load(), ['y']);
    expect(prefs.getStringList('slimm.voice.share_watch_choices.one'), ['y=0']);
  });

  test(
    'the stores round-trip hides, shares per server and cameras as bare ids',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      PrefsHiddenSharesStore(() => prefs, 'one').save(['x', 'y']);
      expect(PrefsHiddenSharesStore(() => prefs, 'one').load(), ['x', 'y']);
      expect(PrefsHiddenSharesStore(() => prefs, 'two').load(), isEmpty);
      PrefsHiddenCamerasStore(() => prefs).save(['u-ada']);
      expect(prefs.getStringList('slimm.voice.hidden_cameras'), ['u-ada']);
      expect(PrefsHiddenCamerasStore(() => prefs).load(), ['u-ada']);
    },
  );

  test('cameras keep their own hides and block camera keys', () {
    make(screenShare: false).stop('a');
    expect(applied.last, {'camera:a'});
    expect(store.saved, ['a']);
  });

  test('hides load once the store is ready, after a hide made before', () {
    store
      ..saved = ['a']
      ..ready = false;
    final c = make();
    expect(c.state.stopped, isEmpty);
    store.ready = true;
    c.stop('b');
    expect(c.state.stopped, {'a', 'b'});
    expect(store.saved, ['a', 'b']);
  });

  test('a held share is never written as a choice', () {
    final c = make()..hold('a');
    expect(c.state.stopped, {'a'});
    expect(store.saved, isEmpty);
    c.release('a');
    expect(c.state.stopped, isEmpty);
    expect(store.saved, isEmpty);
    c.clear();
    expect(make().state.stopped, isEmpty);
  });

  test('releasing a held share keeps a remembered hide', () {
    final c = make()
      ..stop('a')
      ..hold('a')
      ..release('a');
    expect(c.state.stopped, {'a'});
  });

  test('with the switch off a new share starts stopped and blocked', () {
    auto = false;
    final c = make()..prune({'a'});
    expect(c.state.stopped, {'a'});
    expect(applied.last, {'screen:a'});
    expect(store.saved, isEmpty);
    c.prune({});
    expect(c.state.stopped, isEmpty);
    expect(applied.last, isEmpty);
  });

  test('turning the switch on mid-call watches everyone not hidden', () {
    auto = false;
    final c = make()
      ..stop('h')
      ..prune({'a', 'h'});
    expect(c.state.stopped, {'a', 'h'});
    auto = true;
    c.autoWatchTurnedOn();
    expect(c.state.stopped, {'h'});
    expect(applied.last, {'screen:h'});
  });

  test('turning the switch off mid-call leaves what is watched alone', () {
    final c = make()..prune({'a'});
    auto = false;
    c.prune({'a', 'b'});
    expect(c.state.stopped, {'b'});
  });

  test('your own stream is never auto-stopped', () {
    auto = false;
    final c = make()..prune({'me', 'a'}, self: {'me'});
    expect(c.state.stopped, {'a'});
  });

  test('hiding your own preview lasts for the call and is not saved', () {
    final c = make()
      ..prune({'me'}, self: {'me'})
      ..stop('me');
    expect(c.state.stopped, {'me'});
    expect(store.saved, isEmpty);
    c.clear();
    expect(c.state.stopped, isEmpty);
  });

  test('a stream present when the call is joined is offered, not watched', () {
    auto = false;
    final c = make()..prune({'a'});
    c.clear();
    c.prune({'a'});
    expect(c.state.stopped, {'a'});
  });

  test('focus ends with the share it was given to', () {
    final c = make()
      ..prune({'a', 'b'})
      ..focus('b');
    c.prune({'a'});
    expect(c.state.focused, isNull);
    c.focus('a');
    c.stop('a');
    expect(c.state.focused, isNull);
  });

  test('the oldest hides are dropped past the cap', () {
    final c = make();
    for (var i = 0; i <= kMaxShareChoices; i++) {
      c.stop('p$i');
    }
    expect(store.saved.length, kMaxShareChoices);
    expect(store.saved.contains('p0'), isFalse);
  });
}
