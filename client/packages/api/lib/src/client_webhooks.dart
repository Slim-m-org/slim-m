// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'client.dart';
import 'client_transport.dart';

/// One webhook, as the admin surface lists it. Never carries a credential.
class Webhook {
  const Webhook({
    required this.id,
    required this.channelId,
    required this.label,
    required this.createdAt,
    this.lastDeliveryAt,
    this.createdByDisplayName,
    this.userId,
    this.avatarUpdatedAt,
  });

  factory Webhook.fromJson(Map<String, dynamic> json) => Webhook(
        id: json['id'] as String,
        channelId: json['channel_id'] as String,
        label: json['label'] as String,
        createdAt: json['created_at'] as int,
        lastDeliveryAt: json['last_delivery_at'] as int?,
        createdByDisplayName: json['created_by_display_name'] as String?,
        userId: json['user_id'] as String?,
        avatarUpdatedAt: json['avatar_updated_at'] as int?,
      );

  final String id;
  final String channelId;
  final String label;
  final int createdAt;

  /// Null if this webhook has never delivered.
  final int? lastDeliveryAt;

  /// Who minted this webhook. Null if that admin's own account has since
  /// been deleted; the webhook itself keeps working either way.
  final String? createdByDisplayName;

  /// The account its posts are by, whose avatar is the webhook's picture. Null
  /// from a server too old to give a webhook one.
  final String? userId;

  /// When its picture was last set, or null for none.
  final int? avatarUpdatedAt;
}

/// A freshly created webhook, and the only time its delivery path is ever
/// legible.
class NewWebhook {
  const NewWebhook({required this.webhook, required this.deliveryPath});

  factory NewWebhook.fromJson(Map<String, dynamic> json) => NewWebhook(
        webhook: Webhook.fromJson(json['webhook'] as Map<String, dynamic>),
        deliveryPath: json['delivery_path'] as String,
      );

  final Webhook webhook;

  /// `/webhooks/{id}/{token}`, shown once and unrecoverable afterwards: the
  /// server stores only a hash. Not a full URL - join it to the address this
  /// client already talks to the deployment on to show a pasteable one.
  final String deliveryPath;
}

/// Webhooks: minting, listing, renaming, rotating, revoking and their
/// pictures, the `webhooks` tag. All of them need MANAGE_SERVER. See
/// `docs/decisions/0030-incoming-webhooks.md`.
extension SlimmApiWebhooks on SlimmApi {
  /// Webhooks in the deployment, newest first. Carries no credential.
  Future<List<Webhook>> listWebhooks() async {
    final json = await send('GET', '/webhooks');
    return (json as List<dynamic>)
        .map((entry) => Webhook.fromJson(entry as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Mints a webhook on [channelId] and returns it with its delivery path,
  /// shown only this once.
  Future<NewWebhook> createWebhook(String channelId, String label) async {
    final json = await send(
      'POST',
      '/webhooks',
      body: {'channel_id': channelId, 'label': label},
    );
    return NewWebhook.fromJson(json as Map<String, dynamic>);
  }

  /// Renames a webhook's admin-facing label.
  Future<Webhook> renameWebhook(String webhookId, String label) async {
    final json = await send(
      'PATCH',
      '/webhooks/$webhookId',
      body: {'label': label},
    );
    return Webhook.fromJson(json as Map<String, dynamic>);
  }

  /// Uploads (or replaces) a webhook's picture, shown on every post that
  /// brings none of its own.
  Future<Webhook> uploadWebhookAvatar(String webhookId, List<int> bytes) async {
    final json =
        await send('POST', '/webhooks/$webhookId/avatar', bytes: bytes);
    return Webhook.fromJson(json as Map<String, dynamic>);
  }

  /// Removes a webhook's picture. Not an error if there was none.
  Future<void> deleteWebhookAvatar(String webhookId) =>
      send('DELETE', '/webhooks/$webhookId/avatar', expectNoContent: true);

  /// Replaces a webhook's token, keeping the webhook and its principal. The
  /// old delivery path 404s at once; the new one is in the result, once.
  Future<NewWebhook> rotateWebhook(String webhookId) async {
    final json = await send('POST', '/webhooks/$webhookId/rotate');
    return NewWebhook.fromJson(json as Map<String, dynamic>);
  }

  /// Revokes a webhook. Its delivery path 404s on its very next attempt.
  Future<void> revokeWebhook(String webhookId) =>
      send('POST', '/webhooks/$webhookId/revoke', expectNoContent: true);
}
