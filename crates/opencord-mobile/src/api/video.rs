//! Video in a call: which tiles show which tracks, and what this phone can do.

use opencord_core::api::types::VideoWant;

use crate::MobileError;
use crate::ids::parse_id;
use crate::mobile::{mobile, on_runtime};
use crate::types::{VideoSupportRecord, VideoWantRecord};

/// The tiles the app shows video in, with their sizes in pixels. A track not
/// named here is not received; a hidden tile wants 0 by 0.
#[uniffi::export]
pub fn video_set_wants(wants: Vec<VideoWantRecord>) -> Result<(), MobileError> {
    let wants = wants
        .into_iter()
        .map(|want| VideoWant {
            track_id: want.track_id,
            width: want.width,
            height: want.height,
        })
        .collect();
    mobile()?.client().video_set_wants(wants);
    Ok(())
}

/// What this phone's codecs can do.
#[uniffi::export]
pub fn video_support() -> Result<VideoSupportRecord, MobileError> {
    let support = mobile()?.client().video_support();
    Ok(VideoSupportRecord {
        receive: support.receive,
        camera: support.camera,
        screen: support.screen,
        screen_reason: support.screen_reason,
    })
}

/// Starts or stops watching a screen share (`stream:<channel>:<user>`): the
/// sharer's video only reaches this phone while it watches.
#[uniffi::export]
pub async fn stream_watch(stream_key: String, watching: bool) -> Result<(), MobileError> {
    on_runtime(move |client| async move { Ok(client.stream_watch(&stream_key, watching).await?) })
        .await
}

/// How loud a stream's sound is on this device, 0–2.
#[uniffi::export]
pub fn set_stream_volume(server_key: String, user_id: String, volume: f32) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    mobile()?.client().set_stream_volume(&server_key, user_id, volume);
    Ok(())
}

#[uniffi::export]
pub fn set_stream_mute(server_key: String, user_id: String, muted: bool) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    mobile()?.client().set_stream_mute(&server_key, user_id, muted);
    Ok(())
}
