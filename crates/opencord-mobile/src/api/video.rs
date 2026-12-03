//! Video in a call: which tiles show which tracks, and what this phone can do.

use opencord_core::api::types::VideoWant;

use crate::MobileError;
use crate::convert::core_resolution;
use crate::ids::id;
use crate::ids::parse_id;
use crate::mobile::{mobile, on_runtime};
use crate::types::{
    CameraStartedRecord, ScreenShareRequestRecord, ScreenShareStartedRecord, VideoSupportRecord,
    VideoWantRecord,
};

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
    let client = mobile()?.client();
    let support = client.video_support();
    Ok(VideoSupportRecord {
        receive: support.receive,
        camera: support.camera,
        screen: support.screen,
        screen_reason: support.screen_reason,
        screen_sound: client.video_screen_sound(),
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
pub fn set_stream_volume(
    server_key: String,
    user_id: String,
    volume: f32,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    mobile()?
        .client()
        .set_stream_volume(&server_key, user_id, volume);
    Ok(())
}

#[uniffi::export]
pub fn set_stream_mute(
    server_key: String,
    user_id: String,
    muted: bool,
) -> Result<(), MobileError> {
    let user_id = parse_id(&user_id)?;
    mobile()?
        .client()
        .set_stream_mute(&server_key, user_id, muted);
    Ok(())
}

/// Turns this device's camera on in its call and publishes it; the native
/// side picks the camera (front first). Its preview is the `CameraPreview`
/// native view: the record's `view_id` is always `None` on a phone.
#[uniffi::export]
pub async fn camera_start() -> Result<CameraStartedRecord, MobileError> {
    on_runtime(move |client| async move {
        let started = client.camera_start(None).await?;
        Ok(CameraStartedRecord {
            track_id: started.track_id,
            view_id: started.texture_id.map(id),
            width: started.width,
            height: started.height,
        })
    })
    .await
}

#[uniffi::export]
pub fn camera_stop() -> Result<(), MobileError> {
    mobile()?.client().camera_stop();
    Ok(())
}

/// Goes live with this phone's screen in its call. The system's consent
/// comes first, natively (`VideoView.prepareScreenShare()` gives the
/// screen's `width` and `height`); then this creates the stream on the
/// server and the phone encodes its screen in the layers it allows (720p
/// and 30 fps at most).
#[uniffi::export]
pub async fn screen_share_start(
    request: ScreenShareRequestRecord,
    width: u32,
    height: u32,
) -> Result<ScreenShareStartedRecord, MobileError> {
    let request = opencord_core::api::types::ScreenShareRequest {
        resolution: core_resolution(request.resolution),
        fps: request.fps,
        has_audio: request.has_audio,
    };
    on_runtime(move |client| async move {
        let started = client
            .native_screen_share_start(request, width, height)
            .await?;
        Ok(ScreenShareStartedRecord {
            stream_key: started.stream_key,
            track_id: started.track_id,
            width: started.width,
            height: started.height,
        })
    })
    .await
}

/// Ends this phone's screen share, here and on the server.
#[uniffi::export]
pub async fn screen_share_stop() -> Result<(), MobileError> {
    on_runtime(|client| async move { Ok(client.screen_share_stop().await?) }).await
}
