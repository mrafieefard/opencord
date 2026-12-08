//! What every answer to a page carries (web apps plan, Global Constraints):
//! the content policy, `nosniff`, and its content type.

use opencord_plugins::manifest::FRAME_PREFIX;

/// The content policy for a page whose domains (approved and agreed to)
/// are `domains`: each as `https://d` in the image, media, font and
/// connect sources, plus `wss://d` in connect. An entry with
/// [`FRAME_PREFIX`] is only a frame source. Scripts only from the package,
/// plus WebAssembly.
pub(crate) fn content_policy(domains: &[String]) -> String {
    let reached = || domains.iter().filter(|d| !d.starts_with(FRAME_PREFIX));
    let https: Vec<String> = reached().map(|d| format!("https://{d}")).collect();
    let wss: Vec<String> = reached().map(|d| format!("wss://{d}")).collect();
    let framed: Vec<String> = domains
        .iter()
        .filter_map(|d| d.strip_prefix(FRAME_PREFIX))
        .map(|d| format!("https://{d}"))
        .collect();
    let with = |base: &str, extra: &[String]| {
        let mut parts = vec![base.to_owned()];
        parts.extend(extra.iter().cloned());
        parts.join(" ")
    };
    let connect: Vec<String> = https.iter().chain(&wss).cloned().collect();
    [
        "default-src 'none'".to_owned(),
        "script-src 'self' 'wasm-unsafe-eval'".to_owned(),
        "style-src 'self' 'unsafe-inline'".to_owned(),
        with("img-src 'self' data: blob:", &https),
        with("media-src 'self' data: blob:", &https),
        with("font-src 'self' data:", &https),
        with("connect-src 'self'", &connect),
        "worker-src 'self'".to_owned(),
        if framed.is_empty() {
            "frame-src 'none'".to_owned()
        } else {
            format!("frame-src {}", framed.join(" "))
        },
        "child-src 'none'".to_owned(),
        "object-src 'none'".to_owned(),
        "form-action 'none'".to_owned(),
        "base-uri 'none'".to_owned(),
        "manifest-src 'none'".to_owned(),
        "frame-ancestors 'none'".to_owned(),
    ]
    .join("; ")
}

/// The type a package file under `web/` is served with, by its extension.
pub(crate) fn content_type(path: &str) -> &'static str {
    let extension = path
        .rsplit_once('.')
        .map(|(_, extension)| extension.to_ascii_lowercase())
        .unwrap_or_default();
    match extension.as_str() {
        "html" => "text/html; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "js" | "mjs" => "text/javascript; charset=utf-8",
        "json" => "application/json",
        "wasm" => "application/wasm",
        "svg" => "image/svg+xml",
        other => media_by_extension(other).unwrap_or(OCTET_STREAM),
    }
}

pub(crate) const OCTET_STREAM: &str = "application/octet-stream";

/// An image, audio, video or font type by extension; never a type the
/// browser runs or styles. SVG isn't one: it can hold scripts.
fn media_by_extension(extension: &str) -> Option<&'static str> {
    Some(match extension {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "woff2" => "font/woff2",
        "woff" => "font/woff",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "ogg" => "audio/ogg",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "m4a" => "audio/mp4",
        "mp4" => "video/mp4",
        "webm" => "video/webm",
        _ => return None,
    })
}

/// The type an Opencord path (`/_opencord/…`) answers with: an image,
/// audio, video or font type from the bytes, else from `name`'s
/// extension, else plain data. Nothing the browser would run or style.
pub(crate) fn media_type(bytes: &[u8], name: &str) -> &'static str {
    sniff(bytes)
        .or_else(|| {
            let extension = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase())?;
            media_by_extension(&extension)
        })
        .unwrap_or(OCTET_STREAM)
}

/// An image, audio, video or font type from a file's first bytes.
pub(crate) fn sniff(bytes: &[u8]) -> Option<&'static str> {
    let starts = |prefix: &[u8]| bytes.starts_with(prefix);
    let at = |offset: usize, tag: &[u8]| bytes.get(offset..offset + tag.len()) == Some(tag);
    Some(if starts(b"\x89PNG\r\n\x1a\n") {
        "image/png"
    } else if starts(b"\xff\xd8\xff") {
        "image/jpeg"
    } else if starts(b"GIF87a") || starts(b"GIF89a") {
        "image/gif"
    } else if starts(b"RIFF") && at(8, b"WEBP") {
        "image/webp"
    } else if starts(b"RIFF") && at(8, b"WAVE") {
        "audio/wav"
    } else if starts(b"OggS") {
        "audio/ogg"
    } else if starts(b"ID3") || (bytes.len() > 1 && bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0) {
        "audio/mpeg"
    } else if at(4, b"ftyp") {
        if at(8, b"M4A ") {
            "audio/mp4"
        } else {
            "video/mp4"
        }
    } else if starts(b"\x1a\x45\xdf\xa3") {
        "video/webm"
    } else if starts(b"wOF2") {
        "font/woff2"
    } else if starts(b"wOFF") {
        "font/woff"
    } else if starts(b"\x00\x01\x00\x00") || starts(b"true") {
        "font/ttf"
    } else if starts(b"OTTO") {
        "font/otf"
    } else {
        return None;
    })
}

/// The headers of every answer to a page: its policy, `nosniff`, its type.
pub(crate) fn headers(policy: &str, content_type: &str) -> Vec<(String, String)> {
    vec![
        ("Content-Security-Policy".to_owned(), policy.to_owned()),
        ("X-Content-Type-Options".to_owned(), "nosniff".to_owned()),
        ("Content-Type".to_owned(), content_type.to_owned()),
        ("Cache-Control".to_owned(), "no-store".to_owned()),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn media_comes_from_bytes_or_extension_and_nothing_else() {
        assert_eq!(media_type(b"\x89PNG\r\n\x1a\n..", "x.js"), "image/png");
        assert_eq!(media_type(b"....ftypM4A ", "x"), "audio/mp4");
        assert_eq!(media_type(b"....ftypisom", "x"), "video/mp4");
        assert_eq!(media_type(b"alert(1)", "x.png"), "image/png");
        assert_eq!(media_type(b"alert(1)", "x.js"), OCTET_STREAM);
        assert_eq!(media_type(b"<svg onload=x>", "x.svg"), OCTET_STREAM);
        assert_eq!(media_type(b"body{}", "x.css"), OCTET_STREAM);
        assert_eq!(media_type(b"<html>", "x.html"), OCTET_STREAM);
    }
}
