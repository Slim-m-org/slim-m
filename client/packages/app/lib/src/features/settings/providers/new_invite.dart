// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The invite somebody just made, shown on top of the list to be copied until
/// they are done with it. Gone with the page, unlike the invite.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

final newInviteProvider = StateProvider.autoDispose<api.Invite?>((ref) => null);
