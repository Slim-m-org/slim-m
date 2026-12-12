// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A viewer's watch or stop for one person is remembered across shares, calls
/// and restarts, and the "watch automatically" setting only decides the rest.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/share_choices.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';

class _Store implements ShareChoiceStore {
  Map<String, bool> saved = {};
  bool ready = true;

  @override
  Map<String, bool>? load() => ready ? {...saved} : null;

  @override
  void save(Map<String, bool> choices) => saved = {...choices};
}

void main() {
  late _Store store;
  late List<Set<String>> applied;
  var auto = true;

  ShareWatchController make() =>
      ShareWatchController(applied.add, store: store, autoWatch: () => auto);

  setUp(() {
    store = _Store();
    applied = [];
    auto = true;
  });

  test('a stop survives the share ending, the call ending and a restart', () {
    final c = make()..stop('a');
    c.prune({'a'});
    c.prune({});
    expect(c.state.stopped, {'a'});
    c.clear();
    expect(c.state.stopped, {'a'});
    expect(store.saved, {'a': false});

    final restarted = make();
    expect(restarted.state.stopped, {'a'});
    restarted.prune({'a'});
    expect(applied.last, {'screen:a'});
  });

  test('choices load once the store is ready, after a stop made before', () {
    store
      ..saved = {'a': false}
      ..ready = false;
    final c = make();
    expect(c.state.stopped, isEmpty);
    store.ready = true;
    c.stop('b');
    expect(c.state.stopped, {'a', 'b'});
    expect(store.saved, {'a': false, 'b': false});
  });

  test('watching again is remembered too', () {
    final c = make()
      ..stop('a')
      ..watch('a');
    expect(c.state.stopped, isEmpty);
    expect(store.saved, {'a': true});
    expect(make().state.stopped, isEmpty);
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

  test('releasing a held share keeps a remembered stop', () {
    final c = make()
      ..stop('a')
      ..hold('a')
      ..release('a');
    expect(c.state.stopped, {'a'});
  });

  test('with auto-watch off a new share starts stopped and blocked', () {
    auto = false;
    final c = make()..prune({'a'});
    expect(c.state.stopped, {'a'});
    expect(applied.last, {'screen:a'});
    expect(store.saved, isEmpty);
    c.prune({});
    expect(c.state.stopped, isEmpty);
    expect(applied.last, isEmpty);
  });

  test('watching an offered share sticks over auto-watch off', () {
    auto = false;
    final c = make()
      ..prune({'a'})
      ..watch('a');
    expect(c.state.stopped, isEmpty);
    c.prune({});
    c.prune({'a'});
    expect(c.state.stopped, isEmpty);
    expect(make().state.stopped, isEmpty);
  });

  test('a remembered stop wins with auto-watch on', () {
    store.saved = {'a': false};
    final c = make()..prune({'a', 'b'});
    expect(c.state.stopped, {'a'});
  });

  test('your own share is never auto-stopped', () {
    auto = false;
    final c = make()..prune({'me', 'a'}, self: {'me'});
    expect(c.state.stopped, {'a'});
  });

  test('a share present when the call is joined is offered, not watched', () {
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

  test('the store round-trips choices per server', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final a = PrefsShareChoiceStore(() => prefs, 'one')
      ..save({'x': false, 'y': true});
    expect(a.load(), {'x': false, 'y': true});
    expect(PrefsShareChoiceStore(() => prefs, 'two').load(), isEmpty);
  });

  test('the oldest choices are dropped past the cap', () {
    final c = make();
    for (var i = 0; i <= kMaxShareChoices; i++) {
      c.stop('p$i');
    }
    expect(store.saved.length, kMaxShareChoices);
    expect(store.saved.containsKey('p0'), isFalse);
  });
}
