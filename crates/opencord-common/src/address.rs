//! Server addresses, certificate fingerprints, invite links
//! (`opencord://host:port/invite/CODE#fp=SHA256HEX`) and owner links
//! (`opencord://host:port?claim=TOKEN#fp=SHA256HEX`). Without a port,
//! `opencord://` means 7710 and `opencords://` 443, where a server with a
//! domain and a public certificate is reached.

use std::fmt;

pub const DEFAULT_PORT: u16 = 7710;
/// What `opencords://` links default to: HTTPS's port.
pub const SECURE_PORT: u16 = 443;
pub const INVITE_CODE_MAX_LEN: usize = 32;
pub const CLAIM_TOKEN_MAX_LEN: usize = 128;
/// SHA-256 of the server's DER-encoded TLS certificate.
pub type Fingerprint = [u8; 32];

const SCHEME: &str = "opencord://";
const SECURE_SCHEME: &str = "opencords://";

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum AddressError {
    #[error("the address has no host")]
    MissingHost,
    #[error("the host is not valid; IPv6 addresses need brackets, like [::1]:7710")]
    InvalidHost,
    #[error("the port is not a number between 1 and 65535")]
    InvalidPort,
    #[error("links start with opencord:// or opencords://")]
    InvalidScheme,
    #[error("the link is not an invite link")]
    NotAnInvite,
    #[error("the invite code must be 1 to 32 letters or digits")]
    InvalidCode,
    #[error("the fingerprint must be 64 hexadecimal characters")]
    InvalidFingerprint,
    #[error("the owner claim in the link is not valid")]
    InvalidClaim,
}

/// `host` or `host:port`; IPv6 hosts use brackets (`[::1]:7710`).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct ServerAddress {
    /// Lowercase, without brackets.
    pub host: String,
    pub port: u16,
}

impl ServerAddress {
    pub fn parse(input: &str) -> Result<Self, AddressError> {
        Self::parse_or(input, DEFAULT_PORT)
    }

    /// `opencord://host[:port]` or `opencords://host[:port]`, with or
    /// without a slash at the end.
    pub fn parse_link(input: &str) -> Result<Self, AddressError> {
        let (rest, port) = strip_scheme(input.trim()).ok_or(AddressError::InvalidScheme)?;
        let authority = rest.strip_suffix('/').unwrap_or(rest);
        if authority.contains('/') {
            return Err(AddressError::NotAnInvite);
        }
        Self::parse_or(authority, port)
    }

    /// `port` when the input has none.
    fn parse_or(input: &str, default_port: u16) -> Result<Self, AddressError> {
        let input = input.trim();
        let (host, port) = match input.strip_prefix('[') {
            Some(bracketed) => {
                let (host, after) = bracketed.split_once(']').ok_or(AddressError::InvalidHost)?;
                let port = match after {
                    "" => None,
                    _ => Some(after.strip_prefix(':').ok_or(AddressError::InvalidPort)?),
                };
                (host, port)
            }
            None => match input.split_once(':') {
                Some((host, port)) => (host, Some(port)),
                None => (input, None),
            },
        };
        if host.is_empty() {
            return Err(AddressError::MissingHost);
        }
        if host
            .chars()
            .any(|c| c.is_whitespace() || "/?#@[]".contains(c))
        {
            return Err(AddressError::InvalidHost);
        }
        let port = match port {
            None => default_port,
            Some(port) => port
                .parse::<u16>()
                .ok()
                .filter(|port| *port != 0)
                .ok_or(AddressError::InvalidPort)?,
        };
        Ok(Self {
            host: host.to_ascii_lowercase(),
            port,
        })
    }
}

impl ServerAddress {
    /// The host as a link writes it: IPv6 in brackets.
    fn link_host(&self) -> String {
        if self.host.contains(':') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        }
    }
}

impl fmt::Display for ServerAddress {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}:{}", self.link_host(), self.port)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InviteLink {
    pub address: ServerAddress,
    pub code: String,
    pub fingerprint: Option<Fingerprint>,
}

impl InviteLink {
    pub fn parse(input: &str) -> Result<Self, AddressError> {
        let (rest, default_port) = strip_scheme(input.trim()).ok_or(AddressError::InvalidScheme)?;
        let (main, fragment) = match rest.split_once('#') {
            Some((main, fragment)) => (main, Some(fragment)),
            None => (rest, None),
        };
        let (authority, path) = main.split_once('/').ok_or(AddressError::NotAnInvite)?;
        let code = path
            .strip_prefix("invite/")
            .ok_or(AddressError::NotAnInvite)?;
        if !is_valid_invite_code(code) {
            return Err(AddressError::InvalidCode);
        }
        let fingerprint = fragment.map(fragment_fingerprint).transpose()?;
        Ok(Self {
            address: ServerAddress::parse_or(authority, default_port)?,
            code: code.to_owned(),
            fingerprint,
        })
    }
}

impl fmt::Display for InviteLink {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write_server(f, &self.address)?;
        write!(f, "/invite/{}", self.code)?;
        write_fingerprint(f, self.fingerprint.as_ref())
    }
}

/// The link a server without an owner prints: whoever adds the server with
/// it becomes the owner.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnerLink {
    pub address: ServerAddress,
    /// The one-time claim token.
    pub claim_token: String,
    pub fingerprint: Option<Fingerprint>,
}

impl OwnerLink {
    /// `opencord://host[:port]?claim=TOKEN[#fp=SHA256HEX]`, with or without
    /// a slash before the `?` (some systems add one). `None` for a link
    /// that carries no claim.
    pub fn parse(input: &str) -> Result<Option<Self>, AddressError> {
        let (rest, default_port) = strip_scheme(input.trim()).ok_or(AddressError::InvalidScheme)?;
        let (rest, fragment) = match rest.split_once('#') {
            Some((rest, fragment)) => (rest, Some(fragment)),
            None => (rest, None),
        };
        let Some((authority, query)) = rest.split_once('?') else {
            return Ok(None);
        };
        let Some(claim_token) = query.strip_prefix("claim=") else {
            return Ok(None);
        };
        if !is_valid_claim_token(claim_token) {
            return Err(AddressError::InvalidClaim);
        }
        let authority = authority.strip_suffix('/').unwrap_or(authority);
        if authority.contains('/') {
            return Err(AddressError::InvalidClaim);
        }
        Ok(Some(Self {
            address: ServerAddress::parse_or(authority, default_port)?,
            claim_token: claim_token.to_owned(),
            fingerprint: fragment.map(fragment_fingerprint).transpose()?,
        }))
    }
}

impl fmt::Display for OwnerLink {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write_server(f, &self.address)?;
        write!(f, "?claim={}", self.claim_token)?;
        write_fingerprint(f, self.fingerprint.as_ref())
    }
}

/// The scheme and authority: the port only when the scheme doesn't imply it.
fn write_server(f: &mut fmt::Formatter<'_>, address: &ServerAddress) -> fmt::Result {
    let host = address.link_host();
    match address.port {
        DEFAULT_PORT => write!(f, "{SCHEME}{host}"),
        SECURE_PORT => write!(f, "{SECURE_SCHEME}{host}"),
        port => write!(f, "{SCHEME}{host}:{port}"),
    }
}

fn write_fingerprint(f: &mut fmt::Formatter<'_>, fingerprint: Option<&Fingerprint>) -> fmt::Result {
    match fingerprint {
        Some(fingerprint) => write!(f, "#fp={}", format_fingerprint(fingerprint)),
        None => Ok(()),
    }
}

fn fragment_fingerprint(fragment: &str) -> Result<Fingerprint, AddressError> {
    fragment
        .strip_prefix("fp=")
        .ok_or(AddressError::InvalidFingerprint)
        .and_then(parse_fingerprint)
}

/// 1 to 128 ASCII letters or digits.
pub fn is_valid_claim_token(token: &str) -> bool {
    (1..=CLAIM_TOKEN_MAX_LEN).contains(&token.len())
        && token.bytes().all(|byte| byte.is_ascii_alphanumeric())
}

/// Whether `input` starts as an Opencord link does.
pub fn is_link(input: &str) -> bool {
    strip_scheme(input.trim()).is_some()
}

/// What follows `opencord://` or `opencords://` (in any case), with the
/// port that scheme stands for.
fn strip_scheme(input: &str) -> Option<(&str, u16)> {
    [(SECURE_SCHEME, SECURE_PORT), (SCHEME, DEFAULT_PORT)]
        .into_iter()
        .find_map(|(scheme, port)| {
            let head = input.get(..scheme.len())?;
            head.eq_ignore_ascii_case(scheme)
                .then(|| (&input[scheme.len()..], port))
        })
}

/// 1 to 32 ASCII letters or digits.
pub fn is_valid_invite_code(code: &str) -> bool {
    (1..=INVITE_CODE_MAX_LEN).contains(&code.len())
        && code.bytes().all(|byte| byte.is_ascii_alphanumeric())
}

/// Lowercase hex.
pub fn format_fingerprint(fingerprint: &Fingerprint) -> String {
    hex::encode(fingerprint)
}

/// Accepts upper- or lowercase hex, optionally separated by colons.
pub fn parse_fingerprint(input: &str) -> Result<Fingerprint, AddressError> {
    let digits: String = input.trim().chars().filter(|c| *c != ':').collect();
    let mut fingerprint = [0; 32];
    hex::decode_to_slice(digits, &mut fingerprint).map_err(|_| AddressError::InvalidFingerprint)?;
    Ok(fingerprint)
}

#[cfg(test)]
mod tests {
    use super::*;

    const FP_HEX: &str = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff";

    fn address(host: &str, port: u16) -> ServerAddress {
        ServerAddress {
            host: host.to_owned(),
            port,
        }
    }

    #[test]
    fn parses_host_and_port() {
        assert_eq!(
            ServerAddress::parse("Chat.Example.com:8000").unwrap(),
            address("chat.example.com", 8000)
        );
        assert_eq!(
            ServerAddress::parse(" 10.0.0.5 ").unwrap(),
            address("10.0.0.5", DEFAULT_PORT)
        );
    }

    #[test]
    fn parses_bracketed_ipv6() {
        assert_eq!(
            ServerAddress::parse("[::1]:9000").unwrap(),
            address("::1", 9000)
        );
        assert_eq!(
            ServerAddress::parse("[fe80::1]").unwrap(),
            address("fe80::1", DEFAULT_PORT)
        );
        assert_eq!(address("::1", 9000).to_string(), "[::1]:9000");
    }

    #[test]
    fn rejects_bad_addresses() {
        assert_eq!(ServerAddress::parse(""), Err(AddressError::MissingHost));
        assert_eq!(
            ServerAddress::parse(":7710"),
            Err(AddressError::MissingHost)
        );
        assert_eq!(
            ServerAddress::parse("host:0"),
            Err(AddressError::InvalidPort)
        );
        assert_eq!(
            ServerAddress::parse("host:99999"),
            Err(AddressError::InvalidPort)
        );
        assert_eq!(
            ServerAddress::parse("host:abc"),
            Err(AddressError::InvalidPort)
        );
    }

    #[test]
    fn parses_a_full_invite_link() {
        let link = InviteLink::parse(&format!(
            "opencord://chat.example.com:7711/invite/AbC123#fp={FP_HEX}"
        ))
        .unwrap();

        assert_eq!(link.address, address("chat.example.com", 7711));
        assert_eq!(link.code, "AbC123");
        assert_eq!(link.fingerprint, Some(parse_fingerprint(FP_HEX).unwrap()));
    }

    #[test]
    fn invite_link_round_trips() {
        let link = InviteLink {
            address: address("::1", 7710),
            code: "xyz".to_owned(),
            fingerprint: Some([0xab; 32]),
        };

        let text = link.to_string();

        assert_eq!(
            text,
            format!("opencord://[::1]/invite/xyz#fp={}", "ab".repeat(32))
        );
        assert_eq!(InviteLink::parse(&text).unwrap(), link);
    }

    #[test]
    fn invite_links_name_a_port_only_when_their_scheme_does_not_imply_it() {
        let link = |host: &str, port| {
            InviteLink {
                address: address(host, port),
                code: "abc".to_owned(),
                fingerprint: None,
            }
            .to_string()
        };

        assert_eq!(
            link("chat.example.com", 7710),
            "opencord://chat.example.com/invite/abc"
        );
        assert_eq!(
            link("chat.example.com", 443),
            "opencords://chat.example.com/invite/abc"
        );
        assert_eq!(
            link("chat.example.com", 8000),
            "opencord://chat.example.com:8000/invite/abc"
        );
        assert_eq!(link("::1", 443), "opencords://[::1]/invite/abc");
        for port in [7710, 443, 8000] {
            let text = link("chat.example.com", port);
            assert_eq!(
                InviteLink::parse(&text).unwrap().address.port,
                port,
                "{text}"
            );
        }
    }

    #[test]
    fn fingerprint_is_optional_and_case_insensitive() {
        let without = InviteLink::parse("opencord://host/invite/code").unwrap();
        let upper = InviteLink::parse(&format!(
            "opencord://host/invite/code#fp={}",
            FP_HEX.to_uppercase()
        ))
        .unwrap();

        assert_eq!(without.fingerprint, None);
        assert_eq!(without.address.port, DEFAULT_PORT);
        assert_eq!(upper.fingerprint, Some(parse_fingerprint(FP_HEX).unwrap()));
    }

    #[test]
    fn a_link_without_a_port_takes_its_schemes_port() {
        assert_eq!(
            InviteLink::parse("opencord://host/invite/code")
                .unwrap()
                .address,
            address("host", 7710)
        );
        assert_eq!(
            InviteLink::parse("opencords://chat.example.com/invite/code")
                .unwrap()
                .address,
            address("chat.example.com", 443)
        );
        assert_eq!(
            InviteLink::parse("opencords://chat.example.com:8443/invite/code")
                .unwrap()
                .address,
            address("chat.example.com", 8443)
        );
    }

    #[test]
    fn a_bare_link_names_a_server() {
        assert_eq!(
            ServerAddress::parse_link("opencord://host").unwrap(),
            address("host", 7710)
        );
        assert_eq!(
            ServerAddress::parse_link("OpenCordS://Chat.Example.com/").unwrap(),
            address("chat.example.com", 443)
        );
        assert_eq!(
            ServerAddress::parse_link("opencords://[::1]:9000").unwrap(),
            address("::1", 9000)
        );
        assert_eq!(
            ServerAddress::parse_link("host:7710"),
            Err(AddressError::InvalidScheme)
        );
        assert_eq!(
            ServerAddress::parse_link("opencord://host/c/1"),
            Err(AddressError::NotAnInvite)
        );
        assert!(is_link("opencords://host"));
        assert!(!is_link("host:443"));
    }

    #[test]
    fn rejects_bad_invite_links() {
        assert_eq!(
            InviteLink::parse("https://host/invite/code"),
            Err(AddressError::InvalidScheme)
        );
        assert_eq!(
            InviteLink::parse("opencord://host/join/code"),
            Err(AddressError::NotAnInvite)
        );
        assert_eq!(
            InviteLink::parse("opencord://host/invite/bad-code!"),
            Err(AddressError::InvalidCode)
        );
        assert_eq!(
            InviteLink::parse(&format!("opencord://host/invite/{}", "a".repeat(33))),
            Err(AddressError::InvalidCode)
        );
        assert_eq!(
            InviteLink::parse("opencord://host/invite/code#fp=abc"),
            Err(AddressError::InvalidFingerprint)
        );
    }

    #[test]
    fn owner_link_round_trips() {
        for (port, start) in [
            (7710, "opencord://chat.example.com?"),
            (443, "opencords://chat.example.com?"),
            (8000, "opencord://chat.example.com:8000?"),
        ] {
            let link = OwnerLink {
                address: address("chat.example.com", port),
                claim_token: "0a1b2c".to_owned(),
                fingerprint: Some([0xab; 32]),
            };

            let text = link.to_string();

            assert_eq!(text, format!("{start}claim=0a1b2c#fp={}", "ab".repeat(32)));
            assert_eq!(OwnerLink::parse(&text), Ok(Some(link)));
        }
    }

    #[test]
    fn an_owner_link_may_have_a_slash_and_no_fingerprint() {
        let link = OwnerLink::parse("opencord://[::1]:9000/?claim=abc")
            .unwrap()
            .unwrap();

        assert_eq!(link.address, address("::1", 9000));
        assert_eq!(link.claim_token, "abc");
        assert_eq!(link.fingerprint, None);
    }

    #[test]
    fn links_without_a_claim_are_not_owner_links() {
        for text in [
            "opencord://host",
            "opencord://host/invite/code",
            "opencord://host?other=1",
        ] {
            assert_eq!(OwnerLink::parse(text), Ok(None), "{text}");
        }
    }

    #[test]
    fn rejects_bad_owner_links() {
        for text in [
            "opencord://host?claim=",
            "opencord://host?claim=a-b",
            "opencord://host/c/1?claim=abc",
        ] {
            assert_eq!(
                OwnerLink::parse(text),
                Err(AddressError::InvalidClaim),
                "{text}"
            );
        }
    }

    #[test]
    fn fingerprints_format_as_lowercase_hex_and_accept_colons() {
        let fingerprint = parse_fingerprint(FP_HEX).unwrap();
        let with_colons = FP_HEX
            .as_bytes()
            .chunks(2)
            .map(|pair| std::str::from_utf8(pair).unwrap())
            .collect::<Vec<_>>()
            .join(":");

        assert_eq!(format_fingerprint(&fingerprint), FP_HEX);
        assert_eq!(parse_fingerprint(&with_colons), Ok(fingerprint));
        assert_eq!(
            parse_fingerprint("zz"),
            Err(AddressError::InvalidFingerprint)
        );
    }
}
