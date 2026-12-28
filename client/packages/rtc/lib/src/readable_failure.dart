// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which failures may be read out to a person.
library;

/// A failure whose `toString` is a sentence written for people.
abstract interface class ReadableFailure {}

/// [cause] as a sentence, or null when all it has is an exception's own text, which belongs in the log.
String? readableFailure(Object? cause) =>
    cause is ReadableFailure ? cause.toString() : null;
