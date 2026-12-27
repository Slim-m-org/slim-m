// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings search offers linking Slack only on a server that does.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/settings_index.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index_gates.dart';
import 'package:slimm_app/src/providers/server_info.dart';

Future<List<String>> _found({required bool? linksSlack}) async {
  final server = api.Version(
    name: 'slim-m',
    version: '1.0.0',
    protocol: 1,
    slackLinkEnabled: linksSlack,
  );
  final container = ProviderContainer(
    overrides: [serverInfoProvider.overrideWith((ref) async => server)],
  );
  addTearDown(container.dispose);
  container.listen(personalSearchEntriesProvider, (_, _) {});
  await container.read(serverInfoProvider.future);
  final entries = container.read(personalSearchEntriesProvider);
  return [for (final entry in searchSettings('unlink', entries)) entry.label];
}

void main() {
  test('a server that links Slack has it in the search', () async {
    expect(await _found(linksSlack: true), contains('Slack'));
  });

  test('any other server never offers it', () async {
    expect(await _found(linksSlack: false), isNot(contains('Slack')));
    expect(await _found(linksSlack: null), isNot(contains('Slack')));
  });
}
