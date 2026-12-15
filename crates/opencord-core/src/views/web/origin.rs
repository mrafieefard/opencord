//! A plugin page's private origin (web apps design §6): the scheme, the
//! host that is also its storage's name, and reading the URLs the engine
//! asks for.

use sha2::{Digest, Sha256};

/// The private scheme every plugin page is served on.
pub(crate) const SCHEME: &str = "opencord-plugin";
/// Where the core answers its own paths in a page's origin.
pub(crate) const OPENCORD_PREFIX: &str = "/_opencord/";

/// `<plugin id>--<first 12 hex of SHA-256 of the server key>`: the origin's
/// host, and the name of its storage. Two plugins, or one plugin on two
/// servers, never share one.
pub(crate) fn storage_id(plugin_id: &str, server_key: &str) -> String {
    let hash = hex::encode(Sha256::digest(server_key.as_bytes()));
    format!("{plugin_id}--{}", &hash[..12])
}

/// `opencord-plugin://<host>`.
pub(crate) fn origin(host: &str) -> String {
    format!("{SCHEME}://{host}")
}

/// The page's first URL: the package path `web/<p>` is served at `/<p>`.
/// `None` for an entry outside `web/`.
pub(crate) fn entry_url(host: &str, entry: &str) -> Option<String> {
    let path = entry.strip_prefix("web/")?;
    Some(format!("{}/{path}", origin(host)))
}

/// A URL the engine asked for, split up. The path is percent-decoded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Asked {
    pub host: String,
    /// Starts with `/`.
    pub path: String,
    /// What follows `?`, still encoded; empty for none.
    pub query: String,
}

/// Reads `opencord-plugin://<host>/<path>[?query][#fragment]`. `None` for
/// another scheme, a path that doesn't decode to UTF-8, or one holding a
/// NUL or a backslash.
pub(crate) fn read_url(url: &str) -> Option<Asked> {
    let rest = url.strip_prefix(SCHEME)?.strip_prefix("://")?;
    let rest = rest.split('#').next().unwrap_or_default();
    let (host, path_and_query) = match rest.find('/') {
        Some(at) => (&rest[..at], &rest[at..]),
        None => (rest, "/"),
    };
    let (path, query) = match path_and_query.split_once('?') {
        Some((path, query)) => (path, query),
        None => (path_and_query, ""),
    };
    let path = percent_decode(path)?;
    if path.contains('\0') || path.contains('\\') {
        return None;
    }
    Some(Asked {
        host: host.to_ascii_lowercase(),
        path,
        query: query.to_owned(),
    })
}

/// The value of `name` in an encoded query, decoded.
pub(crate) fn query_value(query: &str, name: &str) -> Option<String> {
    query.split('&').find_map(|pair| {
        let (key, value) = pair.split_once('=')?;
        (key == name)
            .then(|| percent_decode(&value.replace('+', " ")))
            .flatten()
    })
}

/// `%XX` sequences to bytes, the result as UTF-8; `None` for a bad escape
/// or bytes that aren't UTF-8.
pub(crate) fn percent_decode(text: &str) -> Option<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = bytes.get(i + 1..i + 3)?;
            let value = u8::from_str_radix(std::str::from_utf8(hex).ok()?, 16).ok()?;
            out.push(value);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// `text` as a URL query value: every byte but the unreserved ones as `%XX`.
pub(crate) fn percent_encode(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            out.push(char::from(byte));
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn urls_are_read_and_decoded() {
        let asked = read_url("opencord-plugin://Tickets--abc/a%20b/c.js?x=1#top").unwrap();
        assert_eq!(asked.host, "tickets--abc");
        assert_eq!(asked.path, "/a b/c.js");
        assert_eq!(asked.query, "x=1");
        assert_eq!(read_url("opencord-plugin://h").unwrap().path, "/");
        assert!(read_url("https://h/a").is_none());
        assert!(read_url("opencord-plugin://h/%ff").is_none());
        assert!(read_url("opencord-plugin://h/%2").is_none());
        assert!(read_url("opencord-plugin://h/a%00b").is_none());
        assert!(read_url("opencord-plugin://h/a%5cb").is_none());
        assert_eq!(
            query_value("url=https%3A%2F%2Fx.org%2Fa%2Bb&v=1", "url").as_deref(),
            Some("https://x.org/a+b")
        );
        assert_eq!(
            entry_url("h", "web/index.html").unwrap(),
            "opencord-plugin://h/index.html"
        );
        assert!(entry_url("h", "client/main.luau").is_none());
    }
}
