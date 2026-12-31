//! Who reacted to which message with what.

use std::collections::HashMap;

use sqlx::SqliteConnection;

/// The most different emoji one message holds.
pub const MAX_PER_MESSAGE: i64 = 20;

/// What `toggle` did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Toggled {
    Added,
    Removed,
    /// The message already holds [`MAX_PER_MESSAGE`] other emoji.
    Full,
}

/// Adds the reaction, or takes it away when `user_id` already made it.
pub async fn toggle(
    conn: &mut SqliteConnection,
    message_id: i64,
    user_id: i64,
    emoji: &str,
    now: i64,
) -> Result<Toggled, sqlx::Error> {
    // The write comes first: a transaction that has read can't start writing
    // once another connection has committed in between.
    let removed = sqlx::query!(
        "DELETE FROM reactions WHERE message_id = $1 AND user_id = $2 AND emoji = $3",
        message_id,
        user_id,
        emoji
    )
    .execute(&mut *conn)
    .await?;
    if removed.rows_affected() == 1 {
        return Ok(Toggled::Removed);
    }
    let known = sqlx::query_scalar!(
        "SELECT COUNT(*) FROM reactions WHERE message_id = $1 AND emoji = $2",
        message_id,
        emoji
    )
    .fetch_one(&mut *conn)
    .await?;
    if known == 0 {
        let different = sqlx::query_scalar!(
            "SELECT COUNT(DISTINCT emoji) FROM reactions WHERE message_id = $1",
            message_id
        )
        .fetch_one(&mut *conn)
        .await?;
        if different >= MAX_PER_MESSAGE {
            return Ok(Toggled::Full);
        }
    }
    sqlx::query!(
        "INSERT INTO reactions (message_id, user_id, emoji, created_at) VALUES ($1, $2, $3, $4)",
        message_id,
        user_id,
        emoji,
        now
    )
    .execute(&mut *conn)
    .await?;
    Ok(Toggled::Added)
}

/// Each message's reactions: emoji in the order first used, and who made them
/// in the order they did.
pub async fn for_messages(
    conn: &mut SqliteConnection,
    message_ids: &[i64],
) -> Result<HashMap<i64, Vec<(String, Vec<i64>)>>, sqlx::Error> {
    let mut found: HashMap<i64, Vec<(String, Vec<i64>)>> = HashMap::new();
    for chunk in message_ids.chunks(100) {
        let mut builder = sqlx::QueryBuilder::new(
            "SELECT message_id, emoji, user_id FROM reactions WHERE message_id IN (",
        );
        let mut separated = builder.separated(", ");
        for id in chunk {
            separated.push_bind(id);
        }
        separated.push_unseparated(") ORDER BY created_at, rowid");
        // Dynamic query builder query for IN batching (unchecked sqlx query).
        let rows: Vec<(i64, String, i64)> = builder.build_query_as().fetch_all(&mut *conn).await?;
        for (message_id, emoji, user_id) in rows {
            let list = found.entry(message_id).or_default();
            match list.iter_mut().find(|(known, _)| *known == emoji) {
                Some((_, users)) => users.push(user_id),
                None => list.push((emoji, vec![user_id])),
            }
        }
    }
    Ok(found)
}
