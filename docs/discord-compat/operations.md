<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# Operations of the Discord-compatible API

Every operation Discord's published description offers to a bot token, and what this server does with it.
`crates/slimm-server/tests/it_discord/coverage.rs` compares this table with the real router; run it with `--no-capture` for the new text.

110 done, 33 partly, 19 missing, 83 not planned.

| Operation | Address | State |
| --- | --- | --- |
| get_my_application | `GET /applications/@me` | done |
| update_my_application | `PATCH /applications/@me` | partly: the description, shown as what the bot says about itself |
| get_application | `GET /applications/{application_id}` | done |
| update_application | `PATCH /applications/{application_id}` | partly: the bot's own, and its description only |
| applications_get_activity_instance | `GET /applications/{application_id}/activity-instances/{instance_id}` | not planned: web apps instead; 403, code 0: slim-m has web apps instead of activities. |
| upload_application_attachment | `POST /applications/{application_id}/attachment` | not planned: web apps instead; 403, code 0: slim-m has web apps instead of activities. |
| list_application_commands | `GET /applications/{application_id}/commands` | done |
| bulk_set_application_commands | `PUT /applications/{application_id}/commands` | done |
| create_application_command | `POST /applications/{application_id}/commands` | done |
| get_application_command | `GET /applications/{application_id}/commands/{command_id}` | done |
| update_application_command | `PATCH /applications/{application_id}/commands/{command_id}` | done |
| delete_application_command | `DELETE /applications/{application_id}/commands/{command_id}` | done |
| list_application_emojis | `GET /applications/{application_id}/emojis` | done |
| create_application_emoji | `POST /applications/{application_id}/emojis` | partly: 300 for a bot, not 2000; a moving picture up to 1024 pixels wide |
| get_application_emoji | `GET /applications/{application_id}/emojis/{emoji_id}` | done |
| update_application_emoji | `PATCH /applications/{application_id}/emojis/{emoji_id}` | done |
| delete_application_emoji | `DELETE /applications/{application_id}/emojis/{emoji_id}` | done |
| get_entitlements | `GET /applications/{application_id}/entitlements` | not planned: no shop; an empty list |
| create_entitlement | `POST /applications/{application_id}/entitlements` | not planned: no shop; 403, code 0: slim-m has no shop. |
| get_entitlement | `GET /applications/{application_id}/entitlements/{entitlement_id}` | not planned: no shop; 404, code 10029: Unknown Entitlement |
| delete_entitlement | `DELETE /applications/{application_id}/entitlements/{entitlement_id}` | not planned: no shop; 404, code 10029: Unknown Entitlement |
| consume_entitlement | `POST /applications/{application_id}/entitlements/{entitlement_id}/consume` | not planned: no shop; 404, code 10029: Unknown Entitlement |
| list_guild_application_commands | `GET /applications/{application_id}/guilds/{guild_id}/commands` | done |
| bulk_set_guild_application_commands | `PUT /applications/{application_id}/guilds/{guild_id}/commands` | done |
| create_guild_application_command | `POST /applications/{application_id}/guilds/{guild_id}/commands` | done |
| list_guild_application_command_permissions | `GET /applications/{application_id}/guilds/{guild_id}/commands/permissions` | partly: always empty |
| get_guild_application_command | `GET /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| update_guild_application_command | `PATCH /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| delete_guild_application_command | `DELETE /applications/{application_id}/guilds/{guild_id}/commands/{command_id}` | done |
| get_guild_application_command_permissions | `GET /applications/{application_id}/guilds/{guild_id}/commands/{command_id}/permissions` | partly: always unknown |
| set_guild_application_command_permissions | `PUT /applications/{application_id}/guilds/{guild_id}/commands/{command_id}/permissions` | missing |
| get_application_role_connections_metadata | `GET /applications/{application_id}/role-connections/metadata` | not planned: roles do not hang on Discord accounts; an empty list |
| update_application_role_connections_metadata | `PUT /applications/{application_id}/role-connections/metadata` | not planned: roles do not hang on Discord accounts; 403, code 0: slim-m has no linked roles. |
| get_channel | `GET /channels/{channel_id}` | done |
| update_channel | `PATCH /channels/{channel_id}` | partly: no bitrate, region or tags |
| delete_channel | `DELETE /channels/{channel_id}` | done |
| follow_channel | `POST /channels/{channel_id}/followers` | not planned: no announcement channels; 400, code 50024: Cannot execute action on this channel type |
| list_channel_invites | `GET /channels/{channel_id}/invites` | partly: needs Create Invite and Manage Roles |
| create_channel_invite | `POST /channels/{channel_id}/invites` | partly: no temporary members, no target |
| list_messages | `GET /channels/{channel_id}/messages` | done |
| create_message | `POST /channels/{channel_id}/messages` | partly: no stickers; polls of 2 to 10 answers |
| bulk_delete_messages | `POST /channels/{channel_id}/messages/bulk-delete` | done |
| list_pins | `GET /channels/{channel_id}/messages/pins` | done |
| create_pin | `PUT /channels/{channel_id}/messages/pins/{message_id}` | done |
| delete_pin | `DELETE /channels/{channel_id}/messages/pins/{message_id}` | done |
| get_message | `GET /channels/{channel_id}/messages/{message_id}` | done |
| update_message | `PATCH /channels/{channel_id}/messages/{message_id}` | done |
| delete_message | `DELETE /channels/{channel_id}/messages/{message_id}` | done |
| crosspost_message | `POST /channels/{channel_id}/messages/{message_id}/crosspost` | not planned: no announcement channels; 400, code 50024: Cannot execute action on this channel type |
| delete_all_message_reactions | `DELETE /channels/{channel_id}/messages/{message_id}/reactions` | done |
| list_message_reactions_by_emoji | `GET /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | done |
| delete_all_message_reactions_by_emoji | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}` | done |
| add_my_message_reaction | `PUT /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_my_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/@me` | done |
| delete_user_message_reaction | `DELETE /channels/{channel_id}/messages/{message_id}/reactions/{emoji_name}/{user_id}` | done |
| create_thread_from_message | `POST /channels/{channel_id}/messages/{message_id}/threads` | done |
| get_channel_member_permissions | `GET /channels/{channel_id}/permissions/member/{user_id}` | done |
| get_channel_role_permissions | `GET /channels/{channel_id}/permissions/role/{role_id}` | done |
| set_channel_permission_overwrite | `PUT /channels/{channel_id}/permissions/{overwrite_id}` | done |
| delete_channel_permission_overwrite | `DELETE /channels/{channel_id}/permissions/{overwrite_id}` | done |
| deprecated_list_pins | `GET /channels/{channel_id}/pins` | done |
| deprecated_create_pin | `PUT /channels/{channel_id}/pins/{message_id}` | done |
| deprecated_delete_pin | `DELETE /channels/{channel_id}/pins/{message_id}` | done |
| get_answer_voters | `GET /channels/{channel_id}/polls/{message_id}/answers/{answer_id}` | partly: always refused, votes are secret |
| poll_expire | `POST /channels/{channel_id}/polls/{message_id}/expire` | done |
| add_group_dm_user | `PUT /channels/{channel_id}/recipients/{user_id}` | not planned: group conversations are their members'; 403, code 0: People keep their own group conversations. |
| delete_group_dm_user | `DELETE /channels/{channel_id}/recipients/{user_id}` | not planned: group conversations are their members'; 403, code 0: People keep their own group conversations. |
| send_soundboard_sound | `POST /channels/{channel_id}/send-soundboard-sound` | partly: only a bot in the call |
| list_thread_members | `GET /channels/{channel_id}/thread-members` | done |
| join_thread | `PUT /channels/{channel_id}/thread-members/@me` | done |
| leave_thread | `DELETE /channels/{channel_id}/thread-members/@me` | done |
| get_thread_member | `GET /channels/{channel_id}/thread-members/{user_id}` | done |
| add_thread_member | `PUT /channels/{channel_id}/thread-members/{user_id}` | done |
| delete_thread_member | `DELETE /channels/{channel_id}/thread-members/{user_id}` | done |
| create_thread | `POST /channels/{channel_id}/threads` | partly: no tags |
| list_private_archived_threads | `GET /channels/{channel_id}/threads/archived/private` | done |
| list_public_archived_threads | `GET /channels/{channel_id}/threads/archived/public` | done |
| thread_search | `GET /channels/{channel_id}/threads/search` | missing |
| trigger_typing_indicator | `POST /channels/{channel_id}/typing` | done |
| list_my_private_archived_threads | `GET /channels/{channel_id}/users/@me/threads/archived/private` | done |
| update_voice_channel_status | `PUT /channels/{channel_id}/voice-status` | partly: is the channel's topic, needs Manage Channels |
| list_channel_webhooks | `GET /channels/{channel_id}/webhooks` | done |
| create_webhook | `POST /channels/{channel_id}/webhooks` | done |
| get_gateway | `GET /gateway` | done |
| get_bot_gateway | `GET /gateway/bot` | done |
| get_guild_template | `GET /guilds/templates/{code}` | not planned: one deployment is one server; 404, code 10057: Unknown guild template |
| get_guild | `GET /guilds/{guild_id}` | done |
| update_guild | `PATCH /guilds/{guild_id}` | partly: name, description, icon, banner, welcome channel, quiet room |
| list_guild_audit_log_entries | `GET /guilds/{guild_id}/audit-logs` | partly: changes to the server need Manage Server too, and say what changed but not from what |
| list_auto_moderation_rules | `GET /guilds/{guild_id}/auto-moderation/rules` | not planned: nothing scans messages by itself; an empty list |
| create_auto_moderation_rule | `POST /guilds/{guild_id}/auto-moderation/rules` | not planned: nothing scans messages by itself; 403, code 0: slim-m does not scan messages; a bot can, with the MESSAGE_CONTENT intent. |
| get_auto_moderation_rule | `GET /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | not planned: nothing scans messages by itself; 403, code 0: slim-m does not scan messages; a bot can, with the MESSAGE_CONTENT intent. |
| update_auto_moderation_rule | `PATCH /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | not planned: nothing scans messages by itself; 403, code 0: slim-m does not scan messages; a bot can, with the MESSAGE_CONTENT intent. |
| delete_auto_moderation_rule | `DELETE /guilds/{guild_id}/auto-moderation/rules/{rule_id}` | not planned: nothing scans messages by itself; 403, code 0: slim-m does not scan messages; a bot can, with the MESSAGE_CONTENT intent. |
| list_guild_bans | `GET /guilds/{guild_id}/bans` | done |
| get_guild_ban | `GET /guilds/{guild_id}/bans/{user_id}` | done |
| ban_user_from_guild | `PUT /guilds/{guild_id}/bans/{user_id}` | done |
| unban_user_from_guild | `DELETE /guilds/{guild_id}/bans/{user_id}` | done |
| bulk_ban_users_from_guild | `POST /guilds/{guild_id}/bulk-ban` | done |
| list_guild_channels | `GET /guilds/{guild_id}/channels` | done |
| create_guild_channel | `POST /guilds/{guild_id}/channels` | partly: text, voice, category and forum, no bitrate or tags |
| bulk_update_guild_channels | `PATCH /guilds/{guild_id}/channels` | done |
| list_guild_emojis | `GET /guilds/{guild_id}/emojis` | done |
| create_guild_emoji | `POST /guilds/{guild_id}/emojis` | partly: for everybody, not for roles |
| get_guild_emoji | `GET /guilds/{guild_id}/emojis/{emoji_id}` | done |
| update_guild_emoji | `PATCH /guilds/{guild_id}/emojis/{emoji_id}` | partly: the name, not the roles |
| delete_guild_emoji | `DELETE /guilds/{guild_id}/emojis/{emoji_id}` | done |
| update_guild_incident_actions | `PUT /guilds/{guild_id}/incident-actions` | not planned: part of Discord's raid alerts; 403, code 0: slim-m has no raid actions. |
| list_guild_integrations | `GET /guilds/{guild_id}/integrations` | missing |
| delete_guild_integration | `DELETE /guilds/{guild_id}/integrations/{integration_id}` | missing |
| list_guild_invites | `GET /guilds/{guild_id}/invites` | partly: needs Create Invite and Manage Roles |
| list_guild_members | `GET /guilds/{guild_id}/members` | done |
| update_my_guild_member | `PATCH /guilds/{guild_id}/members/@me` | partly: the name, not the pictures |
| search_guild_members | `GET /guilds/{guild_id}/members/search` | done |
| get_guild_member | `GET /guilds/{guild_id}/members/{user_id}` | done |
| add_guild_member | `PUT /guilds/{guild_id}/members/{user_id}` | missing |
| update_guild_member | `PATCH /guilds/{guild_id}/members/{user_id}` | partly: no flags; only the owner changes the owner's own roles, so a role menu gives them none |
| delete_guild_member | `DELETE /guilds/{guild_id}/members/{user_id}` | done |
| add_guild_member_role | `PUT /guilds/{guild_id}/members/{user_id}/roles/{role_id}` | partly: not to the owner, whose roles only they change |
| delete_guild_member_role | `DELETE /guilds/{guild_id}/members/{user_id}/roles/{role_id}` | partly: not from the owner, whose roles only they change |
| guild_search | `GET /guilds/{guild_id}/messages/search` | missing |
| get_guild_new_member_welcome | `GET /guilds/{guild_id}/new-member-welcome` | not planned: no welcome screen; 404, code 10069: Unknown Guild Welcome Screen |
| get_guilds_onboarding | `GET /guilds/{guild_id}/onboarding` | not planned: no welcome screen; `{"default_channel_ids":[],"enabled":false,"guild_id":"...","mode":0,"prompts":[]}` |
| put_guilds_onboarding | `PUT /guilds/{guild_id}/onboarding` | not planned: no welcome screen; 403, code 0: slim-m has no welcome screen or onboarding. |
| get_guild_member_permissions | `GET /guilds/{guild_id}/permissions/member/{user_id}` | done |
| get_guild_role_permissions | `GET /guilds/{guild_id}/permissions/role/{role_id}` | done |
| get_guild_preview | `GET /guilds/{guild_id}/preview` | done |
| preview_prune_guild | `GET /guilds/{guild_id}/prune` | partly: needs Manage Server beside Kick Members |
| prune_guild | `POST /guilds/{guild_id}/prune` | partly: needs Manage Server beside Kick Members |
| list_guild_voice_regions | `GET /guilds/{guild_id}/regions` | done |
| get_guild_join_requests | `GET /guilds/{guild_id}/requests` | not planned: people decide who is let in; 403, code 0: People decide who is let in. |
| action_guild_join_request | `PATCH /guilds/{guild_id}/requests/{request_id}` | not planned: people decide who is let in; 403, code 0: People decide who is let in. |
| list_guild_roles | `GET /guilds/{guild_id}/roles` | done |
| create_guild_role | `POST /guilds/{guild_id}/roles` | partly: no icon, no gradient |
| bulk_update_guild_roles | `PATCH /guilds/{guild_id}/roles` | done |
| guild_role_member_counts | `GET /guilds/{guild_id}/roles/member-counts` | done |
| get_guild_role | `GET /guilds/{guild_id}/roles/{role_id}` | done |
| update_guild_role | `PATCH /guilds/{guild_id}/roles/{role_id}` | partly: no icon, no gradient |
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
| list_guild_stickers | `GET /guilds/{guild_id}/stickers` | not planned: custom emoji and GIFs do the same; an empty list |
| create_guild_sticker | `POST /guilds/{guild_id}/stickers` | not planned: custom emoji and GIFs do the same; 403, code 0: slim-m has no stickers. |
| get_guild_sticker | `GET /guilds/{guild_id}/stickers/{sticker_id}` | not planned: custom emoji and GIFs do the same; 404, code 10060: Unknown Sticker |
| update_guild_sticker | `PATCH /guilds/{guild_id}/stickers/{sticker_id}` | not planned: custom emoji and GIFs do the same; 404, code 10060: Unknown Sticker |
| delete_guild_sticker | `DELETE /guilds/{guild_id}/stickers/{sticker_id}` | not planned: custom emoji and GIFs do the same; 404, code 10060: Unknown Sticker |
| list_guild_templates | `GET /guilds/{guild_id}/templates` | not planned: one deployment is one server; an empty list |
| create_guild_template | `POST /guilds/{guild_id}/templates` | not planned: one deployment is one server; 403, code 0: slim-m has no server templates. |
| sync_guild_template | `PUT /guilds/{guild_id}/templates/{code}` | not planned: one deployment is one server; 404, code 10057: Unknown guild template |
| update_guild_template | `PATCH /guilds/{guild_id}/templates/{code}` | not planned: one deployment is one server; 404, code 10057: Unknown guild template |
| delete_guild_template | `DELETE /guilds/{guild_id}/templates/{code}` | not planned: one deployment is one server; 404, code 10057: Unknown guild template |
| get_active_guild_threads | `GET /guilds/{guild_id}/threads/active` | done |
| get_guild_vanity_url | `GET /guilds/{guild_id}/vanity-url` | not planned: the server has an address of its own; `{"code":null,"uses":0}` |
| get_self_voice_state | `GET /guilds/{guild_id}/voice-states/@me` | done |
| update_self_voice_state | `PATCH /guilds/{guild_id}/voice-states/@me` | partly: no stages, so always refused |
| get_voice_state | `GET /guilds/{guild_id}/voice-states/{user_id}` | done |
| update_voice_state | `PATCH /guilds/{guild_id}/voice-states/{user_id}` | partly: no stages, so always refused |
| get_guild_webhooks | `GET /guilds/{guild_id}/webhooks` | done |
| get_guild_welcome_screen | `GET /guilds/{guild_id}/welcome-screen` | not planned: no welcome screen; 404, code 10069: Unknown Guild Welcome Screen |
| update_guild_welcome_screen | `PATCH /guilds/{guild_id}/welcome-screen` | not planned: no welcome screen; 403, code 0: slim-m has no welcome screen or onboarding. |
| get_guild_widget_settings | `GET /guilds/{guild_id}/widget` | not planned: no widget for other websites; `{"channel_id":null,"enabled":false}` |
| update_guild_widget_settings | `PATCH /guilds/{guild_id}/widget` | not planned: no widget for other websites; 403, code 0: slim-m has no server widget. |
| get_guild_widget | `GET /guilds/{guild_id}/widget.json` | not planned: no widget for other websites; 403, code 50004: Widget Disabled |
| get_guild_widget_png | `GET /guilds/{guild_id}/widget.png` | not planned: no widget for other websites; 403, code 50004: Widget Disabled |
| create_interaction_response | `POST /interactions/{interaction_id}/{interaction_token}/callback` | done |
| invite_resolve | `GET /invites/{code}` | done |
| invite_revoke | `DELETE /invites/{code}` | done |
| get_invite_target_users | `GET /invites/{code}/target-users` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| update_invite_target_users | `PUT /invites/{code}/target-users` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| bulk_add_invite_target_users | `POST /invites/{code}/target-users/bulk-add` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| bulk_remove_invite_target_users | `POST /invites/{code}/target-users/bulk-delete` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| get_invite_target_users_job_status | `GET /invites/{code}/target-users/job-status` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| add_invite_target_user | `PUT /invites/{code}/target-users/{user_id}` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| remove_invite_target_user | `DELETE /invites/{code}/target-users/{user_id}` | not planned: whoever has the code may use it; 403, code 0: An invite here is for whoever has its code. |
| create_or_join_lobby | `PUT /lobbies` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| create_lobby | `POST /lobbies` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| get_lobby | `GET /lobbies/{lobby_id}` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| edit_lobby | `PATCH /lobbies/{lobby_id}` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| delete_lobby | `DELETE /lobbies/{lobby_id}` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| edit_lobby_channel_link | `PATCH /lobbies/{lobby_id}/channel-linking` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| leave_lobby | `DELETE /lobbies/{lobby_id}/members/@me` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| create_linked_lobby_guild_invite_for_self | `POST /lobbies/{lobby_id}/members/@me/invites` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| bulk_update_lobby_members | `POST /lobbies/{lobby_id}/members/bulk` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| add_lobby_member | `PUT /lobbies/{lobby_id}/members/{user_id}` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| delete_lobby_member | `DELETE /lobbies/{lobby_id}/members/{user_id}` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| create_linked_lobby_guild_invite_for_user | `POST /lobbies/{lobby_id}/members/{user_id}/invites` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| get_lobby_messages | `GET /lobbies/{lobby_id}/messages` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| create_lobby_message | `POST /lobbies/{lobby_id}/messages` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| update_lobby_message_external_moderation_metadata | `PUT /lobbies/{lobby_id}/messages/{message_id}/moderation-metadata` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| get_my_oauth2_authorization | `GET /oauth2/@me` | not planned: nobody signs in through Discord; 403, code 0: Nobody signs in to slim-m through Discord. |
| get_my_oauth2_application | `GET /oauth2/applications/@me` | done |
| get_public_keys | `GET /oauth2/keys` | not planned: nobody signs in through Discord; `{"keys":[]}` |
| get_openid_connect_userinfo | `GET /oauth2/userinfo` | not planned: nobody signs in through Discord; 403, code 0: Nobody signs in to slim-m through Discord. |
| update_user_message_external_moderation_metadata | `PUT /partner-sdk/dms/{user_id_1}/{user_id_2}/messages/{message_id}/moderation-metadata` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| partner_sdk_unmerge_provisional_account | `POST /partner-sdk/provisional-accounts/unmerge` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| bot_partner_sdk_unmerge_provisional_account | `POST /partner-sdk/provisional-accounts/unmerge/bot` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| partner_sdk_token | `POST /partner-sdk/token` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| bot_partner_sdk_token | `POST /partner-sdk/token/bot` | not planned: part of Discord's kit for game makers; 403, code 0: slim-m has no part of Discord's game kit. |
| get_sku_subscriptions | `GET /skus/{sku_id}/subscriptions` | not planned: no shop; an empty list |
| get_sku_subscription | `GET /skus/{sku_id}/subscriptions/{subscription_id}` | not planned: no shop; 403, code 0: slim-m has no shop. |
| get_soundboard_default_sounds | `GET /soundboard-default-sounds` | not planned: those are Discord's own sounds; an empty list |
| create_stage_instance | `POST /stage-instances` | not planned: no stage channels; 403, code 0: slim-m has no stage channels. |
| get_stage_instance | `GET /stage-instances/{channel_id}` | not planned: no stage channels; 404, code 10067: Unknown Stage Instance |
| update_stage_instance | `PATCH /stage-instances/{channel_id}` | not planned: no stage channels; 404, code 10067: Unknown Stage Instance |
| delete_stage_instance | `DELETE /stage-instances/{channel_id}` | not planned: no stage channels; 404, code 10067: Unknown Stage Instance |
| list_sticker_packs | `GET /sticker-packs` | not planned: those are Discord's own stickers; `{"sticker_packs":[]}` |
| get_sticker_pack | `GET /sticker-packs/{pack_id}` | not planned: those are Discord's own stickers; 404, code 10061: Unknown Sticker Pack |
| get_sticker | `GET /stickers/{sticker_id}` | not planned: custom emoji and GIFs do the same; 404, code 10060: Unknown Sticker |
| get_my_user | `GET /users/@me` | done |
| update_my_user | `PATCH /users/@me` | done |
| create_dm | `POST /users/@me/channels` | done |
| list_my_connections | `GET /users/@me/connections` | not planned: nobody signs in through Discord; 403, code 0: Nobody signs in to slim-m through Discord. |
| list_my_guilds | `GET /users/@me/guilds` | done |
| leave_guild | `DELETE /users/@me/guilds/{guild_id}` | partly: the bot's token ends with it; the owner gives it a new one |
| get_user | `GET /users/{user_id}` | done |
| list_voice_regions | `GET /voice/regions` | done |
| get_webhook | `GET /webhooks/{webhook_id}` | done |
| update_webhook | `PATCH /webhooks/{webhook_id}` | partly: not the channel |
| delete_webhook | `DELETE /webhooks/{webhook_id}` | done |
| get_webhook_by_token | `GET /webhooks/{webhook_id}/{webhook_token}` | done |
| execute_webhook | `POST /webhooks/{webhook_id}/{webhook_token}` | done |
| update_webhook_by_token | `PATCH /webhooks/{webhook_id}/{webhook_token}` | done |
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
- **The owner's roles** are changed by the owner alone. The owner stands above every role, so nobody else, bot or administrator, ranks above them and may act on what they hold; Discord lets a bot do it. A role menu therefore gives the owner nothing and answers 50013, also when the bot administers the server.
- **Moving somebody between calls** needs Move Members and no higher rank, whoever it is. Putting them out, muting and deafening need the higher rank here.
  Discord names two conditions, both for the bot: Move Members, and that it may connect to the target itself. So a person who sees the target and only lacks Connect there is moved, and is lent the bot's Connect for that one stay.
  - What is lent is one person's, for one channel and one connection. Their app has 30 seconds to follow the move, and the media server as long to report that they are there. When that connection ends, for whatever reason, it is over: coming back needs Connect or another move. So does a connection that breaks and has to be made anew.
  - It is no right that is stored or shown anywhere. It lives in memory (`voice/move_permits.rs`), and a restart of the server ends it.
  - It replaces Connect and nothing else, and that is checked again at every step: the token, the join the media server reports, every heartbeat and every change of permissions. Who cannot see the channel, was banned or is timed out is not moved, and is put out if that happens during the stay. A timeout takes Connect from everybody, so it is asked about by itself.
  - A full call and a locked room refuse the person as they refuse anybody. Discord documents no exception for a move.
  - A bot that may not connect to the target itself lends nothing, and then the person needs their own Connect. The app and the native API lend nothing at all: people who move somebody there see beforehand who cannot come.
- **Two questions over the live connection get no answer**: Request Soundboard Sounds (31) and Request Channel Info (43). The connection stays.
- **Deleting messages with a ban** needs Ban Members, natively also for a kick that deletes.
- **Kick Members carries Manage Nicknames, Moderate Members, Mute Members and Deafen Members.** One native permission covers them all, so a bot has either all or none of them.
- **A member edit is several native changes**, made in the order roles, name, timeout. When one is refused, those before it stay.
- **Roles that belong to a bot** can be neither given nor taken (50028). A list of roles that leaves one out does not remove it.
- **Reasons** (`X-Audit-Log-Reason`) are kept for timeouts, kicks and bans. Changes of roles and names have no place for one.
- **Somebody who was kicked** comes back by signing in, without a new invite, and has lost their roles. While joins are paused they stay out. A bot that was kicked stays out until a person restores it.
- **Lifting a ban** makes the person a member again at once, so a bot gets both GUILD_BAN_REMOVE and GUILD_MEMBER_ADD.
- **Only people with an account here can be banned.** Any other id is an unknown user (10013), also in a bulk ban, where it is among those that failed.
- **Role colours** are kept exactly as a bot sets them, and the answer carries them. The app draws a name lighter or darker where the colour would be hard to read on somebody's theme; what is stored and sent stays as it is. A colour chosen in the app from the short list has that list's value. Black comes as `#000001`, because zero is no colour. A colour outside 0 to 16777215 is refused (50035). There are no icons and no gradients: of `colors` only `primary_color` counts.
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
- **Whom an overwrite may be about.** In a channel that exists, a bot writes overwrites only for roles and people below its highest role (50013); Discord has no such rule. One that only gives a person something may be for anybody (see "Rights that differ" in design.md). A new channel may name anybody, the owner included, so a ticket opened for an administrator works. One that is sent back unchanged is never refused.
- **A bot's overwrite for itself** gives it the view and what everybody has. The rest it holds by its roles already, and natively nobody may turn that into something that outlasts the role.
- **Making a channel with overwrites** needs Manage Roles beside Manage Channels. Without overwrites it takes over those of its category, as there.
- **Places.** Text and voice channels share one order in a category here. A bot that numbers them apart, as the libraries do, moves each kind within the places of its kind.
- **The last channel** cannot be deleted (50074).
- **An empty category** is shown to a bot that manages channels, as to a person who does. Others see a category once they see a channel in it.
- **Threads hang off a message**, as people know them here. One that a bot starts without a message posts its name first and hangs off that. In a forum the title stands above the text of the first message; bots read back the text they sent.
- **The name of a public thread** is shown to bots only, for people see the message. A thread that a person started is called "Thread".
- **A private thread** is seen by the people in it and by whoever manages channels in the channel it belongs to, and there is nothing in it that they could not do in that channel. People find it as a channel of that name in the list. A bot makes one with Send Messages, and may then name it, put it away and take it out, but not lock it, which takes Manage Channels (see "Private threads" in design.md). It goes with the channel it belongs to, and whoever loses sight of that channel loses the thread. A bot that mentions somebody in it brings them in, a role that is mentioned brings nobody.
- **A message in a thread** mentions everybody who started it or wrote in it, as for people here. One with the flag `SUPPRESS_NOTIFICATIONS`, or whose `allowed_mentions` allow nobody, mentions nobody; with that flag Discord still counts the names in the text as mentions, and this server does not.
- **Who may be added to a thread:** everybody who sees the channel it belongs to; others are refused (50001).
- **Threads are never put away by themselves.** The time for it is kept and shown, and a bot may put one away, which only bots notice. A new message takes it out again.
- **Manage Threads** is Manage Channels. A bot can also be approved for it alone (see "Rights kept beside a bot" in design.md), and then names, locks, puts away and deletes the public threads of the channels it sees. An overwrite cannot name it alone: denying Manage Channels in a channel denies its threads too. A locked thread takes messages only from those who manage threads.
- **Too many private threads** is refused with 160006, as on Discord: 250 open ones for one bot, 500 in a channel, 2000 in the server. Here all of them together, archived and locked ones too, are at most 5000, and the refusal then says to delete some. A locked one counts as closed, where Discord still counts it.
- **Slow mode** exists in private threads. A public thread has that of its channel, and asking for its own is left out.
- **Whoever writes in a thread is in it**, but THREAD_MEMBERS_UPDATE is sent only when somebody is added, joins, leaves or is taken out by the calls for it.
- **A thread whose first message is deleted** is no longer shown to bots.
- **An announcement thread** cannot be made (50024), because there are no announcement channels.
- **An invite** lets people into the whole server, and the channel it was made for is only remembered. A bot that does not see that channel is shown the invite without it. `temporary` is always false.
- **Who sees which invites.** A code lets somebody in, so all of them are shown only to a bot that may both create invites and manage roles; Discord asks for Manage Server. Other bots are refused the lists (50013), hear nothing of invites that others made, and are told of an unknown invite (10006) when they delete one. A code that grants a role above the bot's reach is hidden from it even then.
- **The same invite again** is given only when it neither ends nor runs out of uses. Any other is new, as with `unique`.
- **INVITE_DELETE** is sent when somebody ends an invite and when its last use is taken, then before GUILD_MEMBER_ADD. When its time is over, nothing is sent; the lists leave them out. When their maker is banned, one is sent for each.
- **Server settings a bot can change:** the name, the description, the icon, the banner, the channel people are welcomed in (`system_channel_id`, with the flag that switches the welcome off), and the quiet room with its wait. Everything else can only be sent back as it is; another value is an error that names the field. Whether people are welcomed at all is a setting of its own here, so taking the channel away switches it off.
- **A server edit is several native changes**, made in the order settings, quiet room, icon, banner. Each sends a GUILD_UPDATE of its own, so the first may still have the old picture. When one is refused, those before it stay.
- **A voice channel's status** is the topic of that channel here. It takes Manage Channels, and it stays when the call ends.
- **AutoMod rules cannot be answered from anything slim-m has.** There are no word filters and nothing else that reads messages before they are shown: moderation here is people, reports and blocks, by decision. A bot that asks for them gets an empty list and may not make one. A bot that keeps its own word list works, since it deletes what it finds. Rules would need a filter of slim-m's own first, which is a product decision and not one of this API.
- **Webhooks a bot made** post as the bot itself, under the name the webhook or the message has. `webhook_id` and the author's name read as on Discord; the picture is the post's `avatar_url`, else the webhook's, else the bot's. A post's outside picture is shown to people and reads as `avatar: null`; an address no embed could show is left out and the post lands.
- **Webhooks a person made** only post text and embeds, into their own channel. Reading, changing or deleting with their token is 50013, and `thread_id` is refused.
- **Manage Webhooks** is Manage Server. A bot can also be approved for it alone, and holds it in every channel it sees: no overwrite can give or deny it. It is shown other people's webhooks without their token, and may rename and delete them.
- **A webhook stays in its channel.** A new `channel_id` is refused as a wrong value. Threads have none of their own (50024).
- **A webhook in a forum** makes a post with `thread_name`, or writes into one with `thread_id`; with neither it is refused (220001), and with both (220002). `applied_tags` is left out.
- **A webhook in a thread** writes wherever its bot sees the thread, private ones included. It brings nobody into a private thread it mentions, since its token may be in other hands than the bot's.
- **People see at most 64 characters of a webhook's name**, the bot reads back all it sent, unless moderation changed the name. The same names are taken at the address of a webhook that a person made.
- **A channel has at most 15 webhooks**, as there (30007), but only for a bot that makes one: people may add more in the app.
- **A webhook's calls** are counted for that webhook, and for all webhooks of its bot together, but not for the bot. The headers show the webhook's own budget.
- **Changing or deleting a webhook with its token** needs the bot to still hold Manage Webhooks.
- **When a bot leaves**, its webhooks stay in the list, but nobody can post with them until the bot is back or an administrator gives them a new address. Whoever manages the server can delete them. A bot that is banned for good loses its webhooks, natively the rule for every address a removed member was shown.
- **A new token for a bot brings its webhooks back.** Without a token none of them posts; with the next one all their old addresses work again. Whoever takes a token away because it leaked, and thinks that webhook addresses leaked with it, deletes those webhooks or gives them new addresses.
- **WEBHOOKS_UPDATE** comes when a webhook is made, renamed, given a new address or deleted. It does not come for those that end because the person who made them was removed.
- **A webhook's message holds no message it answers.** `message_reference` is left out, since the answer would show the holder of the token somebody else's words.
- **Emoji are everybody's.** `roles` is left out, and a change with nothing but `roles` changes nothing.
- **The names of the server's emoji are written small here**, are taken once each and may not be a standard emoji's name. A bot that sends `Blob` reads back `blob`; a name that is taken is 50035 at `name`. The emoji of an application keep their capitals.
- **A renamed emoji** keeps its reactions. When there are very many they follow within seconds or minutes, the newest messages first; until then they read as the old name in text, and nobody can take the old name (50035). Text written before keeps the old name and shows it as text, because text holds the name here.
- **An application's emoji** are at most 300 for a bot and 1000 for all bots together, where Discord takes 2000 for each. They leave with the bot. Apps released before they were added show them to people in the picker.
- **`animated`** is true for a GIF. A moving WebP is served as one that stands still.
- **Polls** have 2 to 10 answers and one vote for each person, or several with `allow_multiselect`. More answers are refused at their field, since a poll that quietly lost answers would ask something else. In `results`, `me_voted` is the bot's own vote.
- **A forward carries text and files.** What has neither, such as a message of nothing but embeds or components without text, would be forwarded as an empty one. It is refused as Discord refuses a poll (50035, `FORWARD_CONTAINS_UNSUPPORTED_CONTENT`), and so is every poll.
  A bot without Attach Files is refused when it forwards a message with files.
- **A poll shares its message with text only.** With embeds, components, files or a forward it is refused; it may answer a message.
- **Who voted for what is secret here**, also from bots: the list of an answer's voters is 50001, and MESSAGE_POLL_VOTE_ADD and MESSAGE_POLL_VOTE_REMOVE never come. The counts are in the message.
  The text of that 50001 says that votes are secret here. Discord knows the code only for a missing permission, so a bot that looks at the code alone takes it for one.
- **The counts a library keeps of a poll grow old**, as it adds to them on events that never come here. A bot that wants the counts before the end fetches the message.
- **A poll is open for at most 31 days**; Discord's 32nd day is cut off. Its end is told by MESSAGE_UPDATE with `is_finalized` and the final counts, whether it was ended early or ran out, a few seconds later at most. No message with the result (type 46) is posted, so a bot has to go by MESSAGE_UPDATE.
  After a restart the first such ends are told after one minute, so that bots are back by then; a poll that ran out more than a day before is not told any more. A bot that was not connected fetches the message.
- **There are no stickers** and none are planned; custom emoji and GIFs do the same. A message with text and a sticker is sent without the sticker; one with nothing else is 50081.
- **Sounds** are the server's soundboard clips: mp3 or wav, at most 5 seconds and 512 KB, names taken once each. `volume` is what a copied sound had on Discord and else 1; it cannot be set. Ogg files are refused, since not every iPhone plays them.
- **Playing a sound** needs the bot in that call; from outside it is 40032. In a Space that switched its soundboard off it is 50035 on `sound_id`, with that reason. No GUILD_SOUNDBOARD event is sent and gateway opcode 31 is not answered.
- **Files of a message** are kept, added and removed by an edit as on Discord. The same bytes twice on one message are one file.
- **A file on an answer only one person sees** can be fetched by that person and by the bot, and by nobody else. The address in the message works with the bot's token only, where Discord's works for whoever has it. The file is deleted with the answer, at the latest 15 minutes after the answer was last changed.
- **A file somebody gives a bot in a form** is loaded from the address in `resolved.attachments` without a token, as on Discord, but for 15 minutes only and not longer than the bot sees the channel and keeps its token. It is always a download, and the address never becomes a preview or a picture in a message.
- **Forms** have no colour picker (28); such a form is refused with an error at the component. `channel_types` that do not exist here are left out, and refused when no other is left; a forum counts as a text channel. A person can choose only people, roles and channels they can see, and only channels the bot sees too.
- **Times** (`<t:1618953630:R>`) are kept as sent in every text and drawn by the app on each reader's own clock. An app that does not know them shows the code, and a push notification has the time in UTC. Search finds the number and not the date.
- **A picture of this server in an embed**, sent at `cdn.discordapp.com` or `media.discordapp.net` as libraries write it, is shown from here and nobody outside is asked, also with link previews off.
  That goes for the avatars and banners of people, the server's icon and banner, its emoji and the pictures of people without one, as an embed's `image` or `thumbnail` or in new components.
  An address whose hash or number is not here today stays an outside address, and so does a file on a message, which not everybody may see.
  When somebody changes the picture, a message that is read again shows the new one, and none once the picture is removed or the account is deleted.
  An app that has the message open goes on showing what it loaded until it reads the message again, and a copy it kept stays on its disk unused until the app clears its cache.
  An edit that sends such an address back keeps the picture, also when the picture was changed in between.
  The small icons beside an embed's author and footer are not shown in the app at all, wherever they are from.
- **An edit of a deferred answer** and taking it back cannot both succeed: whoever comes second is told 10008.
- **Whole numbers** in choices and typed options go up to 2^53 - 1, as there. A suggestion that does not fit the option's type is left out of the list.
- **Hiding embeds** (flag 4) cannot be undone: the previews of links stay away, and a bot's own embeds are taken off. A bot that may manage messages hides the links of anybody's message.
- **Leaving.** A bot's token is for this one server, so leaving ends it: the sessions get GUILD_DELETE and close, and the token is refused from then on. The bot's account, roles and messages stay. The owner has it back by giving it a new token.
- **A removed bot's role** stays in the server; Discord deletes it with the bot (decision 0028).
- **Packed frames** come with `compress=zlib-stream` or `zstd-stream`, in JSON and in Erlang's terms (`encoding=etf`) alike. `compress: true` in Identify is taken and changes nothing: every frame stays plain, as some do on Discord.
- **The audit log** is put together from two lists. What moderators did to people and messages needs View Audit Log; changes of the server, its channels and its roles need Manage Server as well, and a bot without it is not told that they are missing.
- **An audit entry** says which fields changed and, for a name, the new value, but never the old one. Changes of roles and channels carry no reason. Channel overwrites are always shown as an update (14), and an invite by the start of its code.
- **Threads in the audit log**: starting a private one (110) and locking or unlocking any (111) are there. A thread that hangs off a message, and people who come and go, are not, since slim-m keeps no log of what every member may do. Another name or slow mode for a thread is shown as CHANNEL_UPDATE (11) and its end as CHANNEL_DELETE (12).
- **Bulk deletions in the audit log** are shown as MESSAGE_DELETE (72) with a count, one entry for each author, and not as MESSAGE_BULK_DELETE (73).
- **The webhooks in the audit log** are those that still exist, without a token, and only for a bot that may manage the server. A deleted webhook keeps its number in the log and in its messages.
- **Cleared reactions** are in no log, on Discord as here. The bot's own log has to say who asked for it.
- **GUILD_AUDIT_LOG_ENTRY_CREATE** comes up to a second after the act.
- **A channel the bot cannot see in the audit log.** Where an entry says in which channel a message was, or where somebody was moved to, it says `0`.
  An entry about the channel itself carries the channel's number, without its name or fields.
- **Voice regions.** There is one, the server itself.

## What a proxy needs

A bot uses one host for REST, its gateway and its voice connection, so the proxy passes all of it to the server.

- WebSocket upgrades have to pass on `/gateway` and on `/` as well, which is where a voice connection opens. A proxy that serves a page of its own at `/`, or upgrades only some paths, leaves bots without sound.
- It passes `Host` on unchanged, or with the port that bots reach it at. The voice address is made from it: a `Host` without a port is handed out with 443, and with 80 when `X-Forwarded-Proto` says `http`.
- `X-Forwarded-Proto: https` belongs on what came in over TLS, so that the links a bot is handed start the same way.

The Caddyfile in `deploy/` does all three as it stands.

## What "not planned" means

These operations belong to something slim-m is not going to have.
A bot that calls one gets the answer in the table: an empty list, Discord's own "unknown" code, or a 403 with code 0 and a sentence that names the reason, so that whoever runs the bot can read it in its log.
