//! Permission sets by name. JavaScript never does arithmetic on a
//! `PermissionSet`'s bits (a JavaScript number keeps 53 of the 64, and
//! `ADMINISTRATOR` is bit 63): it asks for the names a set holds and gets a
//! changed set back from these.
//!
//! The names are the `bitflags` names in `opencord_common::permissions`
//! (`VIEW_CHANNEL` … `ADMINISTRATOR`).
//!
//! **Keeping bits the phone doesn't know.** A server newer than this build
//! may set bits that have no name here. `permission_names` can't name them,
//! so a set built from names alone (`permission_set`) would drop them, and
//! saving it would take them away. A page that edits a role's or an
//! overwrite's set therefore sends `permission_set_with(current, add,
//! remove)`: the set it read, with only the names the user touched changed.
//! `permission_set` is for a set made from nothing (a new role or overwrite).

use opencord_common::permissions::Permissions;

use crate::MobileError;
use crate::convert::{permission_bits, permission_set_of};
use crate::types::PermissionSet;

/// More names than any set can hold several times over: a longer list is
/// refused, not read.
const NAMES_MAX: usize = 256;

/// The names of the known permissions in `set`, in the order
/// `permissions.rs` declares them. Bits without a name aren't listed (they
/// stay in the set; see the module's comment).
#[uniffi::export]
pub fn permission_names(set: PermissionSet) -> Result<Vec<String>, MobileError> {
    let bits = flags(permission_bits(&set)?);
    Ok(bits.iter_names().map(|(name, _)| name.to_owned()).collect())
}

/// The set holding exactly the permissions named; an unknown name is
/// refused, never skipped.
#[uniffi::export]
pub fn permission_set(names: Vec<String>) -> Result<PermissionSet, MobileError> {
    Ok(set_of(named(&names)?))
}

/// `base` with the `add` names set and the `remove` names cleared, every
/// other bit kept as it was, those without a name too. A name in both
/// lists is refused.
#[uniffi::export]
pub fn permission_set_with(
    base: PermissionSet,
    add: Vec<String>,
    remove: Vec<String>,
) -> Result<PermissionSet, MobileError> {
    let base = flags(permission_bits(&base)?);
    let add = named(&add)?;
    let remove = named(&remove)?;
    if let Some((name, _)) = add.intersection(remove).iter_names().next() {
        return Err(invalid(format!("{name} is both added and removed")));
    }
    // On the raw bits: `from_bits_retain` above keeps the unknown ones.
    Ok(set_of(base.union(add).difference(remove)))
}

/// Every bit, known or not.
fn flags(bits: i64) -> Permissions {
    Permissions::from_bits_retain(u64::from_ne_bytes(bits.to_ne_bytes()))
}

fn set_of(flags: Permissions) -> PermissionSet {
    permission_set_of(i64::from_ne_bytes(flags.bits().to_ne_bytes()))
}

fn named(names: &[String]) -> Result<Permissions, MobileError> {
    if names.len() > NAMES_MAX {
        return Err(invalid(format!(
            "{} permission names, more than {NAMES_MAX}",
            names.len()
        )));
    }
    names.iter().try_fold(Permissions::empty(), |set, name| {
        Permissions::from_name(name)
            .map(|flag| set | flag)
            .ok_or_else(|| invalid(format!("not a permission: {name:?}")))
    })
}

fn invalid(message: String) -> MobileError {
    MobileError::InvalidInput { message }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(bits: i64) -> PermissionSet {
        PermissionSet {
            bits: bits.to_string(),
        }
    }

    fn names(list: &[&str]) -> Vec<String> {
        list.iter().map(|&name| name.to_owned()).collect()
    }

    /// Written out, not read from `bitflags`, so a renamed, moved or new
    /// permission fails here until JavaScript's list (Task 3) follows.
    const EVERY_NAME: [&str; 35] = [
        "VIEW_CHANNEL",
        "SEND_MESSAGES",
        "READ_HISTORY",
        "MANAGE_MESSAGES",
        "MANAGE_CHANNELS",
        "MANAGE_ROLES",
        "KICK_MEMBERS",
        "BAN_MEMBERS",
        "CREATE_INVITE",
        "MANAGE_SERVER",
        "ATTACH_FILES",
        "MENTION_EVERYONE",
        "CHANGE_NICKNAME",
        "MANAGE_NICKNAMES",
        "SEND_VOICE_MESSAGES",
        "MANAGE_PLUGINS",
        "CONNECT",
        "SPEAK",
        "VIDEO",
        "SCREENSHARE",
        "MUTE_MEMBERS",
        "DEAFEN_MEMBERS",
        "MOVE_MEMBERS",
        "PRIORITY_SPEAKER",
        "USE_VOICE_ACTIVITY",
        "USE_SOUNDBOARD",
        "USE_EXTERNAL_SOUNDS",
        "MANAGE_SOUNDBOARD",
        "MUSIC_ADD",
        "MUSIC_CONTROL",
        "MUSIC_MANAGE_QUEUE",
        "MUSIC_MANAGE",
        "MUSIC_ALL_LOCAL_SONGS",
        "START_ACTIVITIES",
        "ADMINISTRATOR",
    ];

    // Fails if a name isn't the bitflags name of its bit, the order isn't
    // `permissions.rs`'s, or names and sets don't turn into each other
    // exactly (bit 63 among them).
    #[test]
    fn permission_names_are_the_bitflags_names() {
        let all = permission_set(names(&EVERY_NAME)).unwrap();
        assert_eq!(
            all,
            set(i64::from_ne_bytes(Permissions::all().bits().to_ne_bytes()))
        );
        assert_eq!(permission_names(all).unwrap(), EVERY_NAME);
        assert_eq!(permission_names(set(i64::MIN)).unwrap(), ["ADMINISTRATOR"]);
        assert_eq!(
            permission_set(names(&["ADMINISTRATOR", "VIEW_CHANNEL"])).unwrap(),
            set(i64::MIN | 1)
        );
        assert_eq!(
            permission_set(names(&["START_ACTIVITIES"])).unwrap(),
            set(1 << 33)
        );
        assert_eq!(permission_set(Vec::new()).unwrap(), set(0));
        assert_eq!(permission_names(set(0)).unwrap(), Vec::<String>::new());
    }

    // Fails if a bit the phone has no name for (bit 40 here) is listed as a
    // name, or dropped when the set is changed by name: saving a role from
    // the phone would strip a permission a newer server gave it.
    #[test]
    fn a_changed_set_keeps_the_bits_it_does_not_touch() {
        let unknown = 1_i64 << 40;
        let base = set(i64::MIN | unknown | 1 << 33);
        assert_eq!(
            permission_names(base.clone()).unwrap(),
            ["START_ACTIVITIES", "ADMINISTRATOR"]
        );

        let changed = permission_set_with(
            base.clone(),
            names(&["SEND_MESSAGES"]),
            names(&["START_ACTIVITIES"]),
        )
        .unwrap();
        assert_eq!(changed, set(i64::MIN | unknown | 1 << 1));

        let dropped_admin =
            permission_set_with(base.clone(), Vec::new(), names(&["ADMINISTRATOR"])).unwrap();
        assert_eq!(dropped_admin, set(unknown | 1 << 33));

        // Adding what is there or removing what isn't changes nothing.
        assert_eq!(
            permission_set_with(
                base.clone(),
                names(&["ADMINISTRATOR"]),
                names(&["VIEW_CHANNEL"])
            )
            .unwrap(),
            base
        );
    }

    // Fails if an unknown name, a name both added and removed, an endless
    // list or a set that isn't one is skipped or guessed at instead of
    // refused.
    #[test]
    fn a_bad_name_or_set_is_refused() {
        let refused = |result: Result<PermissionSet, MobileError>, what: &str| match result {
            Err(MobileError::InvalidInput { message }) => {
                assert!(message.contains(what), "{message:?} doesn't say {what:?}");
            }
            other => panic!("{what}: {other:?}"),
        };
        refused(
            permission_set(names(&["VIEW_CHANNEL", "view_channel"])),
            "not a permission: \"view_channel\"",
        );
        refused(
            permission_set(names(&["DEFAULT_EVERYONE"])),
            "not a permission",
        );
        refused(
            permission_set_with(set(0), names(&["SPEAK"]), names(&["SPEAK"])),
            "SPEAK is both added and removed",
        );
        refused(
            permission_set_with(set(0), Vec::new(), names(&["NOPE"])),
            "not a permission",
        );
        refused(
            permission_set(vec!["SPEAK".to_owned(); NAMES_MAX + 1]),
            "more than",
        );
        refused(
            permission_set_with(
                PermissionSet {
                    bits: "1.5".to_owned(),
                },
                Vec::new(),
                Vec::new(),
            ),
            "permission set",
        );
        assert!(matches!(
            permission_names(PermissionSet {
                bits: "x".to_owned()
            }),
            Err(MobileError::InvalidInput { .. })
        ));
    }
}
