// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A blocks controller that holds the state it is given and never fetches.
library;

import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';

class FixedBlocksController extends BlocksController {
  FixedBlocksController(super.ref, BlocksState fixed) {
    state = fixed;
  }

  void show(BlocksState next) => state = next;

  @override
  Future<void> refresh() async {}
}
