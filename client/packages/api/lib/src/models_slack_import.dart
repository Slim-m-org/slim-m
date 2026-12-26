// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The export file a Slack workspace is copied from.
library;

class SlackExport {
  const SlackExport({
    required this.fileName,
    required this.size,
    required this.received,
    required this.partMaxBytes,
    this.read,
    this.preview,
  });

  final String fileName;
  final int size;

  /// How many bytes the server has; the next part begins there.
  final int received;
  final int partMaxBytes;

  /// While the server reads the file: the share that is done, 0 to 1.
  final double? read;

  /// What it holds, once it was read.
  final SlackExportPreview? preview;

  bool get isWhole => received >= size;

  factory SlackExport.fromJson(Map<String, dynamic> json) {
    final preview = json['preview'] as Map<String, dynamic>?;
    return SlackExport(
      fileName: json['file_name'] as String,
      size: json['size'] as int,
      received: json['received'] as int,
      partMaxBytes: json['part_max_bytes'] as int,
      read: (json['read'] as num?)?.toDouble(),
      preview: preview == null ? null : SlackExportPreview.fromJson(preview),
    );
  }
}

/// Counts of what an export holds.
class SlackExportPreview {
  const SlackExportPreview({
    required this.workspace,
    required this.channels,
    required this.archived,
    required this.privateChannels,
    required this.people,
    required this.messages,
    required this.threads,
    required this.files,
    required this.filesGone,
    required this.direct,
    this.oldestMs,
    this.newestMs,
  });

  /// Empty when the file's name does not say it.
  final String workspace;
  final int channels;

  /// How many of [channels] are archived at Slack.
  final int archived;

  /// How many of [channels] are private.
  final int privateChannels;
  final int people;
  final int messages;
  final int threads;
  final int files;

  /// Files that Slack does not hand out any more.
  final int filesGone;

  /// Conversations between single people, which are never copied.
  final int direct;
  final int? oldestMs;
  final int? newestMs;

  factory SlackExportPreview.fromJson(Map<String, dynamic> json) {
    int count(String name) => json[name] as int? ?? 0;
    return SlackExportPreview(
      workspace: json['workspace'] as String? ?? '',
      channels: count('channels'),
      archived: count('archived'),
      privateChannels: count('private_channels'),
      people: count('people'),
      messages: count('messages'),
      threads: count('threads'),
      files: count('files'),
      filesGone: count('files_gone'),
      direct: count('direct'),
      oldestMs: json['oldest_ms'] as int?,
      newestMs: json['newest_ms'] as int?,
    );
  }
}
