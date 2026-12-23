// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Verifies every upgrade path between the committed drift schema snapshots
/// lands on the schema the Dart tables declare, so a step added without
/// updating `drift_schemas/` is caught here.
library;

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

import 'generated/schema.dart';

void main() {
  late SchemaVerifier verifier;

  setUpAll(() => verifier = SchemaVerifier(GeneratedHelper()));

  test('the snapshots cover the current schema version', () {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(
      () => GeneratedHelper()
          .databaseForVersion(NativeDatabase.memory(), db.schemaVersion),
      returnsNormally,
    );
  });

  test('a fresh install matches the current snapshot', () async {
    final db = SlimmDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v36 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(36);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v32 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(32);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v30 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(30);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v29 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(29);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v28 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(28);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v27 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(27);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v26 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(26);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v25 upgrades to the current schema', () async {
    final schema = await verifier.schemaAt(25);
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, db.schemaVersion);
  });

  test('v25 with the old hand-made messages_channel_seq index upgrades',
      () async {
    final schema = await verifier.schemaAt(25);
    schema.rawDatabase.execute(
        'CREATE INDEX messages_channel_seq ON messages (channel_id, seq DESC)');
    final db = SlimmDatabase(schema.newConnection());
    addTearDown(db.close);

    await verifier.migrateAndValidate(db, db.schemaVersion);
  });
}
