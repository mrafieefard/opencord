//! What CI publishes with each release (docs/releasing.md): `release.json`,
//! and the GitHub releases listing the launcher picks one from.

use std::collections::BTreeMap;

use semver::Version;
use serde::Deserialize;

use crate::system::SystemVersion;

/// This system's app archive in `release.json`'s `platforms`.
pub const PLATFORM: Option<&str> = if cfg!(all(target_os = "linux", target_arch = "x86_64")) {
    Some("client-linux-x64")
} else if cfg!(all(target_os = "windows", target_arch = "x86_64")) {
    Some("client-windows-x64")
} else if cfg!(target_os = "macos") {
    Some("client-macos-universal")
} else {
    None
};

/// `release.json`.
#[derive(Debug, Clone, Deserialize)]
pub struct Manifest {
    pub schema: u32,
    pub version: Version,
    pub tag: String,
    pub platforms: BTreeMap<String, Asset>,
}

/// One file of a release.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Asset {
    pub file: String,
    pub url: String,
    pub size: u64,
    pub sha256: String,
    /// The oldest system the file's app starts on, such as `15.0`. Only the
    /// macOS app has one. It stays text here, so that one system's entry
    /// can't make the whole file unreadable for the others.
    #[serde(default)]
    pub min_os: Option<String>,
}

/// What can be wrong with a `release.json`.
#[derive(Debug, PartialEq, Eq)]
pub enum ManifestError {
    Unreadable(String),
    /// A schema this launcher doesn't know.
    Schema(u32),
    /// Not the release it was fetched for.
    WrongRelease {
        wanted: String,
        found: String,
    },
    /// No build for this system.
    NoPlatform,
    /// A hash that isn't 64 hex digits, or a file name with a path in it.
    BadAsset,
    /// The build doesn't start on this system: it is older than the build's
    /// minimum.
    SystemTooOld {
        needs: SystemVersion,
        has: SystemVersion,
    },
}

impl std::fmt::Display for ManifestError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Unreadable(error) => write!(f, "release.json can't be read: {error}"),
            Self::Schema(schema) => write!(f, "release.json schema {schema} is too new"),
            Self::WrongRelease { wanted, found } => {
                write!(f, "release.json of {found} was served for {wanted}")
            }
            Self::NoPlatform => f.write_str("the release has no build for this system"),
            Self::BadAsset => f.write_str("release.json describes a file wrongly"),
            Self::SystemTooOld { needs, has } => write!(
                f,
                "the newest Opencord needs macOS {needs} or later, and this Mac has {has}"
            ),
        }
    }
}

impl Manifest {
    /// Reads `release.json` fetched for `tag`, checking it is that
    /// release's and has a sound entry for `platform`.
    pub fn parse(bytes: &[u8], tag: &str, platform: &str) -> Result<Self, ManifestError> {
        let manifest: Self = serde_json::from_slice(bytes)
            .map_err(|error| ManifestError::Unreadable(error.to_string()))?;
        if manifest.schema != 1 {
            return Err(ManifestError::Schema(manifest.schema));
        }
        if manifest.tag != tag || manifest.tag != format!("v{}", manifest.version) {
            return Err(ManifestError::WrongRelease {
                wanted: tag.to_owned(),
                found: manifest.tag,
            });
        }
        let asset = manifest.asset(platform)?;
        let sound_hash =
            asset.sha256.len() == 64 && asset.sha256.bytes().all(|byte| byte.is_ascii_hexdigit());
        let plain_name = !asset.file.is_empty()
            && !asset.file.contains(['/', '\\'])
            && asset.file != "."
            && asset.file != "..";
        if !sound_hash || !plain_name {
            return Err(ManifestError::BadAsset);
        }
        Ok(manifest)
    }

    pub fn asset(&self, platform: &str) -> Result<&Asset, ManifestError> {
        self.platforms
            .get(platform)
            .ok_or(ManifestError::NoPlatform)
    }

    /// Whether `platform`'s build starts on `system`
    /// ([`SystemVersion::current`]). A release that names no minimum does,
    /// and so does any when the system's version isn't known.
    pub fn check_system(
        &self,
        platform: &str,
        system: Option<SystemVersion>,
    ) -> Result<(), ManifestError> {
        let (Some(needs), Some(has)) = (&self.asset(platform)?.min_os, system) else {
            return Ok(());
        };
        let needs = SystemVersion::parse(needs).ok_or(ManifestError::BadAsset)?;
        if has < needs {
            return Err(ManifestError::SystemTooOld { needs, has });
        }
        Ok(())
    }
}

/// One entry of `GET /repos/{repo}/releases`.
#[derive(Debug, Deserialize)]
pub struct Listed {
    pub tag_name: String,
    #[serde(default)]
    pub draft: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    const PLATFORM: &str = "client-linux-x64";

    fn manifest(tag: &str, version: &str, sha256: &str, file: &str) -> String {
        serde_json::json!({
            "schema": 1,
            "version": version,
            "channel": "beta",
            "tag": tag,
            "commit": "abc",
            "platforms": {
                PLATFORM: {
                    "file": file,
                    "url": format!("https://example.com/{file}"),
                    "size": 10,
                    "sha256": sha256,
                }
            }
        })
        .to_string()
    }

    #[test]
    fn a_sound_manifest_reads() {
        let hash = "a".repeat(64);
        let text = manifest(
            "v0.0.2-beta.3",
            "0.0.2-beta.3",
            &hash,
            "opencord-linux-x64.tar.gz",
        );
        let read = Manifest::parse(text.as_bytes(), "v0.0.2-beta.3", PLATFORM).unwrap();
        assert_eq!(read.version, Version::parse("0.0.2-beta.3").unwrap());
        assert_eq!(read.asset(PLATFORM).unwrap().size, 10);
    }

    fn needing(min_os: serde_json::Value) -> Manifest {
        let hash = "a".repeat(64);
        let text = manifest("v0.0.2", "0.0.2", &hash, "x.tar.gz");
        let mut value: serde_json::Value = serde_json::from_str(&text).unwrap();
        value["platforms"][PLATFORM]["min_os"] = min_os;
        Manifest::parse(value.to_string().as_bytes(), "v0.0.2", PLATFORM).unwrap()
    }

    #[test]
    fn a_build_for_a_newer_system_is_refused() {
        let release = needing("15.0".into());
        let on = |system| release.check_system(PLATFORM, SystemVersion::parse(system));

        assert_eq!(on("15"), Ok(()));
        assert_eq!(on("15.8.1"), Ok(()));
        assert_eq!(on("26.0"), Ok(()));
        let refused = on("14.7.1").unwrap_err();
        assert_eq!(
            refused.to_string(),
            "the newest Opencord needs macOS 15.0 or later, and this Mac has 14.7.1"
        );
    }

    #[test]
    fn without_a_minimum_or_a_known_system_a_build_is_taken() {
        let old = SystemVersion::parse("13.0");
        assert_eq!(
            needing(serde_json::Value::Null).check_system(PLATFORM, old),
            Ok(())
        );
        assert_eq!(needing("15.0".into()).check_system(PLATFORM, None), Ok(()));
    }

    #[test]
    fn a_minimum_that_cannot_be_read_is_refused() {
        assert_eq!(
            needing("fifteen".into()).check_system(PLATFORM, SystemVersion::parse("15.0")),
            Err(ManifestError::BadAsset)
        );
    }

    #[test]
    fn a_manifest_for_another_release_is_refused() {
        let hash = "a".repeat(64);
        let text = manifest("v0.0.1", "0.0.1", &hash, "opencord-linux-x64.tar.gz");
        assert!(matches!(
            Manifest::parse(text.as_bytes(), "v0.0.2", PLATFORM),
            Err(ManifestError::WrongRelease { .. })
        ));
        // The tag and the version inside must agree too.
        let text = manifest("v0.0.2", "0.0.1", &hash, "opencord-linux-x64.tar.gz");
        assert!(matches!(
            Manifest::parse(text.as_bytes(), "v0.0.2", PLATFORM),
            Err(ManifestError::WrongRelease { .. })
        ));
    }

    #[test]
    fn a_manifest_without_this_system_or_with_a_bad_entry_is_refused() {
        let hash = "a".repeat(64);
        let text = manifest("v0.0.2", "0.0.2", &hash, "x.tar.gz");
        assert_eq!(
            Manifest::parse(text.as_bytes(), "v0.0.2", "client-windows-x64").unwrap_err(),
            ManifestError::NoPlatform
        );
        let text = manifest("v0.0.2", "0.0.2", "nothex", "x.tar.gz");
        assert_eq!(
            Manifest::parse(text.as_bytes(), "v0.0.2", PLATFORM).unwrap_err(),
            ManifestError::BadAsset
        );
        let text = manifest("v0.0.2", "0.0.2", &hash, "../x.tar.gz");
        assert_eq!(
            Manifest::parse(text.as_bytes(), "v0.0.2", PLATFORM).unwrap_err(),
            ManifestError::BadAsset
        );
    }
}
