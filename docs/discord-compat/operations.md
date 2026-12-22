<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Operations of the Discord-compatible API

Every operation Discord's published description offers to a bot token, and what this server does with it.
`crates/slimm-server/tests/it_discord/coverage.rs` compares this table with the real router; run it with `--no-capture` for the new text.

73 done, 23 partly, 149 missing.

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
| list_application_emojis | `GET /applications/{application_id}/emojis` | missing |
| create_application_emoji | `POST /applications/{application_id}/emojis` | missing |
| get_application_emoji | `GET /applications/{application_id}/emojis/{emoji_id}` | missing |
| update_application_emoji | `PATCH /applications/{application_id}/emojis/{emoji_id}` | missing |
| delete_application_emoji | `DELETE /applications/{application_id}/emojis/{emoji_id}` | missing |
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
| update_channel | `PATCH /channels/{channel_id}` | partly: no bitrate, region or tags |
| delete_channel | `DELETE /channels/{channel_id}` | done |
| follow_channel | `POST /channels/{channel_id}/followers` | missing |
| list_channel_invites | `GET /channels/{channel_id}/invites` | missing |
| create_channel_invite | `POST /channels/{channel_id}/invites` | missing |
| list_messages | `GET /channels/{channel_id}/messages` | done |
| create_message | `POST /channels/{channel_id}/messages` | partly: no polls or stickers |
| bulk_delete_messages | `POST /channels/{channel_id}/messages/bulk-delete` | done |
| list_pins | `GET /channels/{channel_id}/messages/pins` | done |
| create_pin | `PUT /channels/{channel_id}/messages/pins/{message_id}` | done |
| delete_pin | `DELETE /channels/{channel_id}/messages/pins/{message_id}` | done |
| get_message | `GET /channels/{channel_id}/messages/{message_id}` | done |
| update_message | `PATCH /channels/{channel_id}/messages/{message_id}` | partly: files stay as they were sent |
| delete_message | `DELETE /channels/{channel_id}/messages/{message_id}` | done |
| crosspost_message | `POST /channels/{channel_id}/messages/{message_id}/crosspost` | missing |
| delete_all_message_reactions | `DELETE /channels/{channel_id}/messages/{message_id}/reactions` | missing |
| list_message_reactions_by_emoji | `GET /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | done |
| delete_all_message_reactions_by_emoji | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | missing |
| add_my_message_reaction | `PUT /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_my_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_user_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/{user_id}` | missing |
| create_thread_from_message | `POST /channels/{channel_id}/messages/{message_id}/threads` | done |
| get_channel_member_permissions | `GET /channels/{channel_id}/permissions/member/{user_id}` | missing |
| get_channel_role_permissions | `GET /channels/{channel_id}/permissions/role/{role_id}` | missing |
| set_channel_permission_overwrite | `PUT /channels/{channel_id}/permissions/{overwrite_id}` | done |
| delete_channel_permission_overwrite | `DELETE /channels/{channel_id}/permissions/{overwrite_id}` | done |
| deprecated_list_pins | `GET /channels/{channel_id}/pins` | done |
| deprecated_create_pin | `PUT /channels/{channel_id}/pins/{message_id}` | done |
| deprecated_delete_pin | `DELETE /channels/{channel_id}/pins/{message_id}` | done |
| get_answer_voters | `GET /channels/{channel_id}/polls/{message_id}/answers/{answer_id}` | missing |
| poll_expire | `POST /channels/{channel_id}/polls/{message_id}/expire` | missing |
| add_group_dm_user | `PUT /channels/{channel_id}/recipients/{user_id}` | missing |
| delete_group_dm_user | `DELETE /channels/{channel_id}/recipients/{user_id}` | missing |
| send_soundboard_sound | `POST /channels/{channel_id}/send-soundboard-sound` | missing |
| list_thread_members | `GET /channels/{channel_id}/thread-members` | done |
| join_thread | `PUT /channels/{channel_id}/thread-members/@me` | done |
| leave_thread | `DELETE /channels/{channel_id}/thread-members/@me` | done |
| get_thread_member | `GET /channels/{channel_id}/thread-members/{user_id}` | done |
| add_thread_member | `PUT /channels/{channel_id}/thread-members/{user_id}` | done |
| delete_thread_member | `DELETE /channels/{channel_id}/thread-members/{user_id}` | done |
| create_thread | `POST /channels/{channel_id}/threads` | partly: no tags; private ones are channels |
| list_private_archived_threads | `GET /channels/{channel_id}/threads/archived/private` | done |
| list_public_archived_threads | `GET /channels/{channel_id}/threads/archived/public` | done |
| thread_search | `GET /channels/{channel_id}/threads/search` | missing |
| trigger_typing_indicator | `POST /channels/{channel_id}/typing` | done |
| list_my_private_archived_threads | `GET /channels/{channel_id}/users/@me/threads/archived/private` | done |
| update_voice_channel_status | `PUT /channels/{channel_id}/voice-status` | missing |
| list_channel_webhooks | `GET /channels/{channel_id}/webhooks` | missing |
| create_webhook | `POST /channels/{channel_id}/webhooks` | missing |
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
| create_guild_channel | `POST /guilds/{guild_id}/channels` | partly: text, voice, category and forum, no bitrate or tags |
| bulk_update_guild_channels | `PATCH /guilds/{guild_id}/channels` | done |
| list_guild_emojis | `GET /guilds/{guild_id}/emojis` | done |
| create_guild_emoji | `POST /guilds/{guild_id}/emojis` | missing |
| get_guild_emoji | `GET /guilds/{guild_id}/emojis/{emoji_id}` | done |
| update_guild_emoji | `PATCH /guilds/{guild_id}/emojis/{emoji_id}` | missing |
| delete_guild_emoji | `DELETE /guilds/{guild_id}/emojis/{emoji_id}` | missing |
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
| list_guild_soundboard_sounds | `GET /guilds/{guild_id}/soundboard-sounds` | missing |
| create_guild_soundboard_sound | `POST /guilds/{guild_id}/soundboard-sounds` | missing |
| get_guild_soundboard_sound | `GET /guilds/{guild_id}/soundboard-sounds/{sound_id}` | missing |
| update_guild_soundboard_sound | `PATCH /guilds/{guild_id}/soundboard-sounds/{sound_id}` | missing |
| delete_guild_soundboard_sound | `DELETE /guilds/{guild_id}/soundboard-sounds/{sound_id}` | missing |
| list_guild_stickers | `GET /guilds/{guild_id}/stickers` | missing |
| create_guild_sticker | `POST /guilds/{guild_id}/stickers` | missing |
| get_guild_sticker | `GET /guilds/{guild_id}/stickers/{sticker_id}` | missing |
| update_guild_sticker | `PATCH /guilds/{guild_id}/stickers/{sticker_id}` | missing |
| delete_guild_sticker | `DELETE /guilds/{guild_id}/stickers/{sticker_id}` | missing |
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
| get_guild_webhooks | `GET /guilds/{guild_id}/webhooks` | missing |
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
| get_soundboard_default_sounds | `GET /soundboard-default-sounds` | missing |
| create_stage_instance | `POST /stage-instances` | missing |
| get_stage_instance | `GET /stage-instances/{channel_id}` | missing |
| update_stage_instance | `PATCH /stage-instances/{channel_id}` | missing |
| delete_stage_instance | `DELETE /stage-instances/{channel_id}` | missing |
| list_sticker_packs | `GET /sticker-packs` | missing |
| get_sticker_pack | `GET /sticker-packs/{pack_id}` | missing |
| get_sticker | `GET /stickers/{sticker_id}` | missing |
| get_my_user | `GET /users/@me` | done |
| update_my_user | `PATCH /users/@me` | partly: no banner |
| create_dm | `POST /users/@me/channels` | done |
| list_my_connections | `GET /users/@me/connections` | missing |
| list_my_guilds | `GET /users/@me/guilds` | done |
| leave_guild | `DELETE /users/@me/guilds/{guild_id}` | missing |
| get_user | `GET /users/{user_id}` | done |
| list_voice_regions | `GET /voice/regions` | missing |
| get_webhook | `GET /webhooks/{webhook_id}` | missing |
| update_webhook | `PATCH /webhooks/{webhook_id}` | missing |
| delete_webhook | `DELETE /webhooks/{webhook_id}` | missing |
| get_webhook_by_token | `GET /webhooks/{webhook_id}/{webhook_token}` | missing |
| execute_webhook | `POST /webhooks/{webhook_id}/{webhook_token}` | partly: for the token of an interaction |
| update_webhook_by_token | `PATCH /webhooks/{webhook_id}/{webhook_token}` | missing |
| delete_webhook_by_token | `DELETE /webhooks/{webhook_id}/{webhook_token}` | missing |
| execute_github_compatible_webhook | `POST /webhooks/{webhook_id}/{webhook_token}/github` | missing |
| get_original_webhook_message | `GET /webhooks/{webhook_id}/{webhook_token}/messages/@original` | partly: for the token of an interaction |
| update_original_webhook_message | `PATCH /webhooks/{webhook_id}/{webhook_token}/messages/@original` | partly: files stay as they were sent |
| delete_original_webhook_message | `DELETE /webhooks/{webhook_id}/{webhook_token}/messages/@original` | partly: for the token of an interaction |
| get_webhook_message | `GET /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | partly: for the token of an interaction |
| update_webhook_message | `PATCH /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | partly: files stay as they were sent |
| delete_webhook_message | `DELETE /webhooks/{webhook_id}/{webhook_token}/messages/{message_id}` | partly: for the token of an interaction |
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
- **Channel names** are at most 64 characters long, and a longer one is cut. Text channels are named as there, in small letters with dashes.
- **A topic** is one line of 256 characters here. Bots read back what they sent, up to Discord's 1024 characters and with its line breaks, until a person changes the topic.
- **The age mark** (`nsfw`) is kept for bots and does nothing else, because this server has no such mark.
- **Bitrate, region, video quality, tags and the default archive time** are taken and left out. The answer shows what holds.
- **Announcement channels, stages and directories** do not exist, so making one is an invalid `type`, as on a server that is no community. A forum is a text channel that bots see as a forum; every post is a message with a thread.
- **Overwrites.** What is allowed and denied at once is allowed, as there. Two things differ in how they add up: when one of a person's roles allows something in a channel and another denies it, the denial wins here and the permission wins there. And several of Discord's permissions are one here, so allowing or denying one of them shows the others with it (for example Send Messages with Embed Links and Attach Files).
- **Whom an overwrite may be about.** In a channel that exists, a bot writes overwrites only for roles and people below its highest role (50013); Discord has no such rule. A new channel may name anybody, the owner included, so a ticket opened for an administrator works. One that is sent back unchanged is never refused.
- **A bot's overwrite for itself** gives it the view and what everybody has. The rest it holds by its roles already, and natively nobody may turn that into something that outlasts the role.
- **Making a channel with overwrites** needs Manage Roles beside Manage Channels. Without overwrites it takes over those of its category, as there.
- **Places.** Text and voice channels share one order in a category here. A bot that numbers them apart, as the libraries do, moves each kind within the places of its kind.
- **The last channel** cannot be deleted (50074).
- **An empty category** is shown to a bot that manages channels, as to a person who does. Others see a category once they see a channel in it.
- **Threads hang off a message**, as people know them here. One that a bot starts without a message posts its name first and hangs off that. In a forum the title stands above the text of the first message; bots read back the text they sent.
- **A thread's name** is shown to bots only, for people see the message. A thread that a person started is called "Thread".
- **A private thread is a channel of its own** beside the one it belongs to, which only the people in it see. Making one therefore needs Manage Channels and Manage Roles. Somebody who is let in but does not see the channel it belongs to is shown a text channel. Administrators see it without being in it, and it stays when the channel it belongs to is deleted. Its messages are not counted.
- **Who may be added to a thread.** To a public one everybody who sees its channel. To a private one, as with overwrites, only people below the bot's highest role (50013), or somebody who sees it anyway.
- **Threads are never put away by themselves.** The time for it is kept and shown, and a bot may put one away, which only bots notice. A new message takes it out again.
- **Manage Threads is Manage Channels**, so whoever holds one holds the other. A locked thread takes messages only from those.
- **Slow mode** exists in private threads. A public thread has that of its channel, and asking for its own is left out.
- **Whoever writes in a thread is in it**, but THREAD_MEMBERS_UPDATE is sent only when somebody is added, joins, leaves or is taken out by the calls for it.
- **A thread whose first message is deleted** is no longer shown to bots.
- **An announcement thread** cannot be made (50024), because there are no announcement channels.
