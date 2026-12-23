// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows and answers `FuzzServer` keeps, split from it for the file budget.
library;

class FuzzObject {
  FuzzObject({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.z,
    required this.seq,
    required this.author,
    required this.props,
  });

  final String id;
  final String kind;
  double x;
  double y;
  double w;
  double h;
  int z;
  final int seq;
  final String? author;
  Map<String, dynamic> props;
  int? deletedAt;

  bool get live => deletedAt == null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'z_index': z,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    'props': props,
    'author_id': author,
    'seq': seq,
    'created_at': 0,
  };
}

class FuzzOp {
  FuzzOp({
    required this.seq,
    required this.id,
    required this.kind,
    required this.actor,
    required this.createdAt,
  });

  final int seq;
  final String id;
  final String kind;
  final String actor;
  final int createdAt;
  String? objectId;
  List<String> targets = const [];
  double? x;
  double? y;
  double? w;
  double? h;
  int? beforeSeq;
  List<String> kinds = const [];
  String? scopeAuthor;
  List<String> spared = const [];
  String? targetOp;
  int? z;
  Map<String, dynamic>? props;

  /// As the ops feed carries it; [placed] is the object it placed, if there is one still.
  Map<String, dynamic> toJson(FuzzObject? placed) {
    final base = <String, dynamic>{
      'seq': seq,
      'id': id,
      'actor_id': actor,
      'created_at': createdAt,
    };
    switch (kind) {
      case 'place':
        return {
          ...base,
          'kind': 'place',
          'object': placed != null && placed.live ? placed.toJson() : null,
        };
      case 'remove':
        return {...base, 'kind': 'remove', 'object_ids': targets};
      case 'clear':
        return {
          ...base,
          'kind': kinds.isEmpty && scopeAuthor == null && spared.isEmpty
              ? 'clear'
              : 'clear_scoped',
          if (spared.isNotEmpty) 'spared_ids': spared,
          'before_seq': beforeSeq,
          if (kinds.isNotEmpty) 'kinds': kinds,
          if (scopeAuthor != null) 'author_id': scopeAuthor,
        };
      case 'restore':
        return {
          ...base,
          'kind': 'restore',
          'target_op': targetOp,
          'object_ids': targets,
        };
      case 'move':
        return {
          ...base,
          'kind': 'move',
          'object_id': objectId,
          'x': x,
          'y': y,
          'w': w,
          'h': h,
        };
      case 'reorder':
        return {
          ...base,
          'kind': 'reorder',
          'object_id': objectId,
          'z_index': z,
        };
      default:
        return {...base, 'kind': 'edit', 'object_id': objectId, 'props': props};
    }
  }
}

/// A refusal the HTTP layer would turn into a status code.
class FuzzRefusal implements Exception {
  const FuzzRefusal(this.status, this.message);

  final int status;
  final String message;
}

class FuzzSubmit {
  FuzzSubmit(this.op, this.affected, this.fresh);

  final FuzzOp? op;
  final int affected;
  final bool fresh;
  int seq = 0;
  String kind = '';
  String id = '';
  int createdAt = 0;

  Map<String, dynamic> toJson() => {
    'op': {
      'id': id,
      'seq': seq,
      'kind': kind,
      'affected': affected,
      'created_at': createdAt,
    },
    'fresh': fresh,
  };
}

/// One page of what the board holds inside the box [q] asks for, topmost kept.
Map<String, dynamic> fuzzViewport(
  Iterable<FuzzObject> live,
  Map<String, String> q,
  int head,
) {
  final minX = double.parse(q['min_x']!);
  final minY = double.parse(q['min_y']!);
  final maxX = double.parse(q['max_x']!);
  final maxY = double.parse(q['max_y']!);
  final limit = (int.tryParse(q['limit'] ?? '') ?? 500).clamp(1, 2000);
  final inside =
      [
        for (final o in live)
          if (o.x <= maxX &&
              o.x + o.w >= minX &&
              o.y <= maxY &&
              o.y + o.h >= minY)
            o,
      ]..sort((a, b) {
        final z = b.z.compareTo(a.z);
        return z != 0 ? z : b.seq.compareTo(a.seq);
      });
  final hasMore = inside.length > limit;
  final page = inside.take(limit).toList().reversed.toList();
  return {
    'objects': [for (final o in page) o.toJson()],
    'has_more': hasMore,
    'latest_seq': head,
  };
}
