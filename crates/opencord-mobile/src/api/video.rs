//! Video in a call: which tiles show which tracks, and what this phone can do.

use opencord_core::api::types::VideoWant;

use crate::MobileError;
use crate::mobile::mobile;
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
