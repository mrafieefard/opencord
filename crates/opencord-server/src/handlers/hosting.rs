//! The server's settings in the app: Manage server or the owner's.

use opencord_proto::v1 as proto;
use proto::response::Result as Response;

use super::Ctx;
use crate::error::ApiError;
use crate::hosting;

pub fn fetch(ctx: &Ctx<'_>) -> Result<Response, ApiError> {
    hosting::require_access(ctx.state, ctx.user_id)?;
    Ok(Response::HostingSettings(hosting::to_proto(
        ctx.state,
        ctx.user_id,
    )))
}

pub async fn update(
    ctx: &Ctx<'_>,
    request: proto::UpdateHostingSettings,
) -> Result<Response, ApiError> {
    ctx.state
        .hosting
        .update(ctx.state, ctx.user_id, &request.changes)
        .await?;
    Ok(Response::HostingSettings(hosting::to_proto(
        ctx.state,
        ctx.user_id,
    )))
}
