// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The test binding with the engine's rules on both sides of the repair.
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/repairing_binding.dart';

import 'engine_semantics_tree.dart';

/// One framework, seen twice: as the stock engine gets it, and repaired.
class SemanticsBindingUnderTest extends AutomatedTestWidgetsFlutterBinding {
  var engine = EngineSemanticsTree();
  void Function(EngineSemanticsTree view)? replayLast;

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() => EngineTreeBuilder(
    super.createSemanticsUpdateBuilder(),
    (update, names, fields) {
      engine.commit(update, names, fields);
      replayLast = (view) => view.commit(update, names, fields);
    },
  );
}

class RepairedBinding extends SemanticsBindingUnderTest
    with RepairsSemanticsUpdates {
  var stock = EngineSemanticsTree();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() => EngineTreeBuilder(
    super.createSemanticsUpdateBuilder(),
    (update, names, fields) => stock.commit(update, names, fields),
  );
}
