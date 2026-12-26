-- Whose action a waiting timer goes back to, so that a failed run of it counts for that member as
-- the runs they cause at once do. NULL for a timer the module set on its own, from a schedule.
ALTER TABLE module_timers ADD COLUMN armed_by BLOB REFERENCES users(id) ON DELETE SET NULL;
