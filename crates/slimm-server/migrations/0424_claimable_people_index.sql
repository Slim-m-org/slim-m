-- Every member asks whether anybody copied is still there to be claimed, by where they came from.
CREATE INDEX imported_people_open ON imported_people(origin)
    WHERE is_bot = 0 AND is_webhook = 0 AND is_banned = 0;
