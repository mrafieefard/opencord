-- The Solar icon a channel shows instead of its kind's; empty means none.
ALTER TABLE channels ADD COLUMN icon TEXT NOT NULL DEFAULT '';
