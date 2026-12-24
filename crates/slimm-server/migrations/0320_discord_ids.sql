-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
-- Discord numbers objects with a 64-bit id, which slim-m derives from the UUID
-- (slimm_discord::ids). This holds only the exceptions, and wins over the rule:
-- a person who claimed their Discord account, an id outside Discord's time
-- range, and the second of two objects of a kind that would share a number.
CREATE TABLE discord_id_overrides (
    kind      INTEGER NOT NULL,
    snowflake INTEGER NOT NULL,
    id        BLOB NOT NULL,
    PRIMARY KEY (kind, snowflake),
    UNIQUE (kind, id)
) STRICT, WITHOUT ROWID;
