// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// A device signed in to the account.
class Device {
  const Device({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.lastSeenAt,
    required this.isCurrent,
    this.clientKind,
    this.clientVersion,
    this.signedInAt,
  });

  final String id;
  final String name;

  /// When this install first signed in; signing in again keeps it.
  final int createdAt;

  /// When the current session began, or null from a server older than this field.
  final int? signedInAt;
  final int? lastSeenAt;

  /// A coarse client kind ("ios"/"android"/"desktop"/"web"), or null for a
  /// session opened before this field existed.
  final String? clientKind;

  /// The app version that opened this session, or null; same absence rule as
  /// [clientKind].
  final String? clientVersion;

  /// True for the device making the request, so the UI can label it and warn
  /// before someone signs themselves out.
  final bool isCurrent;

  factory Device.fromJson(Map<String, dynamic> json) => Device(
        id: json['id'] as String,
        name: json['name'] as String,
        createdAt: json['created_at'] as int,
        signedInAt: json['signed_in_at'] as int?,
        lastSeenAt: json['last_seen_at'] as int?,
        clientKind: json['client_kind'] as String?,
        clientVersion: json['client_version'] as String?,
        isCurrent: json['is_current'] as bool,
      );
}
