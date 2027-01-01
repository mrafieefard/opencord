//! Socket options against delay the kernel hides.
//!
//! Media over TCP goes through a send queue that drops what waits too long
//! (`media_queue`). Bytes the kernel has already taken can't be dropped,
//! so a media socket keeps that amount small: on Linux and Android the
//! unsent data the kernel holds, elsewhere the whole send buffer. Only the
//! media socket asks for this; downloads keep the kernel's defaults.

use std::io;
use std::time::Duration;

use socket2::SockRef;

/// Unsent bytes a media socket lets the kernel hold (`TCP_NOTSENT_LOWAT`,
/// Linux and Android).
pub const UNSENT_LIMIT: u32 = 16 * 1024;

/// The send buffer of a media socket on other systems (`SO_SNDBUF`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SendBuffer {
    /// The app's buffer holds its uplink estimate for the round trip plus
    /// this long...
    pub beyond_round_trip: Duration,
    /// ...but never less than this...
    pub least: usize,
    /// ...nor more than this.
    pub most: usize,
    /// The server's buffer, for each media socket.
    pub server: usize,
}

pub const SEND_BUFFER: SendBuffer = SendBuffer {
    beyond_round_trip: Duration::from_millis(150),
    least: 16 * 1024,
    most: 128 * 1024,
    server: 64 * 1024,
};

/// Keeps what `socket` holds unsent small: `UNSENT_LIMIT` on Linux and
/// Android, a send buffer of `send_buffer` bytes elsewhere.
#[cfg_attr(
    any(target_os = "linux", target_os = "android"),
    allow(unused_variables)
)]
pub fn limit_unsent(socket: SockRef<'_>, send_buffer: usize) -> io::Result<()> {
    #[cfg(any(target_os = "linux", target_os = "android"))]
    return socket.set_tcp_notsent_lowat(UNSENT_LIMIT);
    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    return socket.set_send_buffer_size(send_buffer);
}

/// The app's send buffer for an uplink of `estimate_bps` bits a second and
/// a round trip of `round_trip`, within `SEND_BUFFER`'s limits.
pub fn send_buffer_for(estimate_bps: u64, round_trip: Duration) -> usize {
    let span = round_trip.saturating_add(SEND_BUFFER.beyond_round_trip);
    let bytes = u128::from(estimate_bps).saturating_mul(span.as_micros()) / 8 / 1_000_000;
    let bytes = bytes.clamp(SEND_BUFFER.least as u128, SEND_BUFFER.most as u128);
    usize::try_from(bytes).unwrap_or(SEND_BUFFER.most)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_send_buffer_holds_the_uplink_for_the_round_trip_and_150_ms_within_limits() {
        // 1 Mbit/s for 100 + 150 ms.
        assert_eq!(
            send_buffer_for(1_000_000, Duration::from_millis(100)),
            31_250
        );
        assert_eq!(
            send_buffer_for(64_000, Duration::from_millis(50)),
            16 * 1024
        );
        assert_eq!(send_buffer_for(0, Duration::ZERO), 16 * 1024);
        assert_eq!(
            send_buffer_for(50_000_000, Duration::from_millis(300)),
            128 * 1024
        );
        assert_eq!(send_buffer_for(u64::MAX, Duration::MAX), 128 * 1024);
    }

    #[cfg(any(target_os = "linux", target_os = "android"))]
    #[test]
    fn a_limited_socket_holds_at_most_the_unsent_limit() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let socket = std::net::TcpStream::connect(listener.local_addr().unwrap()).unwrap();

        limit_unsent(SockRef::from(&socket), SEND_BUFFER.server).unwrap();

        assert_eq!(
            SockRef::from(&socket).tcp_notsent_lowat().unwrap(),
            UNSENT_LIMIT
        );
    }
}
