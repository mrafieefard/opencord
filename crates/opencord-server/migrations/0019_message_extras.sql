-- Replies, pins and reactions.
ALTER TABLE messages ADD COLUMN reply_to_id INTEGER;
-- When it was pinned; null when it is not.
ALTER TABLE messages ADD COLUMN pinned_at INTEGER;
-- 0 for a message; 1 for the notice that someone pinned one.
ALTER TABLE messages ADD COLUMN system_kind INTEGER NOT NULL DEFAULT 0;

CREATE INDEX messages_pinned ON messages (channel_id, pinned_at) WHERE pinned_at IS NOT NULL;

CREATE TABLE reactions (
    message_id INTEGER NOT NULL REFERENCES messages (id) ON DELETE CASCADE,
    user_id INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    emoji TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (message_id, user_id, emoji)
);

CREATE INDEX reactions_by_message ON reactions (message_id, created_at);
