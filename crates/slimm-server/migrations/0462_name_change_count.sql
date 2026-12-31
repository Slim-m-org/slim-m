-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Counts the changes to what anybody here is called, so that the names kept in memory for agent
-- names are read again after one. Triggers, because many paths rename, add and delete accounts.
CREATE TABLE name_changes (
    id    INTEGER PRIMARY KEY CHECK (id = 1),
    count INTEGER NOT NULL
) STRICT;
INSERT INTO name_changes (id, count) VALUES (1, 0);

CREATE TRIGGER users_named AFTER INSERT ON users
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER users_renamed AFTER UPDATE OF username, display_name, deleted_at, is_webhook ON users
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER users_gone AFTER DELETE ON users
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER nicknames_given AFTER INSERT ON member_nicknames
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER nicknames_changed AFTER UPDATE ON member_nicknames
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER nicknames_gone AFTER DELETE ON member_nicknames
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER imported_people_named AFTER INSERT ON imported_people
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER imported_people_moved AFTER UPDATE OF user_id ON imported_people
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
CREATE TRIGGER imported_people_gone AFTER DELETE ON imported_people
BEGIN
    UPDATE name_changes SET count = count + 1;
END;
