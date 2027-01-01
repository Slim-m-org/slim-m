-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Who may read a channel here is compared with Discord by the program, which can be late or away.
-- So every change of the rules is counted in the same step as the change.
-- docs/discord-compat/design.md, "The sync".

CREATE TRIGGER discord_link_rule_new AFTER INSERT ON channel_overwrites
WHEN EXISTS (SELECT 1 FROM discord_link_channels WHERE channel_id = NEW.channel_id)
BEGIN
    UPDATE discord_link_channels SET rules = rules + 1 WHERE channel_id = NEW.channel_id OR parent = NEW.channel_id;
END;
CREATE TRIGGER discord_link_rule_changed AFTER UPDATE ON channel_overwrites
WHEN (OLD.allow != NEW.allow OR OLD.deny != NEW.deny) AND EXISTS (SELECT 1 FROM discord_link_channels WHERE channel_id = NEW.channel_id)
BEGIN
    UPDATE discord_link_channels SET rules = rules + 1 WHERE channel_id = NEW.channel_id OR parent = NEW.channel_id;
END;
CREATE TRIGGER discord_link_rule_gone AFTER DELETE ON channel_overwrites
WHEN EXISTS (SELECT 1 FROM discord_link_channels WHERE channel_id = OLD.channel_id)
BEGIN
    UPDATE discord_link_channels SET rules = rules + 1 WHERE channel_id = OLD.channel_id OR parent = OLD.channel_id;
END;
CREATE TRIGGER discord_link_role_changed AFTER UPDATE OF permissions ON roles
WHEN OLD.permissions != NEW.permissions AND EXISTS (SELECT 1 FROM discord_link_channels)
BEGIN
    UPDATE discord_link_channels SET rules = rules + 1;
END;
CREATE TRIGGER discord_link_role_gone AFTER DELETE ON roles
WHEN EXISTS (SELECT 1 FROM discord_link_channels)
BEGIN
    UPDATE discord_link_channels SET rules = rules + 1;
END;

-- The rules moved again before anybody compared the last ones, so the channel may have been closed
-- in between. What was said in that time never goes to Discord, and neither do its edits. What
-- was said before the first change was said to people who were compared, and still goes. An
-- answer that somebody sends to Discord themselves goes whoever reads the channel here.
CREATE TRIGGER discord_link_rules_moved AFTER UPDATE OF rules ON discord_link_channels
WHEN NEW.rules != OLD.rules AND NEW.mode IN ('both', 'out')
BEGIN
    INSERT INTO discord_link_messages (message_id, part, place, webhook, state, at)
    SELECT m.id, 0, 0, 0, 'skipped', 0 FROM discord_link_outbox o JOIN messages m ON m.id = o.message_id
     WHERE o.channel_id = NEW.channel_id AND o.line = 'words' AND m.seq > OLD.unsure_from AND m.deleted_at IS NULL
       AND NOT EXISTS (SELECT 1 FROM discord_link_messages p WHERE p.message_id = m.id);
    UPDATE discord_link_outbox SET unsure = version
     WHERE channel_id = NEW.channel_id AND line = 'words'
       AND EXISTS (SELECT 1 FROM messages m WHERE m.id = message_id AND m.edited_at >= OLD.unsure_at);
    UPDATE discord_link_channels
       SET unsure_from = COALESCE((SELECT MAX(m.seq) FROM messages m WHERE m.channel_id = NEW.channel_id), 0),
           unsure_at = CAST(unixepoch('subsec') * 1000 AS INTEGER)
     WHERE channel_id = NEW.channel_id;
END;

-- A thread that is opened in such a time belongs to it from its first message on.
CREATE TRIGGER discord_link_thread_unsure AFTER INSERT ON discord_link_channels
WHEN EXISTS (SELECT 1 FROM discord_link_channels WHERE channel_id = NEW.parent AND unsure_from IS NOT NULL)
BEGIN
    UPDATE discord_link_channels
       SET unsure_from = 0, unsure_at = (SELECT h.unsure_at FROM discord_link_channels h WHERE h.channel_id = NEW.parent)
     WHERE channel_id = NEW.channel_id;
END;
