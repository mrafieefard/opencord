//! The server's settings in the app: reading and changing them.

use opencord_proto::v1 as proto;
use proto::request::Kind as Request;
use proto::response::Result as Response;

use crate::api::types::{
    CoreError, HostingChange, HostingKind, HostingSetting, HostingSettings, LocalVoice,
};
use crate::client::{Client, unexpected};

impl Client {
    /// The settings this member may change. Needs Manage server or
    /// ownership.
    pub async fn fetch_hosting_settings(&self, key: &str) -> Result<HostingSettings, CoreError> {
        let request = Request::FetchHostingSettings(proto::FetchHostingSettings {});
        settings(self.request(key, request).await?)
    }

    /// Changes settings together; a change with no value goes back to the
    /// default.
    pub async fn update_hosting_settings(
        &self,
        key: &str,
        changes: Vec<HostingChange>,
    ) -> Result<HostingSettings, CoreError> {
        let request = Request::UpdateHostingSettings(proto::UpdateHostingSettings {
            changes: changes
                .into_iter()
                .map(|change| proto::HostingChange {
                    key: change.key,
                    value: change.value,
                })
                .collect(),
        });
        settings(self.request(key, request).await?)
    }
}

fn settings(response: Response) -> Result<HostingSettings, CoreError> {
    match response {
        Response::HostingSettings(settings) => Ok(from_proto(settings)),
        other => Err(unexpected(&other)),
    }
}

fn from_proto(settings: proto::HostingSettings) -> HostingSettings {
    let voice = settings.local_voice.unwrap_or_default();
    HostingSettings {
        settings: settings.settings.into_iter().map(setting).collect(),
        local_voice: LocalVoice {
            running: voice.running,
            problem: voice.problem,
            music_problem: voice.music_problem,
            other_nodes_online: voice.other_nodes_online,
        },
    }
}

fn setting(setting: proto::HostingSetting) -> HostingSetting {
    let kind = match setting.kind() {
        proto::HostingKind::Bool => HostingKind::Toggle,
        proto::HostingKind::OptionalInt => HostingKind::OptionalNumber,
        proto::HostingKind::Int => HostingKind::Number,
        // A kind this app doesn't know is shown as text, which the server
        // checks anyway.
        proto::HostingKind::Text | proto::HostingKind::Unspecified => HostingKind::Text,
    };
    HostingSetting {
        key: setting.key,
        value: setting.value,
        default_value: setting.default_value,
        locked_by: setting.locked_by,
        restart_needed: setting.restart_needed,
        kind,
        min: setting.min,
        max: setting.max,
    }
}
