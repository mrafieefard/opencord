//! The version of the system this runs on, and whether a release's build
//! starts on it. Only macOS has a minimum: an app built for a newer macOS
//! than the Mac's doesn't start there, so it must never replace one that
//! does.

use std::fmt;

/// A system version such as `15`, `15.0` or `14.7.1`. Parts that are left
/// out are zero, so `15` and `15.0` are the same version.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct SystemVersion([u32; 3]);

impl SystemVersion {
    /// Reads one to three numbers with dots between them; anything else is
    /// `None`.
    pub fn parse(text: &str) -> Option<Self> {
        let mut parts = [0; 3];
        for (at, part) in text.trim().split('.').enumerate() {
            if part.is_empty() || !part.bytes().all(|byte| byte.is_ascii_digit()) {
                return None;
            }
            *parts.get_mut(at)? = part.parse().ok()?;
        }
        Some(Self(parts))
    }

    /// The version running now. `None` on systems whose builds have no
    /// minimum, and when macOS doesn't say.
    pub fn current() -> Option<Self> {
        Self::parse(&product_version()?)
    }
}

impl fmt::Display for SystemVersion {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let [major, minor, patch] = self.0;
        write!(f, "{major}.{minor}")?;
        if patch != 0 {
            write!(f, ".{patch}")?;
        }
        Ok(())
    }
}

/// `kern.osproductversion`, such as `15.8.1`. Unlike running `sw_vers`, it
/// works inside the app's sandbox.
#[cfg(target_os = "macos")]
fn product_version() -> Option<String> {
    let mut buffer = [0_u8; 32];
    let mut length = buffer.len();
    // SAFETY: the name ends with a NUL, `length` is the buffer's size, and
    // nothing is written past it. No new value is set.
    let result = unsafe {
        libc::sysctlbyname(
            c"kern.osproductversion".as_ptr(),
            buffer.as_mut_ptr().cast(),
            &mut length,
            std::ptr::null_mut(),
            0,
        )
    };
    if result != 0 {
        return None;
    }
    let text = buffer.get(..length)?.split(|byte| *byte == 0).next()?;
    String::from_utf8(text.to_vec()).ok()
}

#[cfg(not(target_os = "macos"))]
fn product_version() -> Option<String> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(text: &str) -> SystemVersion {
        SystemVersion::parse(text).unwrap()
    }

    #[test]
    fn versions_compare_by_number_and_missing_parts_are_zero() {
        assert_eq!(v("15"), v("15.0"));
        assert_eq!(v("15.0"), v("15.0.0"));
        assert!(v("15.10") > v("15.9"));
        assert!(v("14.7.1") < v("15.0"));
        assert!(v("26.1") > v("15.8.1"));
    }

    #[test]
    fn what_is_not_a_version_is_refused() {
        for text in [
            "",
            "15.",
            ".0",
            "15.0.0.1",
            "15.x",
            "-15",
            "+15",
            "99999999999",
        ] {
            assert_eq!(SystemVersion::parse(text), None, "{text:?}");
        }
    }

    #[test]
    fn a_version_is_said_as_apple_says_it() {
        assert_eq!(v("15").to_string(), "15.0");
        assert_eq!(v("14.7.1").to_string(), "14.7.1");
    }

    /// Fails if macOS stops answering, which would let every build through.
    #[cfg(target_os = "macos")]
    #[test]
    fn macos_says_its_version() {
        let said = std::process::Command::new("sw_vers")
            .arg("-productVersion")
            .output()
            .unwrap();
        let said = String::from_utf8(said.stdout).unwrap();
        assert_eq!(SystemVersion::current(), Some(v(&said)));
    }
}
