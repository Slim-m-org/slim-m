// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the server's data key lives, from `GET /space/data-key`.
library;

class DataKeyStatus {
  const DataKeyStatus({
    required this.source,
    required this.recoverable,
    required this.confirmed,
    required this.identitySealed,
    required this.staleFile,
    this.blobSealing = 'off',
  });

  /// `environment`, `file`, `volume` or `unknown`.
  final String source;

  /// The key is held outside the data volume, or an export was confirmed.
  final bool recoverable;
  final bool confirmed;
  final bool identitySealed;

  /// A copy of the key sits in the data volume beside the one in use.
  final bool staleFile;

  /// `off`, `waiting_for_recoverable_key` or `on`; `off` from a server before sealing.
  final String blobSealing;

  factory DataKeyStatus.fromJson(Map<String, dynamic> json) => DataKeyStatus(
        source: json['source'] as String,
        recoverable: json['recoverable'] as bool,
        confirmed: json['confirmed'] as bool,
        identitySealed: json['identity_sealed'] as bool,
        staleFile: json['stale_file'] as bool,
        blobSealing: json['blob_sealing'] as String? ?? 'off',
      );
}
