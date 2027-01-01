// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:slimm_api/api.dart';

import 'call_place.dart';

/// How the session ends when [error] says that there is nothing left to do in this call.
CallKeyEnd? endFor(ApiException error) => switch (error) {
  ConflictException(code: CallRefusal.isOver) => CallKeyEnd.callOver,
  ConflictException(code: CallRefusal.cardReplaced) => CallKeyEnd.replaced,
  ConflictException(code: CallRefusal.isFull) => CallKeyEnd.full,
  _ => null,
};

/// Whether asking again may help.
bool mayPass(ApiException error) => switch (error) {
  BadRequestException() ||
  ForbiddenException() ||
  NotFoundException() ||
  NotConfiguredException() => false,
  _ => true,
};
