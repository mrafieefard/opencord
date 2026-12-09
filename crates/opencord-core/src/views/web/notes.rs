//! Notes of plugin pages (smooth plugin pages design §10, §11): what a
//! channel's page was showing when the app last let it go, so the next open
//! of that channel loads from it. One file per place,
//! `<data>/plugins/notes/<storage id>/<hex SHA-256 of the place>.json`,
//! holding `{"place", "files", "saved_ms", "note"}`, written to a temporary
//! name and then renamed.
//!
//! The core keeps the note as the app wrote it, with the hash of the
//! plugin's web files the page was made with (`files`). Files leave:
//! - a new note for the place replaces the old one;
//! - one for other files, older than [`NOTE_MAX_AGE`] or damaged is deleted
//!   when it's asked for;
//! - [`Notes::forget`] deletes one (the app's Reload);
//! - [`Notes::forget_storage`] deletes the storage's folder;
//! - past [`NOTES_MAX_COUNT`] notes or [`NOTES_MAX_TOTAL_BYTES`] in all,
//!   the oldest go as a note is saved;
//! - every note older than [`NOTE_MAX_AGE`] goes once when the views start
//!   ([`Notes::prune`], by the files' times).

use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::api::types::CoreError;

/// One note on disk, as the app wrote it.
pub(crate) const NOTE_MAX_BYTES: usize = 3 * 1024 * 1024;
/// A note older than this is dropped.
pub(crate) const NOTE_MAX_AGE: Duration = Duration::from_secs(30 * 24 * 60 * 60);
/// The most notes kept in all, across storages: past it, the oldest go.
pub(crate) const NOTES_MAX_COUNT: usize = 256;
/// The most bytes of notes kept in all: past it, the oldest go.
pub(crate) const NOTES_MAX_TOTAL_BYTES: u64 = 64 * 1024 * 1024;
/// `sessionStorage` a page gets back, as UTF-8 JSON: the app's
/// `webAreaSessionMaxBytes`.
pub(crate) const SESSION_MAX_BYTES: usize = 1_048_576;

#[derive(Serialize, Deserialize)]
struct NoteFile {
    place: String,
    files: String,
    saved_ms: i64,
    note: String,
}

pub(crate) struct Notes {
    /// `<data>/plugins/notes`.
    dir: PathBuf,
    /// Held for each read, write and delete, so a note being loaded can't
    /// delete one saved meanwhile.
    lock: Mutex<()>,
    /// [`NOTES_MAX_COUNT`] and [`NOTES_MAX_TOTAL_BYTES`]; tests set less.
    max_count: usize,
    max_bytes: u64,
}

impl Notes {
    pub(crate) fn new(plugins_dir: &Path) -> Self {
        Self {
            dir: plugins_dir.join("notes"),
            lock: Mutex::new(()),
            max_count: NOTES_MAX_COUNT,
            max_bytes: NOTES_MAX_TOTAL_BYTES,
        }
    }

    #[cfg(test)]
    fn with_limits(plugins_dir: &Path, max_count: usize, max_bytes: u64) -> Self {
        Self {
            max_count,
            max_bytes,
            ..Self::new(plugins_dir)
        }
    }

    /// Keeps `note` for `place` of the storage `storage_id`, made with the
    /// web files hashed `files`; the place's old note goes.
    pub(crate) fn save(
        &self,
        storage_id: &str,
        place: &str,
        files: &str,
        note: &str,
    ) -> Result<(), CoreError> {
        if note.len() > NOTE_MAX_BYTES {
            return Err(invalid("the note is too big"));
        }
        let path = self.path(storage_id, place)?;
        let json = serde_json::to_vec(&NoteFile {
            place: place.to_owned(),
            files: files.to_owned(),
            saved_ms: now_ms(),
            note: note.to_owned(),
        })
        .map_err(|error| CoreError::Storage {
            message: error.to_string(),
        })?;
        let _guard = self.lock();
        write_aside(&path, &json).map_err(storage)?;
        self.cap(&path);
        Ok(())
    }

    /// Deletes the oldest notes, by their files' times, until what's kept
    /// in all is within the count and the bytes; never `just_written`.
    /// Called with the lock held. Failures are logged: the next save tries
    /// again.
    fn cap(&self, just_written: &Path) {
        let mut all: Vec<(SystemTime, u64, PathBuf)> = Vec::new();
        let Ok(storages) = std::fs::read_dir(&self.dir) else {
            tracing::warn!("the plugin pages' notes couldn't be listed");
            return;
        };
        for storage in storages.flatten() {
            let Ok(files) = std::fs::read_dir(storage.path()) else {
                continue;
            };
            for file in files.flatten() {
                let Ok(metadata) = file.metadata() else {
                    continue;
                };
                let at = metadata.modified().unwrap_or(UNIX_EPOCH);
                all.push((at, metadata.len(), file.path()));
            }
        }
        let mut count = all.len();
        let mut bytes: u64 = all.iter().map(|(_, len, _)| len).sum();
        if count <= self.max_count && bytes <= self.max_bytes {
            return;
        }
        all.sort_by_key(|(at, _, _)| *at);
        let mut dropped = 0usize;
        for (_, len, path) in all {
            if count <= self.max_count && bytes <= self.max_bytes {
                break;
            }
            if path == just_written {
                continue;
            }
            match std::fs::remove_file(&path) {
                Ok(()) => {
                    count -= 1;
                    bytes -= len;
                    dropped += 1;
                }
                Err(error) => {
                    tracing::warn!(kind = ?error.kind(), "an old note couldn't be deleted");
                }
            }
        }
        tracing::info!(
            dropped,
            count,
            bytes,
            "the oldest notes went: too many kept"
        );
    }

    /// The note kept for `place`, if it was made with the files hashed
    /// `files` within [`NOTE_MAX_AGE`]. One that wasn't is deleted.
    pub(crate) fn load(
        &self,
        storage_id: &str,
        place: &str,
        files: &str,
    ) -> Result<Option<String>, CoreError> {
        let path = self.path(storage_id, place)?;
        let _guard = self.lock();
        let bytes = match std::fs::read(&path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(storage(error)),
        };
        let usable = match serde_json::from_slice::<NoteFile>(&bytes) {
            Ok(file) if file.place != place => Err("for another place"),
            Ok(file) if file.files != files => Err("for other files"),
            Ok(file) if !fresh(file.saved_ms) => Err("too old"),
            Ok(file) => Ok(file.note),
            Err(_) => Err("damaged"),
        };
        match usable {
            Ok(note) => Ok(Some(note)),
            Err(why) => {
                tracing::info!(why, "a page's note was dropped");
                remove_file(&path)?;
                Ok(None)
            }
        }
    }

    /// Deletes the note kept for `place`, if there is one.
    pub(crate) fn forget(&self, storage_id: &str, place: &str) -> Result<(), CoreError> {
        let path = self.path(storage_id, place)?;
        let _guard = self.lock();
        remove_file(&path)
    }

    /// Deletes every note of the storage `storage_id`.
    pub(crate) fn forget_storage(&self, storage_id: &str) -> Result<(), CoreError> {
        check_storage_id(storage_id)?;
        let dir = self.dir.join(storage_id);
        let _guard = self.lock();
        match std::fs::remove_dir_all(&dir) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(storage(error)),
        }
    }

    /// Deletes every note written more than [`NOTE_MAX_AGE`] ago (by its
    /// file's time, so nothing is read), what a write cut short left, and
    /// the folders left empty. Failures are logged: a note left behind is
    /// dropped when it's next asked for.
    pub(crate) fn prune(&self) {
        let began = Instant::now();
        let _guard = self.lock();
        let storages = match std::fs::read_dir(&self.dir) {
            Ok(storages) => storages,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return,
            Err(error) => {
                tracing::warn!(kind = ?error.kind(), "the plugin pages' notes couldn't be listed");
                return;
            }
        };
        let (mut kept, mut pruned) = (0usize, 0usize);
        for storage in storages.flatten() {
            let dir = storage.path();
            let Ok(files) = std::fs::read_dir(&dir) else {
                tracing::warn!("a storage's notes couldn't be listed");
                continue;
            };
            for file in files.flatten() {
                let path = file.path();
                // Every write is done under the lock, so a part file now is
                // one a quit or a crash cut short.
                let cut_short = path.extension().is_none_or(|ext| ext != "json");
                let old = file
                    .metadata()
                    .and_then(|metadata| metadata.modified())
                    .is_ok_and(|at| at.elapsed().is_ok_and(|age| age >= NOTE_MAX_AGE));
                if !cut_short && !old {
                    kept += 1;
                } else if let Err(error) = std::fs::remove_file(&path) {
                    tracing::warn!(kind = ?error.kind(), "an old note couldn't be deleted");
                } else {
                    pruned += 1;
                }
            }
            if std::fs::read_dir(&dir).is_ok_and(|mut left| left.next().is_none())
                && let Err(error) = std::fs::remove_dir(&dir)
            {
                tracing::debug!(kind = ?error.kind(), "an empty notes folder stays");
            }
        }
        tracing::info!(
            kept,
            pruned,
            after_ms = began.elapsed().as_millis() as u64,
            "the plugin pages' notes were pruned"
        );
    }

    fn path(&self, storage_id: &str, place: &str) -> Result<PathBuf, CoreError> {
        check_storage_id(storage_id)?;
        channel_of(place)?;
        let name = format!("{}.json", hex::encode(Sha256::digest(place.as_bytes())));
        Ok(self.dir.join(storage_id).join(name))
    }

    fn lock(&self) -> MutexGuard<'_, ()> {
        self.lock.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// The channel a note's place names: `channel:<id>`, the id as Rust
/// writes it, so one channel has one place → the id.
pub(crate) fn channel_of(place: &str) -> Result<i64, CoreError> {
    place
        .strip_prefix("channel:")
        .and_then(|digits| {
            let id = digits.parse::<i64>().ok()?;
            (id >= 0 && id.to_string() == digits).then_some(id)
        })
        .ok_or_else(|| invalid("a note's place is channel:<id>"))
}

/// A storage id as `origin::storage_id` makes it, `<plugin id>--<12 hex>`:
/// it names a folder, so nothing else passes.
pub(crate) fn check_storage_id(id: &str) -> Result<(), CoreError> {
    let fine = id.rsplit_once("--").is_some_and(|(plugin, hash)| {
        (1..=64).contains(&plugin.len())
            && plugin
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
            && hash.len() == 12
            && hash
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    });
    fine.then_some(())
        .ok_or_else(|| invalid("that isn't a plugin storage"))
}

/// Saved within [`NOTE_MAX_AGE`], and not in the future.
fn fresh(saved_ms: i64) -> bool {
    let age = now_ms().checked_sub(saved_ms);
    age.is_some_and(|age| age >= 0 && u128::from(age.unsigned_abs()) < NOTE_MAX_AGE.as_millis())
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| {
            i64::try_from(since.as_millis()).unwrap_or(i64::MAX)
        })
}

/// Writes `bytes` next to `path`, then renames it there.
fn write_aside(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let aside = path.with_extension("part");
    std::fs::write(&aside, bytes)?;
    std::fs::rename(&aside, path)
}

fn remove_file(path: &Path) -> Result<(), CoreError> {
    match std::fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(storage(error)),
    }
}

fn invalid(message: &str) -> CoreError {
    CoreError::InvalidInput {
        message: message.to_owned(),
    }
}

fn storage(error: std::io::Error) -> CoreError {
    CoreError::Storage {
        message: error.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const STORAGE: &str = "tickets--0123456789ab";

    // Fails if a place other than `channel:<digits>` passes, as a path or
    // a number it isn't.
    #[test]
    fn a_place_is_a_channel() {
        assert_eq!(channel_of("channel:42").unwrap(), 42);
        assert_eq!(channel_of("channel:9223372036854775807").unwrap(), i64::MAX);
        for bad in [
            "channel:",
            "channel:-1",
            "channel:+1",
            "channel:4 2",
            "channel:9223372036854775808",
            "channel:00000000000000000000042",
            "channel:042",
            "Channel:1",
            "activity:1",
            "channel:1/..",
        ] {
            assert!(channel_of(bad).is_err(), "{bad}");
        }
    }

    // Fails if a storage id that isn't `<plugin id>--<12 hex>` passes: it
    // names a folder.
    #[test]
    fn a_storage_id_is_checked() {
        for fine in [
            STORAGE,
            "a--000000000000",
            "a-b--0123456789ab",
            "a--b--0123456789ab",
        ] {
            assert!(check_storage_id(fine).is_ok(), "{fine}");
        }
        for bad in [
            "",
            "..",
            "../x",
            "--0123456789ab",
            "tickets--0123456789a",
            "tickets--0123456789abc",
            "tickets--0123456789AB",
            "tickets--0123456789a/",
            "tick.ets--0123456789ab",
            &format!("{}--0123456789ab", "a".repeat(65)),
        ] {
            assert!(check_storage_id(bad).is_err(), "{bad}");
        }
    }

    // Fails if a damaged note, or one written for another place, comes
    // back or stays on disk.
    #[test]
    fn a_damaged_note_is_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let notes = Notes::new(dir.path());
        notes.save(STORAGE, "channel:1", "f", "n").unwrap();
        let path = notes.path(STORAGE, "channel:1").unwrap();
        std::fs::write(&path, b"{\"place\":").unwrap();
        assert_eq!(notes.load(STORAGE, "channel:1", "f").unwrap(), None);
        assert!(!path.exists());

        notes.save(STORAGE, "channel:2", "f", "n").unwrap();
        std::fs::copy(notes.path(STORAGE, "channel:2").unwrap(), &path).unwrap();
        assert_eq!(notes.load(STORAGE, "channel:1", "f").unwrap(), None);
        assert!(!path.exists());
        assert_eq!(
            notes.load(STORAGE, "channel:2", "f").unwrap().as_deref(),
            Some("n")
        );
    }

    /// Sets the time `place`'s note was written, `minutes` ago.
    fn written_ago(notes: &Notes, storage: &str, place: &str, minutes: u64) {
        let file = std::fs::File::options()
            .write(true)
            .open(notes.path(storage, place).unwrap())
            .unwrap();
        file.set_modified(SystemTime::now() - Duration::from_secs(minutes * 60))
            .unwrap();
    }

    // Fails if notes pile up past the count or the bytes kept in all, across
    // storages, or if the cap deletes anything but the oldest, or the note
    // just written.
    #[test]
    fn notes_in_all_are_capped_oldest_first() {
        const OTHER: &str = "maps--0123456789ab";
        let dir = tempfile::tempdir().unwrap();
        let notes = Notes::with_limits(dir.path(), 3, 10_000);
        notes.save(STORAGE, "channel:1", "f", "one").unwrap();
        notes.save(OTHER, "channel:2", "f", "two").unwrap();
        notes.save(STORAGE, "channel:3", "f", "three").unwrap();
        written_ago(&notes, STORAGE, "channel:1", 30);
        written_ago(&notes, OTHER, "channel:2", 50);
        written_ago(&notes, STORAGE, "channel:3", 10);
        notes.save(STORAGE, "channel:4", "f", "four").unwrap();
        let left = |storage, place| notes.load(storage, place, "f").unwrap();
        assert_eq!(left(OTHER, "channel:2"), None);
        assert_eq!(left(STORAGE, "channel:1").as_deref(), Some("one"));
        assert_eq!(left(STORAGE, "channel:3").as_deref(), Some("three"));
        assert_eq!(left(STORAGE, "channel:4").as_deref(), Some("four"));

        // By bytes: each file here is about 90 bytes.
        let dir = tempfile::tempdir().unwrap();
        let notes = Notes::with_limits(dir.path(), 100, 250);
        notes.save(STORAGE, "channel:1", "f", "one").unwrap();
        notes.save(STORAGE, "channel:2", "f", "two").unwrap();
        written_ago(&notes, STORAGE, "channel:1", 5);
        written_ago(&notes, STORAGE, "channel:2", 50);
        notes
            .save(OTHER, "channel:3", "f", &"x".repeat(100))
            .unwrap();
        assert_eq!(left_in(&notes, STORAGE, "channel:2"), None);
        assert_eq!(
            left_in(&notes, STORAGE, "channel:1").as_deref(),
            Some("one")
        );
        assert!(left_in(&notes, OTHER, "channel:3").is_some());

        // One note bigger than all of it stays: it was just written.
        let dir = tempfile::tempdir().unwrap();
        let notes = Notes::with_limits(dir.path(), 100, 50);
        notes
            .save(STORAGE, "channel:1", "f", &"x".repeat(100))
            .unwrap();
        assert!(left_in(&notes, STORAGE, "channel:1").is_some());
    }

    fn left_in(notes: &Notes, storage: &str, place: &str) -> Option<String> {
        notes.load(storage, place, "f").unwrap()
    }

    // Fails if a note's write leaves its part file, or isn't readable whole
    // once it's done.
    #[test]
    fn a_note_is_written_aside_then_renamed() {
        let dir = tempfile::tempdir().unwrap();
        let notes = Notes::new(dir.path());
        notes.save(STORAGE, "channel:1", "f", "first").unwrap();
        notes.save(STORAGE, "channel:1", "f", "second").unwrap();
        let names: Vec<_> = std::fs::read_dir(dir.path().join("notes").join(STORAGE))
            .unwrap()
            .flatten()
            .map(|entry| entry.file_name().into_string().unwrap())
            .collect();
        assert_eq!(
            names,
            [format!(
                "{}.json",
                hex::encode(Sha256::digest(b"channel:1"))
            )]
        );
        assert_eq!(
            notes.load(STORAGE, "channel:1", "f").unwrap().as_deref(),
            Some("second")
        );
    }
}
