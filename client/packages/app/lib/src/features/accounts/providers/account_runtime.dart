// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One account's container with the live facts the switcher shows about it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account.dart';
import 'account_slot.dart';
import 'account_unread.dart';

/// One account's container with the live facts the switcher shows about it.
class AccountRuntime {
  AccountRuntime(this.slot, this.container);

  final AccountSlot slot;
  final ProviderContainer container;
  AccountUnread unread = AccountUnread.none;
  bool inCall = false;
  bool signedIn = false;
  final List<void Function()> cancels = [];

  Account? get account => slot.account;
}
