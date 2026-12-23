<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Operations of the Discord-compatible API

Every operation Discord's published description offers to a bot token, and what this server does with it.
`crates/slimm-server/tests/it_discord/coverage.rs` compares this table with the real router; run it with `--no-capture` for the new text.

80 done, 34 partly, 131 missing.

| Operation | Address | State |
| --- | --- | --- |
| get_my_application | `GET /applications/@me` | done |
| update_my_application | `PATCH /applications/@me` | missing |
| get_application | `GET /applications/{application_id}` | missing |
| update_application | `PATCH /applications/{application_id}` | missing |
| applications_get_activity_instance | `GET /applications/{application_id}/activity-instances/{instance_id}` | missing |
| upload_application_attachment | `POST /applications/{application_id}/attachment` | missing |
| list_application_commands | `GET /applications/{application_id}/commands` | done |
| bulk_set_application_commands | `PUT /applications/{application_id}/commands` | done |
| create_application_command | `POST /applications/{application_id}/commands` | done |
| get_application_command | `GET /applications/{application_id}/commands/{command_id}` | done |
| update_application_command | `PATCH /applications/{application_id}/commands/{command_id}` | done |
| delete_application_command | `DELETE /applications/{application_id}/commands/{command_id}` | done |
| list_application_emojis | `GET /applications/{application_id}/emojis` | partly: the server's that the bot added |
| create_application_emoji | `POST /applications/{application_id}/emojis` | partly: a server emoji, so it needs Manage Server |
| get_application_emoji | `GET /applications/{application_id}/emojis/{emoji_id}` | done |
| update_application_emoji | `PATCH /applications/{application_id}/emojis/{emoji_id}` | done |
| delete_application_emoji | `DELETE /applications/{application_id}/emojis/{emoji_id}` | done |
| get_entitlements | `GET /applications/{application_id}/entitlements` | missing |
| create_entitlement | `POST /applications/{application_id}/entitlements` | missing |
| get_entitlement | `GET /applications/{application_id}/entitlements/{entitlement_id}` | missing |
| delete_entitlement | `DELETE /applications/{application_id}/entitlements/{entitlement_id}` | missing |
| consume_entitlement | `POST /applications/{application_id}/entitlements/{entitlement_id}/consume` | missing |
| list_guild_application_commands | `GET /applications/{application_id}/guilds/{guild_id}/commands` | done |
| bulk_set_guild_application_commands | `PUT /applications/{application_id}/guilds/{guild_id}/commands` | done |
| create_guild_application_command | `POST /applications/{application_id}/guilds/{guild_id}/commands` | done |
| list_guild_application_command_permissions | `GET /applications/{application_id}/guilds/{guild_id}/commands/permissions` | partly: always empty |
| get_guild_application_command | `GET /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| update_guild_application_command | `PATCH /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| delete_guild_application_command | `DELETE /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| get_guild_application_command_permissions | `GET /applications/{application_id}/guilds/{guild_id}/commands/{command_id}/permissions` | partly: always unknown |
| set_guild_application_command_permissions | `PUT /applications/{application_id}/guilds/{guild_id}/commands/{command_id}/permissions` | missing |
| get_application_role_connections_metadata | `GET /applications/{application_id}/role-connections/metadata` | missing |
| update_application_role_connections_metadata | `PUT /applications/{application_id}/role-connections/metadata` | missing |
| get_channel | `GET /channels/{channel_id}` | done |
| update_channel | `PATCH /channels/{channel_id}` | missing |
| delete_channel | `DELETE /channels/{channel_id}` | missing |
| follow_channel | `POST /channels/{channel_id}/followers` | missing |
| list_channel_invites | `GET /channels/{channel_id}/invites` | missing |
| create_channel_invite | `POST /channels/{channel_id}/invites` | missing |
| list_messages | `GET /channels/{channel_id}/messages` | done |
| create_message | `POST /channels/{channel_id}/messages` | partly: no stickers; polls of 2 to 4 answers and one vote each |
| bulk_delete_messages | `POST /channels/{channel_id}/messages/bulk-delete` | done |
| list_pins | `GET /channels/{channel_id}/messages/pins` | done |
| create_pin | `PUT /channels/{channel_id}/messages/pins/{message_id}` | done |
| delete_pin | `DELETE /channels/{channel_id}/messages/pins/{message_id}` | done |
| get_message | `GET /channels/{channel_id}/messages/{message_id}` | done |
| update_message | `PATCH /channels/{channel_id}/messages/{message_id}` | done |
| delete_message | `DELETE /channels/{channel_id}/messages/{message_id}` | done |
| crosspost_message | `POST /channels/{channel_id}/messages/{message_id}/crosspost` | partly: no announcement channels, so always refused |
| delete_all_message_reactions | `DELETE /channels/{channel_id}/messages/{message_id}/reactions` | missing |
| list_message_reactions_by_emoji | `GET /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | done |
| delete_all_message_reactions_by_emoji | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | missing |
| add_my_message_reaction | `PUT /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_my_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_user_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/{user_id}` | missing |
| create_thread_from_message | `POST /channels/{channel_id}/messages/{message_id}/threads` | missing |
| get_channel_member_permissions | `GET /channels/{channel_id}/permissions/member/{user_id}` | missing |
| get_channel_role_permissions | `GET /channels/{channel_id}/permissions/role/{role_id}` | missing |
| set_channel_permission_overwrite | `PUT /channels/{channel_id}/permissions/{overwrite_id}` | missing |
| delete_channel_permission_overwrite | `DELETE /channels/{channel_id}/permissions/{overwrite_id}` | missing |
| deprecated_list_pins | `GET /channels/{channel_id}/pins` | done |
| deprecated_create_pin | `PUT /channels/{channel_id}/pins/{message_id}` | done |
| deprecated_delete_pin | `DELETE /channels/{channel_id}/pins/{message_id}` | done |
| get_answer_voters | `GET /channels/{channel_id}/polls/{message_id}/answers/{answer_id}` | partly: always refused, votes are secret |
| poll_expire | `POST /channels/{channel_id}/polls/{message_id}/expire` | done |
| add_group_dm_user | `PUT /channels/{channel_id}/recipients/{user_id}` | missing |
| delete_group_dm_user | `DELETE /channels/{channel_id}/recipients/{user_id}` | missing |
| send_soundboard_sound | `POST /channels/{channel_id}/send-soundboard-sound` | partly: only a bot in the call |
| list_thread_members | `GET /channels/{channel_id}/thread-members` | missing |
| join_thread | `PUT /channels/{channel_id}/thread-members/@me` | missing |
| leave_thread | `DELETE /channels/{channel_id}/thread-members/@me` | missing |
| get_thread_member | `GET /channels/{channel_id}/thread-members/{user_id}` | missing |
| add_thread_member | `PUT /channels/{channel_id}/thread-members/{user_id}` | missing |
| delete_thread_member | `DELETE /channels/{channel_id}/thread-members/{user_id}` | missing |
| create_thread | `POST /channels/{channel_id}/threads` | missing |
| list_private_archived_threads | `GET /channels/{channel_id}/threads/archived/private` | missing |
| list_public_archived_threads | `GET /channels/{channel_id}/threads/archived/public` | missing |
| thread_search | `GET /channels/{channel_id}/threads/search` | missing |
| trigger_typing_indicator | `POST /channels/{channel_id}/typing` | done |
| list_my_private_archived_threads | `GET /channels/{channel_id}/users/@me/threads/archived/private` | missing |
| update_voice_channel_status | `PUT /channels/{channel_id}/voice-status` | missing |
| list_channel_webhooks | `GET /channels/{channel_id}/webhooks` | done |
| create_webhook | `POST /channels/{channel_id}/webhooks` | partly: no picture |
| get_gateway | `GET /gateway` | done |
| get_bot_gateway | `GET /gateway/bot` | done |
| get_guild_template | `GET /guilds/templates/{code}` | missing |
| get_guild | `GET /guilds/{guild_id}` | done |
| update_guild | `PATCH /guilds/{guild_id}` | missing |
| list_guild_audit_log_entries | `GET /guilds/{guild_id}/audit-logs` | missing |
| list_auto_moderation_rules | `GET /guilds/{guild_id}/auto-moderation/rules` | missing |
| create_auto_moderation_rule | `POST /guilds/{guild_id}/auto-moderation/rules` | missing |
| get_auto_moderation_rule | `GET /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | missing |
| update_auto_moderation_rule | `PATCH /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | missing |
| delete_auto_moderation_rule | `DELETE /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | missing |
| list_guild_bans | `GET /guilds/{guild_id}/bans` | done |
| get_guild_ban | `GET /guilds/{guild_id}/bans/{user_id}` | done |
| ban_user_from_guild | `PUT /guilds/{guild_id}/bans/{user_id}` | done |
| unban_user_from_guild | `DELETE /guilds/{guild_id}/bans/{user_id}` | done |
| bulk_ban_users_from_guild | `POST /guilds/{guild_id}/bulk-ban` | done |
| list_guild_channels | `GET /guilds/{guild_id}/channels` | done |
| create_guild_channel | `POST /guilds/{guild_id}/channels` | missing |
| bulk_update_guild_channels | `PATCH /guilds/{guild_id}/channels` | missing |
| list_guild_emojis | `GET /guilds/{guild_id}/emojis` | done |
| create_guild_emoji | `POST /guilds/{guild_id}/emojis` | partly: for everybody, not for roles |
| get_guild_emoji | `GET /guilds/{guild_id}/emojis/{emoji_id}` | done |
| update_guild_emoji | `PATCH /guilds/{guild_id}/emojis/{emoji_id}` | partly: the name, not the roles |
| delete_guild_emoji | `DELETE /guilds/{guild_id}/emojis/{emoji_id}` | done |
| update_guild_incident_actions | `PUT /guilds/{guild_id}/incident-actions` | missing |
| list_guild_integrations | `GET /guilds/{guild_id}/integrations` | missing |
| delete_guild_integration | `DELETE /guilds/{guild_id}/integrations/{integration_id}` | missing |
| list_guild_invites | `GET /guilds/{guild_id}/invites` | missing |
| list_guild_members | `GET /guilds/{guild_id}/members` | done |
| update_my_guild_member | `PATCH /guilds/{guild_id}/members/@me` | partly: the name, not the pictures |
| search_guild_members | `GET /guilds/{guild_id}/members/search` | done |
| get_guild_member | `GET /guilds/{guild_id}/members/{user_id}` | done |
| add_guild_member | `PUT /guilds/{guild_id}/members/{user_id}` | missing |
| update_guild_member | `PATCH /guilds/{guild_id}/members/{user_id}` | partly: no flags |
| delete_guild_member | `DELETE /guilds/{guild_id}/members/{user_id}` | done |
| add_guild_member_role | `PUT /guilds/{guild_id}/members/{user_id}/roles/{role_id}` | done |
| delete_guild_member_role | `DELETE /guilds/{guild_id}/members/{user_id}/roles/{role_id}` | done |
| guild_search | `GET /guilds/{guild_id}/messages/search` | missing |
| get_guild_new_member_welcome | `GET /guilds/{guild_id}/new-member-welcome` | missing |
| get_guilds_onboarding | `GET /guilds/{guild_id}/onboarding` | missing |
| put_guilds_onboarding | `PUT /guilds/{guild_id}/onboarding` | missing |
| get_guild_member_permissions | `GET /guilds/{guild_id}/permissions/member/{user_id}` | missing |
| get_guild_role_permissions | `GET /guilds/{guild_id}/permissions/role/{role_id}` | missing |
| get_guild_preview | `GET /guilds/{guild_id}/preview` | missing |
| preview_prune_guild | `GET /guilds/{guild_id}/prune` | partly: needs Manage Server beside Kick Members |
| prune_guild | `POST /guilds/{guild_id}/prune` | partly: needs Manage Server beside Kick Members |
| list_guild_voice_regions | `GET /guilds/{guild_id}/regions` | missing |
| get_guild_join_requests | `GET /guilds/{guild_id}/requests` | missing |
| action_guild_join_request | `PATCH /guilds/{guild_id}/requests/{request_id}` | missing |
| list_guild_roles | `GET /guilds/{guild_id}/roles` | done |
| create_guild_role | `POST /guilds/{guild_id}/roles` | partly: ten colours, no icon |
| bulk_update_guild_roles | `PATCH /guilds/{guild_id}/roles` | done |
| guild_role_member_counts | `GET /guilds/{guild_id}/roles/member-counts` | done |
| get_guild_role | `GET /guilds/{guild_id}/roles/{role_id}` | done |
| update_guild_role | `PATCH /guilds/{guild_id}/roles/{role_id}` | partly: ten colours, no icon |
| delete_guild_role | `DELETE /guilds/{guild_id}/roles/{role_id}` | done |
| list_guild_scheduled_events | `GET /guilds/{guild_id}/scheduled-events` | missing |
| create_guild_scheduled_event | `POST /guilds/{guild_id}/scheduled-events` | missing |
| get_guild_scheduled_event | `GET /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}` | missing |
| update_guild_scheduled_event | `PATCH /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}` | missing |
| delete_guild_scheduled_event | `DELETE /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}` | missing |
| create_guild_scheduled_event_exception | `POST /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/exceptions` | missing |
| update_guild_scheduled_event_exception | `PATCH /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/exceptions/{exception_id}` | missing |
| delete_guild_scheduled_event_exception | `DELETE /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/exceptions/{exception_id}` | missing |
| list_guild_scheduled_event_users | `GET /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/users` | missing |
| count_guild_scheduled_event_users | `GET /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/users/counts` | missing |
| list_guild_scheduled_event_exception_users | `GET /guilds/{guild_id}/scheduled-events/{guild_scheduled_event_id}/{guild_scheduled_event_exception_id}/users` | missing |
| list_guild_soundboard_sounds | `GET /guilds/{guild_id}/soundboard-sounds` | done |
| create_guild_soundboard_sound | `POST /guilds/{guild_id}/soundboard-sounds` | partly: mp3 and wav, no volume |
| get_guild_soundboard_sound | `GET /guilds/{guild_id}/soundboard-sounds/{sound_id}` | done |
| update_guild_soundboard_sound | `PATCH /guilds/{guild_id}/soundboard-sounds/{sound_id}` | partly: no volume |
| delete_guild_soundboard_sound | `DELETE /guilds/{guild_id}/soundboard-sounds/{sound_id}` | done |
| list_guild_stickers | `GET /guilds/{guild_id}/stickers` | partly: always empty; stickers are not planned |
| create_guild_sticker | `POST /guilds/{guild_id}/stickers` | partly: always refused; stickers are not planned |
| get_guild_sticker | `GET /guilds/{guild_id}/stickers/{sticker_id}` | partly: always unknown; stickers are not planned |
| update_guild_sticker | `PATCH /guilds/{guild_id}/stickers/{sticker_id}` | partly: always unknown; stickers are not planned |
| delete_guild_sticker | `DELETE /guilds/{guild_id}/stickers/{sticker_id}` | partly: always unknown; stickers are not planned |
| list_guild_templates | `GET /guilds/{guild_id}/templates` | missing |
| create_guild_template | `POST /guilds/{guild_id}/templates` | missing |
| sync_guild_template | `PUT /guilds/{guild_id}/templates/{code}` | missing |
| update_guild_template | `PATCH /guilds/{guild_id}/templates/{code}` | missing |
| delete_guild_template | `DELETE /guilds/{guild_id}/templates/{code}` | missing |
| get_active_guild_threads | `GET /guilds/{guild_id}/threads/active` | done |
| get_guild_vanity_url | `GET /guilds/{guild_id}/vanity-url` | missing |
| get_self_voice_state | `GET /guilds/{guild_id}/voice-states/@me` | done |
| update_self_voice_state | `PATCH /guilds/{guild_id}/voice-states/@me` | partly: no stages, so always refused |
| get_voice_state | `GET /guilds/{guild_id}/voice-states/{user_id}` | done |
| update_voice_state | `PATCH /guilds/{guild_id}/voice-states/{user_id}` | partly: no stages, so always refused |
| get_guild_webhooks | `GET /guilds/{guild_id}/webhooks` | done |
| get_guild_welcome_screen | `GET /guilds/{guild_id}/welcome-screen` | missing |
| update_guild_welcome_screen | `PATCH /guilds/{guild_id}/welcome-screen` | missing |
| get_guild_widget_settings | `GET /guilds/{guild_id}/widget` | missing |
| update_guild_widget_settings | `PATCH /guilds/{guild_id}/widget` | missing |
| get_guild_widget | `GET /guilds/{guild_id}/widget.json` | missing |
| get_guild_widget_png | `GET /guilds/{guild_id}/widget.png` | missing |
| create_interaction_response | `POST /interactions/{interaction_id}/{interaction_token}/callback` | done |
| invite_resolve | `GET /invites/{code}` | missing |
| invite_revoke | `DELETE /invites/{code}` | missing |
| get_invite_target_users | `GET /invites/{code}/target-users` | missing |
| update_invite_target_users | `PUT /invites/{code}/target-users` | missing |
| bulk_add_invite_target_users | `POST /invites/{code}/target-users/bulk-add` | missing |
| bulk_remove_invite_target_users | `POST /invites/{code}/target-users/bulk-delete` | missing |
| get_invite_target_users_job_status | `GET /invites/{code}/target-users/job-status` | missing |
| add_invite_target_user | `PUT /invites/{code}/target-users/{user_id}` | missing |
| remove_invite_target_user | `DELETE /invites/{code}/target-users/{user_id}` | missing |
| create_or_join_lobby | `PUT /lobbies` | missing |
| create_lobby | `POST /lobbies` | missing |
| get_lobby | `GET /lobbies/{lobby_id}` | missing |
| edit_lobby | `PATCH /lobbies/{lobby_id}` | missing |
| delete_lobby | `DELETE /lobbies/{lobby_id}` | missing |
| edit_lobby_channel_link | `PATCH /lobbies/{lobby_id}/channel-linking` | missing |
| leave_lobby | `DELETE /lobbies/{lobby_id}/members/@me` | missing |
| create_linked_lobby_guild_invite_for_self | `POST /lobbies/{lobby_id}/members/@me/invites` | missing |
| bulk_update_lobby_members | `POST /lobbies/{lobby_id}/members/bulk` | missing |
| add_lobby_member | `PUT /lobbies/{lobby_id}/members/{user_id}` | missing |
| delete_lobby_member | `DELETE /lobbies/{lobby_id}/members/{user_id}` | missing |
| create_linked_lobby_guild_invite_for_user | `POST /lobbies/{lobby_id}/members/{user_id}/invites` | missing |
| get_lobby_messages | `GET /lobbies/{lobby_id}/messages` | missing |
| create_lobby_message | `POST /lobbies/{lobby_id}/messages` | missing |
| update_lobby_message_external_moderation_metadata | `PUT /lobbies/{lobby_id}/messages/{message_id}/moderation-metadata` | missing |
| get_my_oauth2_authorization | `GET /oauth2/@me` | missing |
| get_my_oauth2_application | `GET /oauth2/applications/@me` | done |
| get_public_keys | `GET /oauth2/keys` | missing |
| get_openid_connect_userinfo | `GET /oauth2/userinfo` | missing |
| update_user_message_external_moderation_metadata | `PUT /partner-sdk/dms/{user_id_1}/{user_id_2}/messages/{message_id}/moderation-metadata` | missing |
| partner_sdk_unmerge_provisional_account | `POST /partner-sdk/provisional-accounts/unmerge` | missing |
| bot_partner_sdk_unmerge_provisional_account | `POST /partner-sdk/provisional-accounts/unmerge/bot` | missing |
| partner_sdk_token | `POST /partner-sdk/token` | missing |
| bot_partner_sdk_token | `POST /partner-sdk/token/bot` | missing |
| get_sku_subscriptions | `GET /skus/{sku_id}/subscriptions` | missing |
| get_sku_subscription | `GET /skus/{sku_id}/subscriptions/{subscription_id}` | missing |
| get_soundboard_default_sounds | `GET /soundboard-default-sounds` | partly: always empty |
| create_stage_instance | `POST /stage-instances` | missing |
| get_stage_instance | `GET /stage-instances/{channel_id}` | missing |
| update_stage_instance | `PATCH /stage-instances/{channel_id}` | missing |
| delete_stage_instance | `DELETE /stage-instances/{channel_id}` | missing |
| list_sticker_packs | `GET /sticker-packs` | partly: always empty; stickers are not planned |
| get_sticker_pack | `GET /sticker-packs/{pack_id}` | partly: always unknown; stickers are not planned |
| get_sticker | `GET /stickers/{sticker_id}` | partly: always unknown; stickers are not planned |
| get_my_user | `GET /users/@me` | done |
| update_my_user | `PATCH /users/@me` | partly: no banner |
| create_dm | `POST /users/@me/channels` | done |
| list_my_connections | `GET /users/@me/connections` | missing |
| list_my_guilds | `GET /users/@me/guilds` | done |
| leave_guild | `DELETE /users/@me/guilds/{guild_id}` | missing |
| get_user | `GET /users/{user_id}` | done |
| list_voice_regions | `GET /voice/regions` | missing |
| get_webhook | `GET /webhooks/{webhook_id}` | done |
| update_webhook | `PATCH /webhooks/{webhook_id}` | partly: the name, not the picture or the channel |
| delete_webhook | `DELETE /webhooks/{webhook_id}` | done |
| get_webhook_by_token | `GET /webhooks/{webhook_id}/{webhook_token}` | done |
| execute_webhook | `POST /webhooks/{webhook_id}/{webhook_token}` | partly: no picture for one message, no forums |
| update_webhook_by_token | `PATCH /webhooks/{webhook_id}/{webhook_token}` | partly: the name, not the picture |
| delete_webhook_by_token | `DELETE /webhooks/{webhook_id}/{webhook_token}` | done |
| execute_github_compatible_webhook | `POST /webhooks/{webhook_id}/{webhook_token}/github` | missing |
| get_original_webhook_message | `GET /webhooks/{webhook_id}/{webhook_token}/messages/@original` | done |
| update_original_webhook_message | `PATCH /webhooks/{webhook_id}/{webhook_token}/messages/@original` | done |
| delete_original_webhook_message | `DELETE /webhooks/{webhook_id}/{webhook_token}/messages/@original` | done |
| get_webhook_message | `GET /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | done |
| update_webhook_message | `PATCH /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | done |
| delete_webhook_message | `DELETE /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | done |
| execute_slack_compatible_webhook | `POST /webhooks/{webhook_id}/{webhook_token}/slack` | missing |

## Where the answers differ on purpose

- **Who may act on whom.** Besides Discord's rule that a bot only acts below its highest role, this server wants the bot to hold every permission that the member or the role holds. A bot without Ban Members therefore cannot time out or rename somebody who has it. The answer is 50013, as for a missing permission.
- **Deleting messages with a ban** needs Ban Members, natively also for a kick that deletes.
- **Kick Members carries Manage Nicknames, Moderate Members, Mute Members and Deafen Members.** One native permission covers them all, so a bot has either all or none of them.
- **A member edit is several native changes**, made in the order roles, name, timeout. When one is refused, those before it stay.
- **Roles that belong to a bot** can be neither given nor taken (50028). A list of roles that leaves one out does not remove it.
- **Reasons** (`X-Audit-Log-Reason`) are kept for timeouts, kicks and bans. Changes of roles and names have no place for one.
- **Somebody who was kicked** comes back by signing in, without a new invite, and has lost their roles. While joins are paused they stay out. A bot that was kicked stays out until a person restores it.
- **Lifting a ban** makes the person a member again at once, so a bot gets both GUILD_BAN_REMOVE and GUILD_MEMBER_ADD.
- **Only people with an account here can be banned.** Any other id is an unknown user (10013), also in a bulk ban, where it is among those that failed.
- **Role colours** are the nearest of this server's ten. There are no icons and no gradients.
- **Role names** are unique here and at most 64 characters long. A second role of the same name gets a number.
- **A new role** has no permissions unless the bot names some; Discord copies those of the everyone role. A permission this server does not have is left out.
- **Pruning** needs Manage Server beside Kick Members, because it shows who was away for how long.
- **A server mute or deafening** also stops the camera and the screen, and a deafened person sees no shared screen, because the media server knows only "may send" and "may receive". Both hold until they are lifted, as on Discord.
- **There are no stages**, so asking for or giving the floor is always refused.
- **Webhooks a bot made** post as the bot itself, under the name the webhook or the message has. `webhook_id` and the author's name read as on Discord; the picture is always the bot's. `avatar_url` and `avatar` are taken and left out.
- **Webhooks a person made** only post text and embeds, into their own channel. Reading, changing or deleting with their token is 50013, and `thread_id` is refused.
- **A webhook stays in its channel.** A new `channel_id` is refused as a wrong value. There are no forums, so `thread_name` is 220003.
- **People see at most 64 characters of a webhook's name**, the bot reads back all it sent.
- **Changing or deleting a webhook with its token** needs the bot to still hold Manage Webhooks, which is Manage Server here.
- **WEBHOOKS_UPDATE** comes when a webhook is made, renamed, given a new address or deleted. It does not come for those that end because the person who made them was removed.
- **A webhook's message holds no message it answers.** `message_reference` is left out, since the answer would show the holder of the token somebody else's words.
- **Emoji are everybody's.** `roles` is left out, and a change with nothing but `roles` changes nothing.
- **Emoji names are written small here**, are taken once each and may not be a standard emoji's name. A bot that sends `Blob` reads back `blob`; a name that is taken is 50035 at `name`.
- **A renamed emoji** keeps its reactions. Text written before keeps the old name and shows it as text, because text holds the name here.
- **An application's emoji** are the server's emoji its bot added, so adding one needs Manage Server and shows in the server's list too. A message can only show the server's emoji.
- **`animated`** is true for a GIF. A moving WebP is served as one that stands still.
- **Polls** have 2 to 4 answers and one vote for each person. More answers and `allow_multiselect` are refused at their field, since a poll that quietly lost answers would ask something else.
- **A poll shares its message with text only.** With embeds, components, files or a forward it is refused, and a reply loses the message it answers.
- **Who voted for what is secret here**, also from bots: the list of an answer's voters is 50001, and MESSAGE_POLL_VOTE_ADD and MESSAGE_POLL_VOTE_REMOVE never come. The counts are in the message.
- **A poll is open for at most 31 days**; Discord's 32nd day is cut off. Its end is told by MESSAGE_UPDATE only when the bot ends it early, and no message with the result is posted.
- **Stickers are not planned.** slim-m has none, and custom emoji and GIFs cover what they are used for. Lists are empty, one sticker is 10060, and adding one is 30039, the answer of a server that takes no more. A message with text and a sticker is sent without the sticker; one with nothing else is 50081.
- **Sounds** are the server's soundboard clips: mp3 or wav, at most 5 seconds and 512 KB, names taken once each. `volume` is always 1, as each listener sets their own. Discord's Ogg files are refused, since iPhones do not play them.
- **Playing a sound** needs the bot in that call; from outside it is 40032. No GUILD_SOUNDBOARD event is sent and gateway opcode 31 is not answered.
- **Files of a message** are kept, added and removed by an edit as on Discord. The same bytes twice on one message are one file. A private answer cannot get another file after it was sent.
- **Hiding embeds** (flag 4) cannot be undone: the previews of links stay away, and a bot's own embeds are taken off. A bot that may manage messages hides the links of anybody's message.
- **There are no announcement channels**, so publishing a message is always 50024, as on Discord in any other channel.
